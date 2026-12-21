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
    private const val STD_COUNT_BATCH = 50

    private fun JSONObject.optText(key: String): String =
        if (isNull(key)) "" else optString(key).trim().takeUnless { it.equals("null", ignoreCase = true) }.orEmpty()
    private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()
    private val TOKEN_RE = Regex("/course-selection/\\?token=([^'\"<>\\s&]+)")
    private val SHANGHAI: ZoneId = ZoneId.of("Asia/Shanghai")
    private val DT_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss")

    @Volatile private var cachedToken: String? = null
    @Volatile private var cachedTokenAtMs: Long = 0L

    fun clearTokenCache() {
        cachedToken = null
        cachedTokenAtMs = 0L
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
                val body = resp.body?.string().orEmpty()
                if (SchoolUrls.loginPage(resp.request.url)) throw SchoolSessionExpired()
                val match = TOKEN_RE.find(body) ?: throw IOException("未获取到选课令牌")
                val decoded = runCatching { URLDecoder.decode(match.groupValues[1], "UTF-8") }.getOrDefault(match.groupValues[1])
                if (decoded.length !in 100..4096 || decoded.count { it == '.' } != 2) {
                    throw IOException("选课令牌格式异常")
                }
                cachedToken = decoded
                cachedTokenAtMs = System.currentTimeMillis()
                return decoded
            }
        }
        throw IOException("选课入口跳转次数过多")
    }

    private fun getToken(client: OkHttpClient, ua: String, forceRefresh: Boolean = false): String {
        val current = cachedToken
        if (!forceRefresh && current != null && System.currentTimeMillis() - cachedTokenAtMs < TOKEN_TTL_MS) {
            return current
        }
        return fetchEntryToken(client, ua)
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
            val text = resp.body?.string().orEmpty()
            if (resp.code >= 400) throw IOException("学校选课接口返回 ${resp.code}")
            val body = runCatching { JSONObject(text) }.getOrNull() ?: throw IOException("学校选课接口返回格式异常")
            val result = body.opt("result")
            if (result != null && result != JSONObject.NULL && result != 0 && result != false && result.toString() != "0") {
                val msg = body.optText("errorMessage").ifBlank { body.optText("message") }.ifBlank { "学校选课接口拒绝了请求" }
                throw IOException(msg)
            }
            return body.opt("data")
        }
    }

    private fun <T> withSession(context: Context, block: (OkHttpClient, String, String) -> T): T {
        val app = context.applicationContext
        val jar = try {
            CasSessionManager(app).load()
        } catch (_: Exception) {
            throw CourseSelectionClient.SelectionRejected("请先登录学校账号以查看选课信息")
        }
        val ua = userAgent(app)
        var client = httpClient(jar)
        return try {
            val token = getToken(client, ua)
            block(client, ua, token)
        } catch (_: SchoolSessionExpired) {
            clearTokenCache()
            val renewed = runCatching { LocalFetch(jar, ua).renewWithTgc(); jar }.getOrNull()
                ?: throw CourseSelectionClient.SelectionRejected("学校登录态已失效，请重新登录")
            client = httpClient(renewed)
            val token = fetchEntryToken(client, ua)
            block(client, ua, token)
        }
    }

    fun turns(context: Context): List<SelectionTurn> = withSession(context) { client, ua, token ->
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

    fun lessons(context: Context, turn: SelectionTurn, scope: String? = null): SelectionCatalog =
        withSession(context) { client, ua, token ->
            val options = api(client, ua, token, "GET", "/${turn.studentId}/turn/${turn.id}/select") as? JSONObject
                ?: throw IOException("未读取到选课配置")
            val semesterId = options.optJSONObject("semester")?.optInt("id", -1) ?: -1
            if (semesterId <= 0) throw IOException("选课批次缺少学期信息")

            val selectedData = api(client, ua, token, "GET", "/selected-lessons/${turn.id}/${turn.studentId}") as? JSONArray ?: JSONArray()
            val selectedIds = buildSet {
                for (i in 0 until selectedData.length()) {
                    val id = selectedData.optJSONObject(i)?.optInt("id", -1) ?: -1
                    if (id > 0) add(id)
                }
            }

            val tabs = parseTurnTabs(options)
            val activeScope = scope?.takeIf { it.isNotBlank() }
                ?: tabs.firstOrNull()?.id
                ?: "default"

            val query = JSONObject()
                .put("turnId", turn.id)
                .put("studentId", turn.studentId)
                .put("semesterId", semesterId)
                .put("pageNo", 1)
                .put("pageSize", 200)
                .put("canSelect", 1)
            if (activeScope == "public") query.put("flag", "PUBLIC")

            val resp = api(client, ua, token, "POST", "/query-lesson/${turn.studentId}/${turn.id}", query) as? JSONObject ?: JSONObject()
            val rawLessons = resp.optJSONArray("lessons")
                ?: resp.optJSONArray("lessonList")
                ?: resp.optJSONArray("rows")
                ?: resp.optJSONArray("list")
                ?: JSONArray()
            val rawLessonsList = buildList {
                for (i in 0 until rawLessons.length()) {
                    val raw = rawLessons.optJSONObject(i) ?: continue
                    parseLocalLesson(raw, selectedIds)?.let(::add)
                }
            }
            val counts = if (rawLessonsList.isNotEmpty()) {
                runCatching { fetchLessonCounts(client, ua, token, rawLessonsList.map { it.id }) }
                    .getOrDefault(emptyMap())
            } else emptyMap()
            val lessons = rawLessonsList.map { lesson ->
                val taken = counts[lesson.id]
                if (taken != null) lesson.copy(selectedCount = taken) else lesson
            }
            val total = resp.optJSONObject("pageInfo")?.optInt("totalRows", lessons.size) ?: lessons.size
            SelectionCatalog(
                turn = turn,
                lessons = lessons,
                total = total,
                truncated = total > lessons.size,
                tabs = tabs,
                activeScope = activeScope,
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
        val selectedCount = if (raw.has("selectedCount") && !raw.isNull("selectedCount")) raw.optInt("selectedCount") else null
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
