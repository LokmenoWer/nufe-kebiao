package wiki.nufe.kebiao.data

import android.content.Context
import java.io.IOException
import java.net.URLDecoder
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.TimeUnit
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.ResponseBody
import org.json.JSONArray
import org.json.JSONObject

/**
 * 本机直连教务系统查询选课批次与可选教学班（无需开启服务器托管）。
 * 自动代抢计划（save / run / cancel / plans）仍走服务器托管通道。
 */
internal object LocalCourseSelectionClient {
    private const val ENTRY_URL = "https://jwxt.nufe.edu.cn/student/for-std/course-select"
    private const val API_BASE = "https://jwxt.nufe.edu.cn/course-selection-api/api/v1/student/course-select"
    private const val TOKEN_TTL_MS = 10 * 60_000L
    private const val STD_COUNT_BATCH = 200
    private const val MAX_LESSONS = 500
    private const val MAX_BODY_BYTES = 8L * 1024 * 1024

    private fun JSONObject.optText(key: String): String =
        if (isNull(key)) "" else optString(key).trim().takeUnless { it.equals("null", ignoreCase = true) }.orEmpty()
    private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()
    private val TOKEN_RE = Regex("/course-selection/\\?token=([^'\"<>\\s&]+)")
    private val SHANGHAI: ZoneId = ZoneId.of("Asia/Shanghai")
    private val DT_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss")

    private data class Token(val value: String, val epoch: Long, val issuedAtMs: Long)
    @Volatile private var cachedToken: Token? = null

    fun clearTokenCache() {
        cachedToken = null
    }

    private fun userAgent(context: Context): String {
        val prefs = context.getSharedPreferences("kebiao", Context.MODE_PRIVATE)
        return prefs.getString("school_user_agent", null)
            ?: "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    }

    private fun httpClient(jar: SchoolCookieJar): OkHttpClient = OkHttpClient.Builder()
        .cookieJar(jar)
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .callTimeout(30, TimeUnit.SECONDS)
        .build()

    internal fun readSchoolBody(body: ResponseBody?): String {
        if (body == null) throw IOException("学校选课接口返回空响应")
        // 同时限制已知长度和分块/解压后的实际长度。request 返回 false 时响应已完整缓冲。
        if (body.contentLength() > MAX_BODY_BYTES || body.source().request(MAX_BODY_BYTES + 1)) {
            throw IOException("学校选课数据过大")
        }
        return body.string()
    }

    private fun fetchEntryToken(client: OkHttpClient, ua: String): String {
        var target = ENTRY_URL.toHttpUrl()
        repeat(9) {
            if (!SchoolUrls.allowed(target.toString())) throw IOException("已阻止非学校跳转")
            val req = Request.Builder().url(target).header("User-Agent", ua).build()
            client.newCall(req).execute().use { resp ->
                val location = resp.header("Location")
                if (resp.code in 300..399 && location != null) {
                    target = target.resolve(location) ?: throw IOException("无效学校跳转")
                    return@repeat
                }
                if (resp.code in 401..403) throw SchoolSessionExpired()
                if (resp.code >= 400) throw IOException("选课入口请求失败（${resp.code}）")
                if (SchoolUrls.loginPage(resp.request.url)) throw SchoolSessionExpired()
                val body = readSchoolBody(resp.body)
                val match = TOKEN_RE.find(body) ?: throw IOException("未获取到选课令牌")
                val decoded = runCatching { URLDecoder.decode(match.groupValues[1], "UTF-8") }.getOrDefault(match.groupValues[1])
                if (decoded.length !in 100..4096 || decoded.count { it == '.' } != 2 || decoded.any { it !in '!'..'~' }) {
                    throw IOException("选课令牌格式异常")
                }
                return decoded
            }
        }
        throw IOException("选课入口跳转次数过多")
    }

    private fun api(
        client: OkHttpClient,
        ua: String,
        token: String,
        method: String,
        path: String,
        payload: JSONObject? = null,
    ): Any? {
        val builder = Request.Builder()
            .url(API_BASE + path)
            .header("User-Agent", ua)
            .header("Authorization", token)
            .header("Accept", "application/json")
        if (method == "POST") {
            builder.post((payload?.toString() ?: "{}").toRequestBody(JSON_MEDIA))
        } else {
            builder.get()
        }
        client.newCall(builder.build()).execute().use { resp ->
            if (resp.code in 401..403) throw SchoolSessionExpired()
            if (resp.code >= 400) throw IOException("学校选课接口返回 ${resp.code}")
            val text = readSchoolBody(resp.body)
            val body = runCatching { JSONObject(text) }.getOrNull() ?: throw IOException("学校选课接口返回格式异常")
            val result = body.opt("result")
            if (result != null && result != JSONObject.NULL && result != 0 && result != false && result.toString() != "0") {
                throw IOException("学校选课接口拒绝了请求")
            }
            return body.opt("data")
        }
    }

    private fun <T> withSession(context: Context, epoch: Long, block: (OkHttpClient, String, String) -> T): T {
        val app = context.applicationContext
        val repo = Repository(app)
        val jar = runCatching { CasSessionManager(app).load() }.getOrNull()
            ?.takeIf { it.hasSession && repo.accountEpoch == epoch }
            ?: throw CourseSelectionClient.SelectionRejected("请先登录学校账号以查看选课信息")
        val ua = userAgent(app)
        val client = httpClient(jar)
        fun freshToken(): String {
            val token = fetchEntryToken(client, ua)
            val current = repo.ifAccountCurrent(epoch) {
                cachedToken = Token(token, epoch, System.currentTimeMillis())
            }
            if (!current) throw SchoolSessionExpired()
            return token
        }
        val cached = cachedToken?.takeIf {
            it.epoch == epoch && System.currentTimeMillis() - it.issuedAtMs in 0 until TOKEN_TTL_MS
        }
        val result = try {
            block(client, ua, cached?.value ?: freshToken())
        } catch (_: SchoolSessionExpired) {
            if (!repo.ifAccountCurrent(epoch) { clearTokenCache() }) throw SchoolSessionExpired()
            // 选课令牌和学校会话独立过期，先尝试用现有会话换新令牌。
            val token = try {
                if (cached == null) throw SchoolSessionExpired()
                freshToken()
            } catch (_: SchoolSessionExpired) {
                LocalFetch(jar, ua).renewWithTgc()
                freshToken()
            }
            block(client, ua, token)
        }
        if (repo.accountEpoch != epoch) throw SchoolSessionExpired()
        return result
    }

    fun turns(context: Context, epoch: Long): List<SelectionTurn> = withSession(context, epoch) { client, ua, token ->
        val studentsData = api(client, ua, token, "GET", "/students") as? JSONArray ?: JSONArray()
        val out = mutableListOf<SelectionTurn>()
        for (i in 0 until studentsData.length()) {
            val s = studentsData.optJSONObject(i) ?: continue
            val studentId = s.optInt("id", -1)
            if (studentId <= 0) continue
            val turnsData = api(client, ua, token, "GET", "/open-turns/$studentId") as? JSONArray ?: continue
            for (j in 0 until turnsData.length()) {
                val raw = turnsData.optJSONObject(j) ?: continue
                parseLocalTurn(raw, studentId)?.let(out::add)
            }
        }
        out
    }

    fun lessons(context: Context, epoch: Long, turn: SelectionTurn, scope: String? = null): SelectionCatalog =
        withSession(context, epoch) { client, ua, token ->
            val options = api(client, ua, token, "GET", "/${turn.studentId}/turn/${turn.id}/select") as? JSONObject
                ?: throw IOException("未读取到选课配置")
            val selectedData = api(client, ua, token, "GET", "/selected-lessons/${turn.id}/${turn.studentId}") as? JSONArray ?: JSONArray()
            val selectedIds = buildSet {
                for (i in 0 until selectedData.length()) {
                    val id = selectedData.optJSONObject(i)?.optInt("id", -1) ?: -1
                    if (id > 0) add(id)
                }
            }

            val catalog = queryCatalog(turn, options, selectedIds, scope) { path, payload ->
                api(client, ua, token, if (payload == null) "GET" else "POST", path, payload)
            }
            val counts = runCatching { fetchLessonCounts(client, ua, token, catalog.lessons.map { it.id }) }
                .getOrDefault(emptyMap())
            catalog.copy(lessons = catalog.lessons.map { lesson ->
                counts[lesson.id]?.let { lesson.copy(selectedCount = it) } ?: lesson
            })
        }

    private fun JSONArray?.objects(): List<JSONObject> =
        if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }

    private fun JSONObject.id(key: String = "id"): Int? = optInt(key, -1).takeIf { it > 0 }

    private fun planIds(modules: JSONArray?): Set<Int> = buildSet {
        fun collect(nodes: JSONArray?) {
            for (node in nodes.objects()) {
                node.optJSONArray("planCourses").objects().mapNotNullTo(this) { it.id() }
                collect(node.optJSONArray("children"))
            }
        }
        collect(modules)
    }

    private fun retakeIds(courses: JSONArray?, includeSubstitutes: Boolean): Set<Int> = buildSet {
        for (course in courses.objects()) {
            course.id()?.let { add(it) }
            if (includeSubstitutes) {
                course.optJSONArray("substituteCourseProfileVms").objects().mapNotNullTo(this) {
                    it.optJSONObject("substituteCourse")?.id()
                }
            }
        }
    }

    // 与服务器的分类语义一致：方案内、重修接口返回课程 ID，查询教学班时需要转换为教学班 ID。
    internal fun queryCatalog(
        turn: SelectionTurn,
        options: JSONObject,
        selectedIds: Set<Int>,
        scope: String?,
        request: (String, JSONObject?) -> Any?,
    ): SelectionCatalog {
        val semesterId = options.optJSONObject("semester")?.id() ?: throw IOException("选课批次缺少学期信息")
        val tabs = parseTurnTabs(options)
        val ids = tabs.map { it.id }
        val scopes = if (scope.isNullOrBlank() || scope == "default") {
            ids.filter { it in setOf("plan", "public", "retake") }.ifEmpty { listOf(ids.firstOrNull() ?: "default") }
        } else {
            if (scope !in ids) throw IOException("该批次未开放所选分类")
            listOf(scope)
        }
        val suffix = "/${turn.id}/${turn.studentId}"
        fun optional(path: String): Any? = try {
            request(path, null)
        } catch (expired: SchoolSessionExpired) {
            throw expired
        } catch (_: IOException) {
            null
        }
        val plan by lazy { optional("/major-plan$suffix") as? JSONObject }
        val simplest by lazy { optional("/simplest-lessons/${turn.id}") as? JSONArray }
        val campusId by lazy {
            options.id("campusId")?.takeIf { id ->
                val condition = optional("/query-condition/${turn.id}") as? JSONObject
                val campuses = condition?.optJSONArray("campuses").objects()
                campuses.isEmpty() || campuses.any { it.id() == id }
            }
        }
        val lessons = linkedMapOf<Int, SelectionLesson>()
        var missing = 0
        for (target in scopes) {
            val query = JSONObject()
                .put("turnId", turn.id)
                .put("studentId", turn.studentId)
                .put("semesterId", semesterId)
                .put("pageNo", 1)
                .put("pageSize", MAX_LESSONS)
                .put("canSelect", 1)
            val courseIds = when (target) {
                "plan" -> {
                    val major = plan
                    if (major == null && scopes.size > 1) continue
                    if (major == null) throw IOException("未读取到专业培养方案，请稍后重试")
                    planIds(major.optJSONArray("courseModules"))
                }
                "retake" -> retakeIds(
                    request("/repaired-courses$suffix", null) as? JSONArray,
                    options.optBoolean("substituteCourseRetake"),
                )
                else -> null
            }
            when (target) {
                "public" -> query.put("flag", "PUBLIC")
                "cross" -> query.put("inProgram", false).put("programId", plan?.id("programId"))
                else -> {
                    if (courseIds != null) {
                        if (courseIds.isEmpty()) continue
                        val index = simplest.objects()
                        if (index.any { it.id("courseId") != null }) {
                            val matched = index.filter { it.id("courseId") in courseIds }.mapNotNull { it.id() }.distinct()
                            if (matched.isEmpty()) continue
                            query.put("ids", JSONArray(matched.take(MAX_LESSONS)))
                            missing += (matched.size - MAX_LESSONS).coerceAtLeast(0)
                        }
                    }
                    if (!query.has("ids")) query.put("campusId", campusId)
                }
            }
            val resp = request("/query-lesson/${turn.studentId}/${turn.id}", query) as? JSONObject
                ?: throw IOException("未读取到教学班数据")
            val rows = (resp.optJSONArray("lessons") ?: resp.optJSONArray("lessonList")
                ?: resp.optJSONArray("rows") ?: resp.optJSONArray("list")).objects()
            val total = resp.optJSONObject("pageInfo")?.optInt("totalRows", rows.size) ?: rows.size
            missing += (total - rows.size).coerceAtLeast(0)
            for (raw in rows) {
                if (courseIds != null && !query.has("ids") && raw.optJSONObject("course")?.id() !in courseIds) continue
                val lesson = parseLocalLesson(raw, selectedIds) ?: continue
                lessons.putIfAbsent(lesson.id, lesson)
            }
        }
        val total = lessons.size + missing
        return SelectionCatalog(
            turn = turn,
            lessons = lessons.values.take(MAX_LESSONS),
            total = total,
            truncated = total > minOf(lessons.size, MAX_LESSONS),
            tabs = tabs,
            activeScope = scopes.singleOrNull() ?: "default",
        )
    }

    internal fun parseTakenCount(raw: Any?): Int? = when (raw) {
        null, JSONObject.NULL, is Boolean -> null
        is Int -> raw.takeIf { it >= 0 }
        is Long -> raw.takeIf { it >= 0L }?.toInt()
        is Double -> if (raw >= 0.0 && raw % 1.0 == 0.0) raw.toInt() else null
        is String -> raw.trim().substringBefore('-').toIntOrNull()?.takeIf { it >= 0 }
        else -> null
    }

    private fun fetchLessonCounts(
        client: OkHttpClient,
        ua: String,
        token: String,
        lessonIds: List<Int>,
    ): Map<Int, Int> {
        val out = mutableMapOf<Int, Int>()
        lessonIds.chunked(STD_COUNT_BATCH).forEach { batch ->
            val query = batch.joinToString(",")
            val data = api(client, ua, token, "GET", "/std-count?lessonIds=$query") as? JSONObject ?: return@forEach
            batch.forEach { id ->
                parseTakenCount(data.opt(id.toString()))?.let { out[id] = it }
            }
        }
        return out
    }

    internal fun parseEpochSec(value: String?): Double {
        if (value.isNullOrBlank()) return 0.0
        return runCatching {
            LocalDateTime.parse(value.trim(), DT_FMT).atZone(SHANGHAI).toEpochSecond().toDouble()
        }.getOrDefault(0.0)
    }

    internal fun parseLocalTurn(raw: JSONObject, studentId: Int): SelectionTurn? {
        val id = raw.optInt("id", -1)
        if (id <= 0) return null
        val range = raw.optJSONObject("selectDateTimeRange")
        val rulesArr = raw.optJSONArray("addRulesText")
        val rules = if (rulesArr != null) {
            List(rulesArr.length()) { rulesArr.optString(it).trim() }
                .filter { it.isNotBlank() && !it.equals("null", ignoreCase = true) }
        } else emptyList()
        return SelectionTurn(
            id = id,
            studentId = studentId,
            name = raw.optText("name").ifBlank { "选课批次 $id" },
            startAt = parseEpochSec(range?.optText("startDateTime")),
            endAt = parseEpochSec(range?.optText("endDateTime")),
            startText = raw.optText("selectDateTimeText"),
            rules = rules,
            limitCount = raw.optInt("limitCount", 1).coerceAtLeast(1),
            limitCountKnown = raw.optInt("limitCount") > 0,
        )
    }

    internal fun parseTurnTabs(options: JSONObject): List<SelectionTab> {
        val turnTab = options.optJSONObject("turn")?.optJSONObject("turnTab") ?: return emptyList()
        return buildList {
            if (turnTab.optBoolean("showPlanTab")) {
                add(SelectionTab("plan", turnTab.optText("planTabName").ifBlank { "方案内课程" }))
            }
            if (turnTab.optBoolean("showPublicCourseTab")) {
                add(SelectionTab("public", turnTab.optText("publicCourseTabName").ifBlank { "公选课" }))
            }
            if (turnTab.optBoolean("showRetakeTab")) {
                add(SelectionTab("retake", turnTab.optText("retakeTabName").ifBlank { "重修课程" }))
            }
            if (turnTab.optBoolean("showAcrossMajorTab")) {
                add(SelectionTab("cross", turnTab.optText("acrossMajorTabName").ifBlank { "跨专业课程" }))
            }
            if (turnTab.optBoolean("showAllCourseTab")) add(SelectionTab("all", "全部课程"))
        }
    }

    internal fun parseLocalLesson(raw: JSONObject, selectedIds: Set<Int>): SelectionLesson? {
        val id = raw.optInt("id", -1)
        if (id <= 0) return null
        val course = raw.optJSONObject("course")
        val minor = raw.optJSONObject("minorCourse")
        val campus = raw.optJSONObject("campus")
        val teachersArr = raw.optJSONArray("teachers")
        val teachers = if (teachersArr != null) {
            List(teachersArr.length()) { teachersArr.optJSONObject(it)?.optText("nameZh").orEmpty() }
                .filter { it.isNotBlank() }
        } else emptyList()
        val minorName = minor?.optText("nameZh").orEmpty()
        val courseName = course?.optText("nameZh").orEmpty()
        val rawName = raw.optText("nameZh")
        val displayName = minorName.ifBlank { courseName.ifBlank { rawName } }
        val limit = if (raw.has("limitCount") && !raw.isNull("limitCount")) raw.optInt("limitCount") else null
        val selectedCount = parseTakenCount(raw.opt("selectedCount"))
        return SelectionLesson(
            id = id,
            code = raw.optText("code"),
            name = displayName,
            courseName = courseName,
            teachers = teachers,
            time = raw.optJSONObject("dateTimePlace")?.optText("textZh").orEmpty(),
            campus = campus?.optText("nameZh").orEmpty(),
            limitCount = limit,
            selectedCount = selectedCount,
            selected = id in selectedIds,
        )
    }
}
