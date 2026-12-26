package wiki.nufe.kebiao.data

import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal data class Classroom(val id: Int, val name: String, val description: String)

internal data class ClassroomPage(val rooms: List<Classroom>, val hasMore: Boolean)

internal data class ClassroomLesson(
    val name: String, val teacher: String, val weekday: Int, val week: Int, val first: Int, val last: Int,
) {
    val time get() = if (first == last) "第 $first 节" else "第 $first–$last 节"
}

internal data class ClassroomTimetable(
    val semester: String, val currentWeek: Int, val lastWeek: Int, val lessons: List<ClassroomLesson>,
)

/** 在同一账号内复用移动教务授权。令牌过期最多重试一次，只允许只读请求。 */
internal suspend fun <T> Repository.withMobileAcademic(epoch: Long, query: (AcademicClient, String) -> T): T =
    withContext(Dispatchers.IO) {
        val code = cachedProfile()?.student?.code?.takeIf { it.isNotBlank() } ?: throw SchoolSessionExpired()
        val client = academicClient()
        val session = MobileAcademicSession.current
        fun checkCurrent() {
            if (accountEpoch != epoch || needsLogin) throw SchoolSessionExpired()
        }
        fun authorize() {
            checkCurrent()
            val token = client.authorizeMobile()
            if (!ifAccountCurrent(epoch) {
                    if (needsLogin) throw SchoolSessionExpired()
                    session.set(code, token)
                }) throw SchoolSessionExpired()
        }
        checkCurrent()
        val reused = session.hasToken(code)
        if (!reused) authorize()
        val result = try {
            query(client, code)
        } catch (expired: SchoolSessionExpired) {
            if (!reused || session.hasToken(code)) throw expired
            authorize()
            query(client, code)
        }
        checkCurrent()
        result
    }

/** 仅向固定的统一认证入口发送学校 Cookie。移动应用请求关闭重定向，使用独立的无 Cookie 客户端。 */
internal class MobileAcademicClient(
    private val school: OkHttpClient,
    private val userAgent: String,
    private val baseUrl: HttpUrl = "https://jwapp.nufe.edu.cn/".toHttpUrl(),
    private val authUrl: HttpUrl = SchoolUrls.AUTH.toHttpUrl(),
    private val session: MobileAcademicSession = MobileAcademicSession.current,
) {
    private val mobile = school.newBuilder()
        .cookieJar(CookieJar.NO_COOKIES)
        .followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false)
        .build()

    fun authorize(): String {
        val login = baseUrl.resolve("eams-door/jwt/cas/login")!!
        val home = baseUrl.resolve("uniapp/index.html")!!.toString()
        // 学校门户返回的 service 内层 redirect_uri 不单独编码。
        val auth = authUrl.newBuilder().addQueryParameter("service", "$login?redirect_uri=$home").build()
        val cookies = school.cookieJar.loadForRequest(auth).filter { it.domain == auth.host && it.matches(auth) }
        if (cookies.none { it.name == "CASTGC" && it.value.isNotBlank() }) throw SchoolSessionExpired()
        val callback = redirect(Request.Builder().url(auth)
            .header("Cookie", cookies.joinToString("; ") { "${it.name}=${it.value}" }), login)
        if (callback.queryParameterNames != setOf("redirect_uri", "ticket") ||
            callback.queryParameter("redirect_uri") != home) throw SchoolSessionExpired()
        val ticket = callback.queryParameter("ticket")?.takeIf { it.isNotBlank() } ?: throw SchoolSessionExpired()
        val exchange = login.newBuilder().addQueryParameter("redirect_uri", home).addQueryParameter("ticket", ticket).build()
        val landing = redirect(Request.Builder().url(exchange), home.toHttpUrl())
        if (landing.queryParameterNames.any { it != "state" && it != "idToken" }) throw SchoolSessionExpired()
        return landing.queryParameter("idToken")?.takeIf { it.length in 1..8192 && it.all { ch -> ch in '!'..'~' } }
            ?: throw SchoolSessionExpired()
    }

    private fun redirect(builder: Request.Builder, expected: HttpUrl): HttpUrl {
        val request = builder.header("User-Agent", userAgent).build()
        return mobile.newCall(request).execute().use { response ->
            if (response.code >= 500 || response.code == 429) throw IOException("学校统一认证暂时不可用")
            if (!response.isRedirect) throw SchoolSessionExpired()
            val target = response.header("Location")?.toHttpUrlOrNull() ?: throw SchoolSessionExpired()
            if (target.newBuilder().query(null).build() != expected ||
                target.querySize != target.queryParameterNames.size) throw SchoolSessionExpired()
            target
        }
    }

    fun classmates(studentCode: String, semesterId: Int, lessonId: Int): List<Classmate> {
        require(lessonId > 0)
        val token = session.tokenFor(studentCode)
        if (courses(semesterId, token).none { it.lessonId == lessonId }) {
            throw SchoolPageException("移动教务未在你的本学期课表中列出这门课。")
        }
        // 查询期间可能退出或更换了账号，不得拿新凭据读取旧课表中的名单。
        if (session.tokenFor(studentCode) != token) throw SchoolSessionExpired()
        return parseClassmates(get("lesson/student/class-mates/$lessonId", token))
    }

    fun searchRooms(semester: Int, name: String, page: Int, idToken: String): ClassroomPage {
        require(semester > 0 && name.isNotBlank() && page > 0)
        val result = get("lesson/room/searchRooms", idToken, "semesterAssoc" to semester.toString(),
            "name" to name.trim(), "queryPage__" to "$page,$PAGE_SIZE")
        val data = result.optJSONObject("data") ?: throw IOException("教室列表格式异常")
        val rows = data.optJSONArray("data") ?: throw IOException("教室列表格式异常")
        val rooms = (0 until rows.length()).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            val id = row.positive("id") ?: return@mapNotNull null
            val title = text(row.opt("nameZh")) ?: return@mapNotNull null
            val building = row.optJSONObject("building")
            val description = listOfNotNull(
                text(building?.optJSONObject("campus")?.opt("nameZh")),
                text(building?.opt("nameZh")),
                row.positive("seatsForLesson")?.let { "$it 座" },
            ).joinToString(" · ")
            Classroom(id, title, description)
        }.distinctBy { it.id }
        val total = data.optJSONObject("_page_")?.positive("totalRows") ?: data.positive("total") ?: data.positive("totalRows")
        return ClassroomPage(rooms, if (total != null) page.toLong() * PAGE_SIZE < total else rows.length() >= PAGE_SIZE)
    }

    fun roomLessons(semester: Int, room: Classroom, idToken: String): List<ClassroomLesson> {
        require(semester > 0 && room.id > 0)
        val result = get("lesson/room/getLessons", idToken, "semesterAssoc" to semester.toString(), "roomAssoc" to room.id.toString())
        return parseRoomLessons(result.optJSONArray("data") ?: throw IOException("教室课表格式异常"), room)
    }

    fun courses(semesterId: Int, token: String): List<SemesterCourse> {
        require(semesterId > 0)
        return parseSemesterCourses(get("lesson/student/course-table/$semesterId", token).optJSONArray("data")
            ?: throw IOException("移动教务课程格式异常"))
    }

    fun calendar(semesterId: Int, token: String): SemesterCalendar {
        require(semesterId > 0)
        val semesters = get("calendar/get-all-semesters", token, door = true).optJSONArray("data")
            ?: throw IOException("校历学期格式异常")
        val events = get("calendar/get-calendar-event", token, "semesterId" to semesterId.toString(), door = true)
            .optJSONArray("data") ?: throw IOException("校历事项格式异常")
        return parseSemesterCalendar(semesterId, semesters, events)
    }

    fun todos(token: String): List<AcademicTodo> {
        val rows = get("todo/getTodos", token, door = true)
        val todos = rows.optJSONArray("todos") ?: rows.optJSONObject("data")?.optJSONArray("todos")
            ?: rows.optJSONArray("data") ?: throw IOException("教务待办格式异常")
        return (0 until todos.length()).mapNotNull { index ->
            val item = todos.optJSONObject(index) ?: return@mapNotNull null
            val name = text(item.opt("item")) ?: return@mapNotNull null
            val count = item.positive("todoCount") ?: return@mapNotNull null
            AcademicTodo(name, count)
        }
    }

    private fun get(
        path: String, token: String, vararg params: Pair<String, String>, door: Boolean = false,
    ): JSONObject {
        if (token.isBlank() || token.any { it !in '!'..'~' }) throw SchoolSessionExpired()
        val service = if (door) "eams-door" else "eams-micro-server"
        val url = baseUrl.newBuilder().addPathSegments("$service/api/v1/$path")
        params.forEach { (key, value) -> url.addQueryParameter(key, value) }
        val builder = Request.Builder().url(url.build()).header("User-Agent", userAgent)
            .header("Accept", "application/json").header("X-Id-Token", token)
        if (path == "todo/getTodos") {
            builder.header("Authorization", "JWTToken  $token").header("X-FORWARD-ID-TOKEN", token)
                .header("X-Device-Info", "Web").header("X-Terminal-Info", "")
                .header("Content-Type", "application/x-www-form-urlencoded")
        } else {
            builder.header("Authorization", token).header("userToken", token)
                .header("Content-Type", "application/json;charset=UTF-8")
        }
        fun expired(): Nothing {
            session.clear(token)
            throw SchoolSessionExpired()
        }
        mobile.newCall(builder.build()).execute().use { response ->
            if (response.code in 300..399 || response.code == 401) expired()
            if (response.code == 403) throw SchoolPageException("移动教务未向当前账号开放此服务。")
            if (!response.isSuccessful) throw IOException("移动教务请求失败")
            val body = response.body ?: throw IOException("移动教务返回空响应")
            if (body.source().request(2L * 1024 * 1024 + 1)) throw IOException("教务数据过大")
            val reply = try {
                JSONObject(body.string())
            } catch (_: JSONException) {
                throw IOException("移动教务响应格式异常")
            }
            val status = reply.optString("result", reply.optString("code", "0"))
            if (status == "401") expired()
            if (status !in setOf("0", "200") || reply.opt("success") == false) throw IOException("移动教务请求失败")
            return reply
        }
    }

    companion object {
        private const val PAGE_SIZE = 30
        private fun text(value: Any?) = (value as? String)?.trim()?.takeIf { it.isNotEmpty() && !it.equals("null", true) }

        // optInt 会截断小数，不能用来核对教室 ID。
        private fun JSONObject.positive(key: String): Int? = opt(key)?.toString()
            ?.takeIf { it.length in 1..10 && it.all { char -> char in '0'..'9' } }
            ?.toIntOrNull()?.takeIf { it > 0 }

        internal fun parseClassmates(body: JSONObject): List<Classmate> {
            val rows = body.optJSONArray("data") ?: throw IOException("移动教务名单格式异常")
            return (0 until rows.length()).mapNotNull { index ->
                val row = rows.optJSONObject(index) ?: return@mapNotNull null
                val name = text(row.opt("nameZh")) ?: text(row.opt("name")) ?: return@mapNotNull null
                val value = row.opt("code")
                val code = text(value) ?: (value as? Number)?.toString()?.toLongOrNull()?.takeIf { it > 0 }?.toString()
                Classmate(name, code, index + 1, text(row.opt("adminclass")))
            }
        }

        private val oldUnits = listOf(
            820 to 905, 915 to 1000, 1015 to 1100, 1110 to 1155, 1300 to 1345, 1355 to 1440,
            1455 to 1540, 1550 to 1635, 1645 to 1730, 1830 to 1915, 1925 to 2010, 2020 to 2105,
        )

        // 先用返回的节次。只有前后时刻与同一张作息表相符时才补缺失的节次。
        private fun units(slot: JSONObject): IntRange? {
            val first = slot.positive("startUnit")
            val last = slot.positive("endUnit")
            if (first != null && last != null) return (first..last).takeIf { last in first..24 }
            val start = slot.time("startTime").replace(":", "").toIntOrNull()
            val end = slot.time("endTime").replace(":", "").toIntOrNull()
            for (table in listOf(mobileCourseUnits, oldUnits)) {
                val a = first ?: (table.indexOfFirst { it.first == start } + 1)
                val b = last ?: (table.indexOfFirst { it.second == end } + 1)
                if (a !in 1..table.size || b !in a..table.size) continue
                if (start != null && table[a - 1].first != start || end != null && table[b - 1].second != end) continue
                return a..b
            }
            return null
        }

        internal fun parseRoomLessons(rows: JSONArray, room: Classroom): List<ClassroomLesson> {
            val lessons = mutableListOf<ClassroomLesson>()
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val name = text(row.optJSONObject("course")?.opt("nameZh")) ?: text(row.opt("nameZh")) ?: continue
                val schedules = row.optJSONArray("schedules") ?: continue
                for (j in 0 until schedules.length()) {
                    val slot = schedules.optJSONObject(j) ?: continue
                    // 同一教学班可能调换教室，逐课次核对。
                    if (slot.optJSONObject("room")?.positive("id") != room.id) continue
                    val week = slot.positive("weekIndex")?.takeIf { it <= 60 } ?: continue
                    val weekday = slot.positive("weekday")?.takeIf { it <= 7 } ?: continue
                    val units = units(slot) ?: continue
                    lessons += ClassroomLesson(name, text(slot.opt("teacherName")).orEmpty(), weekday, week, units.first, units.last)
                }
            }
            return lessons.distinct().sortedWith(compareBy({ it.weekday }, { it.first }, { it.name }))
        }
    }
}
