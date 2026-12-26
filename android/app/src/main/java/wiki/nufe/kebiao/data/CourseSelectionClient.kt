package wiki.nufe.kebiao.data

import android.content.Context
import java.io.IOException
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import wiki.nufe.kebiao.assist.Community

object CourseSelectionClient {
    class SelectionRejected(message: String) : IOException(message)

    data class Overview(
        val turns: List<SelectionTurn>,
        val plans: List<SelectionPlan>,
        // 只有服务器返回的完整总览能用于编辑计划。磁盘计划只供预览，不能开启编辑。
        val hosted: Boolean = true,
    )

    const val TTL_OVERVIEW_MS = 3 * 60_000L
    const val MAX_STALE_OVERVIEW_MS = 7 * 24 * 60 * 60_000L
    const val TTL_CATALOG_MS = 2 * 60_000L
    const val MAX_STALE_CATALOG_MS = 24 * 60 * 60_000L
    private const val CACHE_PREFS = "selection_overview_cache"
    private const val CACHE_PURPOSE = "selection-overview-v1"
    private data class Cached(val overview: Overview, val updatedAtMs: Long)

    @Volatile private var cached: Cached? = null
    private val cacheGeneration = AtomicLong()
    private val planRevision = AtomicLong()
    private val inFlightOverview = ConcurrentHashMap<String, CompletableFuture<Overview>>()
    private val _version = MutableStateFlow(0L)
    val version: StateFlow<Long> = _version

    private fun bumpVersion() {
        _version.update { it + 1 }
    }

    val cachedOverviewAny: Overview?
        get() = cached?.takeIf { isWithin(it.updatedAtMs, System.currentTimeMillis(), MAX_STALE_OVERVIEW_MS) }?.overview

    internal fun isFresh(updatedAtMs: Long, nowMs: Long): Boolean =
        updatedAtMs > 0 && nowMs - updatedAtMs in 0 until TTL_OVERVIEW_MS

    internal fun isWithin(updatedAtMs: Long, nowMs: Long, maxAgeMs: Long): Boolean =
        updatedAtMs > 0 && nowMs - updatedAtMs in 0 until maxAgeMs

    fun isOverviewFresh(hosted: Boolean, nowMs: Long = System.currentTimeMillis()): Boolean =
        cached?.let { it.overview.hosted == hosted && isFresh(it.updatedAtMs, nowMs) } == true

    @Synchronized
    fun clearCache(context: Context) {
        cacheGeneration.incrementAndGet()
        cached = null
        SelectionCatalogCache.clear(context.applicationContext)
        inFlightOverview.clear()
        LocalCourseSelectionClient.clearTokenCache()
        context.applicationContext.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
        bumpVersion()
    }

    private fun persistOverview(context: Context, overview: Overview, now: Long) {
        runCatching {
            val encrypted = DeviceKeys.encrypt(diskPayload(overview, now).toString().toByteArray(), CACHE_PURPOSE)
            context.applicationContext.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE).edit()
                .remove("overview_json")
                .putString("encrypted", Base64.getEncoder().encodeToString(encrypted))
                .apply()
        }
    }

    internal fun updatePlansAndPersist(context: Context, repo: Repository, epoch: Long, plans: List<SelectionPlan>) {
        repo.ifAccountCurrent(epoch) {
            synchronized(this) {
                val entry = cached ?: return@synchronized
                if (!entry.overview.hosted || !Hosting.state(context).hosted || entry.overview.plans == plans) return@synchronized
                val updated = entry.copy(overview = entry.overview.copy(plans = plans))
                planRevision.incrementAndGet()
                cached = updated
                persistOverview(context, updated.overview, updated.updatedAtMs)
                bumpVersion()
            }
        }
    }

    fun loadDiskOverview(
        context: Context,
        epoch: Long = Repository(context).accountEpoch,
        allowStale: Boolean = true,
    ): Overview? {
        val app = context.applicationContext
        val generation = cacheGeneration.get()
        val prefs = app.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE)
        if (prefs.contains("overview_json")) prefs.edit().remove("overview_json").apply()
        val raw = prefs.getString("encrypted", null) ?: return null
        val now = System.currentTimeMillis()
        val entry = runCatching {
            val plain = DeviceKeys.decrypt(Base64.getDecoder().decode(raw), CACHE_PURPOSE)
            val obj = JSONObject(String(plain, Charsets.UTF_8))
            val ts = obj.getLong("updated_at")
            val valid = isFresh(ts, now) || (allowStale && isWithin(ts, now, MAX_STALE_OVERVIEW_MS))
            if (!valid) return null
            Cached(parseOverview(obj), ts)
        }.getOrNull() ?: return null
        val repo = Repository(app)
        var result: Overview? = null
        repo.ifAccountCurrent(epoch) {
            synchronized(this) {
                if (cacheGeneration.get() != generation) return@synchronized
                val hosted = Hosting.state(app).hosted
                val maxAge = if (allowStale) MAX_STALE_OVERVIEW_MS else TTL_OVERVIEW_MS
                val current = cached?.takeIf { it.overview.hosted == hosted && isWithin(it.updatedAtMs, now, maxAge) }
                if (current != null && (entry.overview.hosted != hosted || current.updatedAtMs >= entry.updatedAtMs)) {
                    result = current.overview
                } else if (entry.overview.hosted == hosted) {
                    cached = entry
                    result = entry.overview
                    bumpVersion()
                }
            }
        }
        return result
    }

    internal fun loadDiskCatalog(
        context: Context, epoch: Long, turn: SelectionTurn, hosted: Boolean, scope: String?,
    ): SelectionCatalogCache.Entry? {
        val generation = cacheGeneration.get()
        val repo = Repository(context)
        if (epoch != repo.accountEpoch) return null
        val key = SelectionCatalogCache.key(turn, scope, hosted)
        val data = SelectionCatalogCache.read(context.applicationContext, turn, key)
        return data?.takeIf { repo.accountEpoch == epoch && cacheGeneration.get() == generation }
    }

    private fun lessonToJson(lesson: SelectionLesson): JSONObject = JSONObject()
        .put("id", lesson.id)
        .put("code", lesson.code)
        .put("name", lesson.name)
        .put("course_name", lesson.courseName)
        .put("teachers", JSONArray(lesson.teachers))
        .put("time", lesson.time)
        .put("campus", lesson.campus)
        .put("limit_count", lesson.limitCount ?: JSONObject.NULL)
        .put("selected_count", lesson.selectedCount ?: JSONObject.NULL)
        .put("selected", lesson.selected)

    private fun planToJson(plan: SelectionPlan): JSONObject = JSONObject()
        .put("id", plan.id)
        .put("turn_id", plan.turnId)
        .put("turn_name", plan.turnName)
        .put("start_at", plan.startAt)
        .put("end_at", plan.endAt)
        .put("status", plan.status)
        .put("attempts", plan.attempts)
        .put("selected_lesson_id", plan.selectedLessonId ?: JSONObject.NULL)
        .put("selected_lesson_ids", JSONArray(plan.selectedLessonIds))
        .put("mode", plan.mode)
        .put("limit_count", plan.limitCount ?: JSONObject.NULL)
        .put("target_count", plan.targetCount)
        .put("result_text", plan.resultText)
        .put("last_error", plan.lastError)
        .put("next_attempt_at", plan.nextAttemptAt ?: JSONObject.NULL)
        .put("student_id", plan.studentId ?: JSONObject.NULL)
        .put("monitor_first", plan.monitorFirst)
        .put("auto_drop", plan.autoDrop)
        .put("pending_lesson_ids", JSONArray(plan.pendingLessonIds))
        .put("lessons", JSONArray().apply { plan.lessons.forEach { put(lessonToJson(it)) } })

    internal fun catalogToJson(catalog: SelectionCatalog, now: Long): JSONObject = JSONObject()
        .put("updated_at", now)
        .put("active_scope", catalog.activeScope)
        .put("total", catalog.total)
        .put("truncated", catalog.truncated)
        .put("tabs", JSONArray().apply {
            catalog.tabs.forEach { t -> put(JSONObject().put("id", t.id).put("label", t.label)) }
        })
        .put("lessons", JSONArray().apply {
            catalog.lessons.forEach { put(lessonToJson(it)) }
        })

    internal fun diskPayload(overview: Overview, now: Long): JSONObject {
        val turnsArr = JSONArray().apply {
            overview.turns.forEach { t ->
                put(
                    JSONObject()
                        .put("id", t.id)
                        .put("student_id", t.studentId)
                        .put("name", t.name)
                        .put("start_at", t.startAt)
                        .put("end_at", t.endAt)
                        .put("start_text", t.startText)
                        .put("limit_count", t.limitCount)
                        .put("limit_count_known", t.limitCountKnown)
                        .put("rules", JSONArray(t.rules)),
                )
            }
        }
        return JSONObject().put("turns", turnsArr).put("updated_at", now).apply {
            if (overview.hosted) {
                put("plans", JSONArray().apply { overview.plans.forEach { put(planToJson(it)) } })
            }
        }
    }

    fun overview(context: Context, epoch: Long = Repository(context).accountEpoch): Overview {
        val app = context.applicationContext
        val repo = Repository(app)
        if (repo.accountEpoch != epoch) throw SelectionRejected("登录状态已变化，请刷新")
        val hosted = Hosting.state(app).hosted
        val generation = cacheGeneration.get()
        val flightKey = "$epoch:$hosted:$generation"
        val revision = planRevision.get()
        val created = CompletableFuture<Overview>()
        val existing = inFlightOverview.putIfAbsent(flightKey, created)
        if (existing != null) {
            return try {
                existing.get().also {
                    if (epoch != repo.accountEpoch || generation != cacheGeneration.get() || Hosting.state(app).hosted != hosted) {
                        throw SelectionRejected("登录状态已变化，请刷新")
                    }
                }
            } catch (e: ExecutionException) {
                throw (e.cause as? Exception) ?: e
            }
        }
        try {
            val result = if (hosted) {
                try {
                    parseOverview(request(app, epoch, "/mobile/me/course-selection/turns", "GET"))
                } catch (error: IOException) {
                    val turns = try {
                        LocalCourseSelectionClient.turns(app, epoch)
                    } catch (_: IOException) {
                        throw error
                    }
                    Overview(turns, emptyList(), hosted = false)
                }
            } else {
                Overview(LocalCourseSelectionClient.turns(app, epoch), emptyList(), hosted = false)
            }
            val now = System.currentTimeMillis()
            var latest = result
            val published = repo.ifAccountCurrent(epoch) {
                synchronized(this) {
                    if (cacheGeneration.get() != generation || Hosting.state(app).hosted != hosted) {
                        throw SelectionRejected("托管状态已变化，请刷新")
                    }
                    // 托管失败时本机结果只用于本次浏览。不能覆盖磁盘计划，亦不能用慢响应覆盖刚更新的志愿。
                    if (hosted == result.hosted) {
                        val current = cached
                        if (current?.overview?.hosted == true && hosted && planRevision.get() != revision) {
                            latest = result.copy(plans = current.overview.plans)
                        }
                        cached = Cached(latest, now)
                        persistOverview(app, latest, now)
                        bumpVersion()
                    }
                }
            }
            if (!published) throw SelectionRejected("登录状态已变化，请刷新")
            created.complete(latest)
            return latest
        } catch (t: Throwable) {
            created.completeExceptionally(t)
            throw t
        } finally {
            inFlightOverview.remove(flightKey, created)
        }
    }

    fun plans(context: Context, epoch: Long): List<SelectionPlan> =
        parsePlans(request(context, epoch, "/mobile/me/course-selection/plans", "GET"))

    fun lessons(context: Context, epoch: Long, turn: SelectionTurn, hosted: Boolean, scope: String? = null): SelectionCatalog {
        val app = context.applicationContext
        val generation = cacheGeneration.get()
        val catalog = if (!hosted) {
            LocalCourseSelectionClient.lessons(app, epoch, turn, scope)
        } else {
            val scopeQuery = scope?.takeIf { it.isNotBlank() }?.let {
                "&scope=${java.net.URLEncoder.encode(it, "UTF-8")}"
            }.orEmpty()
            parseCatalog(
                turn,
                request(
                    app, epoch,
                    "/mobile/me/course-selection/turns/${turn.id}/lessons?student_id=${turn.studentId}$scopeQuery",
                    "GET",
                ),
            )
        }
        val now = System.currentTimeMillis()
        val key = SelectionCatalogCache.key(turn, scope, hosted)
        val encrypted = SelectionCatalogCache.encode(key, catalog, now)
        val accepted = Repository(app).ifAccountCurrent(epoch) {
            synchronized(this) {
                if (cacheGeneration.get() != generation) throw SelectionRejected("托管状态已变化，请刷新")
                SelectionCatalogCache.save(app, key, catalog, now, encrypted)
            }
        }
        if (!accepted) throw SelectionRejected("登录状态已变化，请刷新")
        return catalog
    }

    fun save(context: Context, epoch: Long, turn: SelectionTurn, lessonIds: List<Int>, mode: String = "single"): SelectionPlan {
        val body = buildSaveBody(turn, lessonIds, mode)
        return SelectionPlan.parse(request(context, epoch, "/mobile/me/course-selection/plans", "POST", body))
    }

    fun cancel(context: Context, epoch: Long, plan: SelectionPlan) {
        request(context, epoch, "/mobile/me/course-selection/plans/${plan.id}/cancel", "POST", JSONObject())
    }

    fun run(context: Context, epoch: Long, plan: SelectionPlan): SelectionPlan = SelectionPlan.parse(
        request(context, epoch, "/mobile/me/course-selection/plans/${plan.id}/run", "POST", JSONObject()),
    )

    internal fun parseOverview(body: JSONObject): Overview {
        val turns = body.optJSONArray("turns")?.let { array ->
            List(array.length()) { SelectionTurn.parse(array.getJSONObject(it)) }
        }.orEmpty()
        val hosted = body.optJSONArray("plans") != null
        return Overview(turns, if (hosted) parsePlans(body) else emptyList(), hosted)
    }

    internal fun parseCatalog(turn: SelectionTurn, body: JSONObject): SelectionCatalog {
        val lessons = body.optJSONArray("lessons")?.let { array ->
            List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
        }.orEmpty()
        val tabs = body.optJSONArray("tabs")?.let { array ->
            List(array.length()) { SelectionTab.parse(array.getJSONObject(it)) }
                .filter { it.id.isNotBlank() && it.label.isNotBlank() }
        }.orEmpty()
        val activeScope = if (body.isNull("active_scope")) "" else body.optString("active_scope")
        return SelectionCatalog(
            turn = turn,
            lessons = lessons,
            total = body.optInt("total"),
            truncated = body.optBoolean("truncated"),
            tabs = tabs,
            activeScope = activeScope,
        )
    }

    internal fun buildSaveBody(turn: SelectionTurn, lessonIds: List<Int>, mode: String = "single"): JSONObject {
        require(validSelectionChoices(mode, lessonIds)) {
            if (mode == "race") "并行抢一门需选择 2–10 个不同的志愿" else "请选择 1–10 个不同的志愿"
        }
        val ids = JSONArray()
        lessonIds.forEach(ids::put)
        return JSONObject().put("student_id", turn.studentId).put("turn_id", turn.id).put("lesson_ids", ids)
            .put("mode", selectionMode(mode))
            .put("monitor_first", false)
            .put("auto_drop", false)
    }

    internal fun parsePlans(body: JSONObject): List<SelectionPlan> =
        body.optJSONArray("plans")?.let { array ->
            List(array.length()) { SelectionPlan.parse(array.getJSONObject(it)) }
        } ?: throw IOException("服务器未返回抢课计划")

    private fun request(context: Context, epoch: Long, path: String, method: String, body: JSONObject? = null): JSONObject {
        val app = context.applicationContext
        if (!Hosting.state(app).hosted) throw SelectionRejected("请先在“我的 → 设置 → 互助与同步”中开启服务器托管")
        val payload = body?.toString()?.toRequestBody(Community.JSON)
        val builder = Request.Builder().url("${Community.site(app)}$path")
        when (method) {
            "GET" -> builder.get()
            "POST" -> builder.post(payload ?: ByteArray(0).toRequestBody(null))
            else -> throw IllegalArgumentException("Unsupported method")
        }
        val repo = Repository(app)
        // 仅在同一账号下签名，避免旧页面的写请求使用新账号的绑定信息。
        if (!repo.ifAccountCurrent(epoch) { Hosting.signed(app, builder) }) {
            throw SelectionRejected("登录状态已变化，请刷新")
        }
        Community.http.newCall(builder.build()).execute().use { response ->
            if (repo.accountEpoch != epoch) throw SelectionRejected("登录状态已变化，请刷新")
            val reply = runCatching { JSONObject(response.body?.string().orEmpty()) }.getOrElse {
                if (response.isSuccessful) throw IOException("服务器返回的选课数据格式异常")
                JSONObject()
            }
            if (!response.isSuccessful) {
                throw SelectionRejected(reply.optString("detail").ifEmpty { "抢课请求失败（${response.code}）" })
            }
            return reply
        }
    }
}
