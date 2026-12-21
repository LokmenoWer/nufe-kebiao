package wiki.nufe.kebiao.data

import android.content.Context
import java.io.IOException
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import wiki.nufe.kebiao.assist.Community

object CourseSelectionClient {
    class SelectionRejected(message: String) : IOException(message)

    data class Overview(val turns: List<SelectionTurn>, val plans: List<SelectionPlan>)

    const val TTL_OVERVIEW_MS = 3 * 60_000L
    private const val CACHE_PREFS = "selection_overview_cache"

    @Volatile var cachedOverview: Overview? = null
    @Volatile var cachedOverviewAtMs: Long = 0L
    @Volatile var cachedVpn: VpnClient.Status? = null

    fun isOverviewFresh(nowMs: Long = System.currentTimeMillis()): Boolean =
        cachedOverview != null && (nowMs - cachedOverviewAtMs) < TTL_OVERVIEW_MS

    fun clearCache(context: Context? = null) {
        cachedOverview = null
        cachedOverviewAtMs = 0L
        cachedVpn = null
        LocalCourseSelectionClient.clearTokenCache()
        context?.applicationContext?.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE)?.edit()?.clear()?.apply()
    }

    fun loadDiskOverview(context: Context): Overview? {
        val raw = context.applicationContext.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE)
            .getString("overview_json", null) ?: return null
        return runCatching {
            val obj = JSONObject(raw)
            val parsed = parseOverview(obj)
            val ts = obj.optLong("updated_at", 0L)
            if (cachedOverview == null) {
                cachedOverview = parsed
                cachedOverviewAtMs = ts
            }
            parsed
        }.getOrNull()
    }

    private fun saveDiskOverview(context: Context, overview: Overview) {
        val now = System.currentTimeMillis()
        cachedOverview = overview
        cachedOverviewAtMs = now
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
                        .put("rules", JSONArray(t.rules)),
                )
            }
        }
        val root = JSONObject()
            .put("turns", turnsArr)
            .put("plans", JSONArray())
            .put("updated_at", now)
        context.applicationContext.getSharedPreferences(CACHE_PREFS, Context.MODE_PRIVATE)
            .edit().putString("overview_json", root.toString()).apply()
    }

    fun overview(context: Context): Overview {
        val app = context.applicationContext
        if (Hosting.state(app).hosted) {
            val hostedResult = runCatching { parseOverview(request(app, "/mobile/me/course-selection/turns", "GET")) }
            if (hostedResult.isSuccess) {
                return hostedResult.getOrThrow().also { saveDiskOverview(app, it) }
            }
            val localFallback = runCatching { LocalCourseSelectionClient.turns(app) }.getOrNull()
            if (localFallback != null) {
                return Overview(localFallback, cachedOverview?.plans.orEmpty()).also { saveDiskOverview(app, it) }
            }
            throw hostedResult.exceptionOrNull()!!
        }
        val localTurns = LocalCourseSelectionClient.turns(app)
        return Overview(localTurns, emptyList()).also { saveDiskOverview(app, it) }
    }

    fun plans(context: Context): List<SelectionPlan> =
        parsePlans(request(context, "/mobile/me/course-selection/plans", "GET"))

    fun lessons(context: Context, turn: SelectionTurn, scope: String? = null): SelectionCatalog {
        val app = context.applicationContext
        if (!Hosting.state(app).hosted) {
            return LocalCourseSelectionClient.lessons(app, turn, scope)
        }
        val scopeQuery = scope?.takeIf { it.isNotBlank() }?.let {
            "&scope=${java.net.URLEncoder.encode(it, "UTF-8")}"
        }.orEmpty()
        return parseCatalog(
            turn,
            request(
                app,
                "/mobile/me/course-selection/turns/${turn.id}/lessons?student_id=${turn.studentId}$scopeQuery",
                "GET",
            ),
        )
    }

    fun save(context: Context, turn: SelectionTurn, lessonIds: List<Int>, mode: String = "single"): SelectionPlan {
        val body = buildSaveBody(turn, lessonIds, mode)
        return SelectionPlan.parse(request(context, "/mobile/me/course-selection/plans", "POST", body))
    }

    fun cancel(context: Context, plan: SelectionPlan) {
        request(context, "/mobile/me/course-selection/plans/${plan.id}/cancel", "POST", JSONObject())
    }

    fun run(context: Context, plan: SelectionPlan): SelectionPlan = SelectionPlan.parse(
        request(context, "/mobile/me/course-selection/plans/${plan.id}/run", "POST", JSONObject()),
    )

    internal fun parseOverview(body: JSONObject): Overview {
        val turns = body.optJSONArray("turns")?.let { array ->
            List(array.length()) { SelectionTurn.parse(array.getJSONObject(it)) }
        }.orEmpty()
        return Overview(turns, parsePlans(body))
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
        val ids = JSONArray()
        lessonIds.forEach(ids::put)
        return JSONObject().put("student_id", turn.studentId).put("turn_id", turn.id).put("lesson_ids", ids)
            .put("mode", if (mode == "multiple") "multiple" else "single")
    }

    internal fun parsePlans(body: JSONObject): List<SelectionPlan> =
        body.optJSONArray("plans")?.let { array ->
            List(array.length()) { SelectionPlan.parse(array.getJSONObject(it)) }
        }.orEmpty()

    private fun request(context: Context, path: String, method: String, body: JSONObject? = null): JSONObject {
        val app = context.applicationContext
        if (!Hosting.state(app).hosted) throw SelectionRejected("请先在“我的 → 设置 → 互助与同步”中开启服务器托管")
        val payload = body?.toString()?.toRequestBody(Community.JSON)
        val builder = Request.Builder().url("${Community.site(app)}$path")
        when (method) {
            "GET" -> builder.get()
            "POST" -> builder.post(payload ?: ByteArray(0).toRequestBody(null))
            else -> throw IllegalArgumentException("Unsupported method")
        }
        Community.http.newCall(Hosting.signed(app, builder).build()).execute().use { response ->
            val reply = runCatching { JSONObject(response.body?.string().orEmpty()) }.getOrDefault(JSONObject())
            if (!response.isSuccessful) {
                throw SelectionRejected(reply.optString("detail").ifEmpty { "抢课请求失败（${response.code}）" })
            }
            return reply
        }
    }
}
