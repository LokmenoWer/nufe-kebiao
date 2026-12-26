package wiki.nufe.kebiao.data

import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.time.LocalDate
import java.time.OffsetDateTime
import java.util.concurrent.TimeUnit
import wiki.nufe.kebiao.diag.Diag

data class ExamMeta(
    val time: String,
    val campus: String,
    val building: String,
    val room: String,
    val type: String,
    val status: String,
    val startAt: String?,
    val endAt: String?,
    val semester: String = "",
)

data class GradeMeta(
    val courseCode: String,
    val lessonCode: String,
    val credits: Double,
    val grade: String,
    val gradePoint: Double?,
    val passed: Boolean,
    val published: Boolean,
    val courseType: String = "",
    val courseProperty: String = "",
    val compulsory: Boolean? = null,
    val semester: String = "",
)

data class AcademicEntry(
    val title: String,
    val subtitle: String = "",
    val detail: String = "",
    val badge: String = "",
    val id: Int? = null,
    val finished: Boolean = false,
    val exam: ExamMeta? = null,
    val grade: GradeMeta? = null,
)

data class AcademicGroup(
    val title: String,
    val subtitle: String,
    val items: List<AcademicEntry>,
    val isCurrent: Boolean = false,
)

data class ProgramSummary(
    val passedCredits: Double,
    val inProgressCredits: Double,
    val requiredCredits: Double,
    val passedCount: Int,
    val takingCount: Int,
    val failedCount: Int,
    val unrepairedCount: Int,
)

data class AcademicResult(
    val items: List<AcademicEntry>,
    val summary: String = "",
    val groups: List<AcademicGroup> = emptyList(),
    val semesters: List<SemesterOption> = emptyList(),
    val selectedSemesterId: Int? = null,
    val currentSemesterId: Int? = null,
    val programSummary: ProgramSummary? = null,
    val weightedGpa: Double? = null,
    val unreadNotices: Int = 0,
)

internal data class SemesterRange(
    val semesterId: Int,
    val semesterName: String,
    val startDate: LocalDate,
    val endDate: LocalDate,
)

internal data class AcademicIdentity(
    val personId: Int,
    val semesterId: Int,
    val semesters: List<SemesterOption>,
)

internal data class ParsedExam(
    val course: String,
    val time: String,
    val campus: String,
    val building: String,
    val room: String,
    val type: String,
    val status: String,
    val finished: Boolean,
    val startAt: String?,
    val endAt: String?,
)

/** Android 本机学校会话的学习助手客户端。只保留页面需要的字段，不写入本机课表。 */
class AcademicClient(
    private val jar: SchoolCookieJar,
    private val userAgent: String,
    private val baseUrl: HttpUrl = BASE.toHttpUrl(),
    private val allowed: (String) -> Boolean = SchoolUrls::allowed,
) {
    private data class Page(val url: HttpUrl, val body: String)

    private val client = OkHttpClient.Builder()
        .cookieJar(jar)
        .followRedirects(false).followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS)
        .callTimeout(35, TimeUnit.SECONDS).build()
    private var identity: AcademicIdentity? = null
    private var cachedCoursePage: Page? = null
    private var triedRosterRenewal = false
    private val mobile by lazy { MobileAcademicClient(client, userAgent) }

    private fun execute(request: Request): Page {
        if (!allowed(request.url.toString())) throw IOException("已阻止非学校地址")
        client.newCall(request.newBuilder().header("User-Agent", userAgent).build()).execute().use { response ->
            if (response.code in 300..399) throw IOException("需要处理学校跳转")
            if (response.code in 401..403) throw SchoolSessionExpired()
            if (response.code >= 400) throw IOException("学校请求失败（${response.code}）")
            val body = response.body ?: throw IOException("学校返回空响应")
            val output = ByteArrayOutputStream()
            body.byteStream().use { input ->
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val size = input.read(buffer)
                    if (size < 0) break
                    if (output.size() + size > MAX_BODY_BYTES) throw IOException("教务数据过大")
                    output.write(buffer, 0, size)
                }
            }
            val page = Page(response.request.url, output.toString("UTF-8"))
            if (SchoolUrls.loginPage(page.url)) throw SchoolSessionExpired()
            return page
        }
    }

    /** 保留重定向 Location 的 GET；JSON 接口使用学校页面实际发出的 AJAX 头。 */
    private fun getFollowing(path: String, ajax: Boolean = false, logErrorBody: Boolean = true): Page {
        var target = if (path.startsWith("https://")) path.toHttpUrl()
            else baseUrl.resolve(path) ?: throw IOException("无效学校地址")
        repeat(9) {
            if (!allowed(target.toString())) throw IOException("已阻止非学校跳转")
            val request = Request.Builder().url(target).header("User-Agent", userAgent)
            if (ajax) request.header("Accept", "application/json, text/plain, */*")
                .header("X-Requested-With", "XMLHttpRequest")
            client.newCall(request.build()).execute().use { response ->
                val location = response.header("Location")
                if (response.code in 300..399 && location != null) {
                    target = target.resolve(location) ?: throw IOException("无效学校跳转")
                    return@repeat
                }
                if (response.code in 401..403) throw SchoolSessionExpired()
                if (response.code >= 400) {
                    if (logErrorBody) {
                        val failure = runCatching { response.peekBody(2048).string() }.getOrDefault("")
                        val path = response.request.url.encodedPath.replace(Regex("/\\d+(?=/|$)"), "/#")
                        val detail = clean(failure).replace(Regex("\\b\\d{5,}\\b"), "#").take(600)
                        Diag.w("school HTTP ${response.code} path=$path body=${detail.ifEmpty { "<empty>" }}")
                    }
                    throw IOException("学校请求失败（${response.code}）")
                }
                val body = response.body ?: throw IOException("学校返回空响应")
                val text = body.byteStream().use { input ->
                    val output = ByteArrayOutputStream()
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val size = input.read(buffer)
                        if (size < 0) break
                        if (output.size() + size > MAX_BODY_BYTES) throw IOException("教务数据过大")
                        output.write(buffer, 0, size)
                    }
                    output.toString("UTF-8")
                }
                val page = Page(response.request.url, text)
                if (SchoolUrls.loginPage(page.url)) throw SchoolSessionExpired()
                return page
            }
        }
        throw IOException("学校跳转次数过多")
    }

    private fun json(path: String, logErrorBody: Boolean = true): String {
        val page = getFollowing(path, ajax = true, logErrorBody = logErrorBody)
        if (!page.body.trimStart().startsWith("{") && !page.body.trimStart().startsWith("[")) {
            throw SchoolSessionExpired()
        }
        return page.body
    }

    private fun postJson(path: String, payload: JSONObject): String {
        val body = payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType())
        val url = baseUrl.resolve(path) ?: throw IOException("无效学校地址")
        return execute(Request.Builder().url(url).post(body).header("Accept", "application/json")
            .header("X-Requested-With", "XMLHttpRequest").build()).body
    }

    private fun coursePage(): Page = cachedCoursePage ?: getFollowing("/student/for-std/course-table")
        .also { cachedCoursePage = it }

    private fun identity(): AcademicIdentity {
        identity?.let { return it }
        val parsed = parseIdentity(coursePage().body)
        return parsed.also { identity = it }
    }

    private fun featureIdentity(path: String): AcademicIdentity {
        val base = identity()
        val landing = getFollowing(path)
        val featurePerson = Regex("/(?:info|index|semester-index|search-index)/(\\d+)")
            .find(landing.url.encodedPath)?.groupValues?.get(1)?.toIntOrNull() ?: return base
        return base.copy(personId = featurePerson)
    }

    private fun semesterRanges(): List<SemesterRange> {
        // 学期目录不依赖 personId/currentSemester：即使身份字段结构变化，也要读取全部 allSemesters。
        val options = TimetableParser.semesterOptions(coursePage().body)
        if (options.isEmpty()) {
            Diag.w("semester catalog is empty")
            return semesterRangeCache.values.toList()
        }
        Diag.i("semester catalog loaded: ${options.size} semesters")
        return options.mapNotNull { option ->
            semesterRangeCache[option.id]?.let { return@mapNotNull it }
            val range = try {
                semesterRange(option, JSONObject(json("/student/ws/semester/get/${option.id}")))
            } catch (expired: SchoolSessionExpired) {
                throw expired
            } catch (error: Exception) {
                Diag.w("semester detail failed (${option.id}): ${error.javaClass.simpleName}")
                null // 单个学期缺少校历不影响考试列表及其他学期分组。
            }
            if (range != null) semesterRangeCache[option.id] = range
            range
        }
    }

    fun exams(): AcademicResult {
        val html = getFollowing("/student/for-std/exam-arrange").body
        val exams = parseExams(html)
        val items = exams.map { examEntry(it) }
        // 分组是增强信息；学期详情暂不可用时仍展示完整考试列表，并留下不含个人信息的诊断。
        val ranges = runCatching { semesterRanges() }
            .onFailure { Diag.w("semester catalog failed: ${it.javaClass.simpleName}") }
            .getOrDefault(emptyList())
        val today = LocalDate.now(java.time.ZoneId.of("Asia/Shanghai"))
        val currentSemesterId = runCatching { TimetableParser.semesterId(coursePage().body) }.getOrNull()
            ?: ranges.firstOrNull { !today.isBefore(it.startDate) && !today.isAfter(it.endDate) }?.semesterId
        val upcoming = exams.count { !it.finished }
        return AcademicResult(items, "本学期待考 $upcoming 场", groupExams(exams, ranges, currentSemesterId))
    }

    /** 供本机小组件使用的最小考试事件；不含学生或座位图数据。 */
    fun nextExam(): JSONObject? {
        val html = getFollowing("/student/for-std/exam-arrange").body
        return selectNextExam(parseExams(html), OffsetDateTime.now())
    }

    fun grades(semesterId: Int? = null): AcademicResult {
        val id = featureIdentity("/student/for-std/grade/sheet")
        val targetSemester = semesterId ?: id.semesterId
        val body = JSONObject(json("/student/for-std/grade/sheet/info/${id.personId}?semester=$targetSemester"))
        val groups = body.optJSONObject("semesterId2studentGrades") ?: throw IOException("成绩格式异常")
        val items = mutableListOf<AcademicEntry>()
        var creditSum = 0.0
        var gpSum = 0.0
        // 有些响应包含多个学期。跨学期合并会算错绩点，还会把往期成绩当作新出分。
        groups.optJSONArray(targetSemester.toString())?.let { rows ->
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val credits = row.optDouble("credits", 0.0)
                val gp = row.optDouble("gp", Double.NaN)
                val published = row.optBoolean("published")
                val passed = row.optBoolean("passed")
                if (published && !gp.isNaN() && credits > 0) {
                    creditSum += credits
                    gpSum += credits * gp
                }
                fun optClean(k: String) = if (row.isNull(k)) "" else row.optString(k).trim().let { if (it == "null") "" else it }
                val courseCode = optClean("courseCode")
                val lessonCode = optClean("lessonCode")
                val gaGrade = optClean("gaGrade")
                val badge = if (published) gaGrade.ifEmpty { "已发布" } else "未发布"
                items += AcademicEntry(
                    title = optClean("courseName").ifEmpty { courseCode.ifEmpty { "未命名课程" } },
                    subtitle = listOf(courseCode, lessonCode).filter(String::isNotEmpty).joinToString(" · "),
                    detail = "$credits 学分 · ${if (!published) "成绩未发布" else if (passed) "通过" else "未通过"}",
                    badge = badge,
                    grade = GradeMeta(
                        courseCode = courseCode,
                        lessonCode = lessonCode,
                        credits = credits,
                        grade = gaGrade,
                        gradePoint = gp.takeUnless { it.isNaN() },
                        passed = passed,
                        published = published,
                        courseType = optClean("courseType"),
                        courseProperty = optClean("courseProperty"),
                        compulsory = if (row.has("compulsory") && !row.isNull("compulsory")) row.optBoolean("compulsory") else null,
                        semester = optClean("semesterName"),
                    ),
                )
            }
        }
        val semesterOptions = id.semesters
            .filter { it.id in 1..id.semesterId }
            .sortedByDescending { it.id }
            .ifEmpty { listOf(SemesterOption(id.semesterId, id.semesterId.toString())) }
        val weightedGpa = if (creditSum > 0) gpSum / creditSum else null
        val gpText = if (weightedGpa != null) " · 加权绩点 ${"%.2f".format(weightedGpa)}" else ""
        return AcademicResult(
            items = items,
            summary = "${items.size} 门$gpText",
            semesters = semesterOptions,
            selectedSemesterId = targetSemester,
            currentSemesterId = id.semesterId,
            weightedGpa = weightedGpa,
        )
    }

    /** 优先当前学期成绩；若当前学期尚无已发布成绩，自动回退到最近一个有已发布成绩的学期（最多回看 3 个学期）。 */
    fun latestGrades(): AcademicResult {
        val current = grades(null)
        if (current.items.any { it.grade?.published == true }) return current
        val earlier = current.semesters.filter { it.id != current.selectedSemesterId }.take(3)
        for (option in earlier) {
            val candidate = runCatching { grades(option.id) }.getOrNull() ?: continue
            if (candidate.items.any { it.grade?.published == true }) return candidate
        }
        return current
    }

    fun notices(): AcademicResult {
        val body = JSONObject(json("/student/my-notification/get-notices"))
        val alerts = JSONObject(json("/student/ws/notification/get-alert-notifications"))
        val items = mutableListOf<AcademicEntry>()
        val notices = body.optJSONArray("notices") ?: JSONArray()
        for (i in 0 until notices.length()) {
            val row = notices.optJSONObject(i) ?: continue
            items += AcademicEntry(row.optString("title"), row.optString("sendDateTime"), clean(row.optString("content")),
                if (row.optBoolean("read")) "已读" else "未读")
        }
        val alertRows = alerts.optJSONArray("alertNotifications") ?: JSONArray()
        for (i in 0 until alertRows.length()) {
            val row = alertRows.optJSONObject(i) ?: continue
            items += AcademicEntry(row.optString("item", "消息提醒"), row.optString("createDateTime"), row.optString("content"), "消息")
        }
        val unread = items.count { it.badge == "未读" }
        return AcademicResult(items, "$unread 条未读", unreadNotices = unread)
    }

    fun freeRooms(date: String, units: List<Int>, campus: Int): AcademicResult {
        require(date.matches(Regex("\\d{4}-\\d{2}-\\d{2}")) && units.isNotEmpty())
        val segment = JSONObject().put("startDateTime", date).put("endDateTime", date)
            .put("startTime", "").put("endTime", "").put("units", JSONArray(units.map { it.toString() }))
        val payload = JSONObject().put("buildingId", "").put("campusId", campus).put("roomId", "")
            .put("dateTimeSegmentCmd", segment).put("seatsForLessonGte", "").put("hasDataPermission", false)
        val body = JSONObject(postJson("/student/ws/room-borrow/free-list", payload))
        val rooms = body.optJSONArray("roomList") ?: throw IOException("空闲教室格式异常")
        val items = mutableListOf<AcademicEntry>()
        fun JSONObject.cleanOpt(key: String): String =
            if (isNull(key)) "" else optString(key).trim().let { if (it.equals("null", ignoreCase = true)) "" else it }
        for (i in 0 until rooms.length()) {
            val room = rooms.optJSONObject(i) ?: continue
            val building = room.optJSONObject("building") ?: JSONObject()
            val campusName = building.optJSONObject("campus")?.cleanOpt("nameZh").orEmpty()
            val buildingName = building.cleanOpt("nameZh")
            val floor = if (room.isNull("floor")) 0 else room.optInt("floor", 0)
            val floorText = if (floor > 0) "$floor 层" else ""
            val subtitle = listOf(campusName, buildingName, floorText)
                .filter(String::isNotBlank)
                .joinToString(" · ")
            val seats = if (room.isNull("seatsForLesson")) 0 else room.optInt("seatsForLesson", 0)
            val badge = if (seats > 0) "$seats 座" else ""
            items += AcademicEntry(
                title = room.cleanOpt("nameZh").ifBlank { room.cleanOpt("code") },
                subtitle = subtitle,
                detail = room.cleanOpt("remark"),
                badge = badge,
            )
        }
        return AcademicResult(items, "$date · 第 ${units.joinToString("、")} 节 · ${items.size} 间")
    }

    fun program(): AcademicResult {
        val html = getFollowing("/student/for-std/program-completion-preview").body
        val model = JSONObject(jsObject(html, "model") ?: throw IOException("培养方案格式异常"))
        fun JSONObject.cleanOpt(key: String): String =
            if (isNull(key)) "" else optString(key).trim().let { if (it.equals("null", ignoreCase = true)) "" else it }
        fun formatCreditVal(v: Double): String =
            if (v % 1.0 == 0.0) v.toInt().toString() else "%.1f".format(v)
        val incompleteCreditsByModule = mutableMapOf<String, Double>()
        val incompleteRoot = model.optJSONObject("incompletePreviewModule")
        val hasIncompleteTree = incompleteRoot != null
        fun collectIncomplete(node: JSONObject?) {
            if (node == null) return
            val name = node.cleanOpt("nameZh")
            val fc = node.optDouble("failedCredits", Double.NaN)
            if (name.isNotEmpty() && fc.isFinite() && fc >= 0.0) {
                incompleteCreditsByModule[name] = (incompleteCreditsByModule[name] ?: 0.0) + fc
            }
            val children = node.optJSONArray("childrenModuleList") ?: return
            for (k in 0 until children.length()) {
                collectIncomplete(children.optJSONObject(k))
            }
        }
        collectIncomplete(incompleteRoot)

        val moduleKnownKeys = listOf(
            "children", "childrenModuleList", "childModuleList", "subModuleList",
            "subModules", "childrenModules", "childrenList", "childModules", "childList", "moduleList",
        )
        val courseKnownKeys = listOf("allCourseList", "courseList", "planCourseList", "requireCourseList", "moduleCourseList")
        val skipChildKeys = (courseKnownKeys + listOf("substituteCourses", "rules")).toSet()
        val moduleMarkerKeys = setOf(
            "allCourseList", "courseList", "planCourseList", "passedCredits", "requireCredits",
            "requiredCredits", "failedCredits", "children", "childrenModuleList", "subModules", "depth",
        )
        fun childModulesOf(node: JSONObject): List<JSONObject> {
            for (key in moduleKnownKeys) {
                val arr = node.optJSONArray(key)
                if (arr != null && arr.length() > 0) {
                    val list = List(arr.length()) { arr.optJSONObject(it) }.filterNotNull()
                    if (list.isNotEmpty()) return list
                }
            }
            val keys = node.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                if (key in skipChildKeys) continue
                val arr = node.optJSONArray(key) ?: continue
                if (arr.length() == 0) continue
                val first = arr.optJSONObject(0) ?: continue
                if (first.cleanOpt("nameZh").isEmpty()) continue
                val looksLikeModule = (!first.has("gradeStr") && !first.has("termsContent")) ||
                    moduleMarkerKeys.any { first.has(it) }
                if (looksLikeModule) {
                    return List(arr.length()) { arr.optJSONObject(it) }.filterNotNull()
                }
            }
            return emptyList()
        }
        fun coursesOf(node: JSONObject): List<JSONObject> {
            for (key in courseKnownKeys) {
                val arr = node.optJSONArray(key) ?: continue
                if (arr.length() > 0) {
                    val list = List(arr.length()) { arr.optJSONObject(it) }.filterNotNull()
                    if (list.isNotEmpty()) return list
                }
            }
            return emptyList()
        }

        val items = mutableListOf<AcademicEntry>()
        val moduleGroups = mutableListOf<AcademicGroup>()
        val counts = mutableMapOf("PASSED" to 0, "TAKING" to 0, "FAILED" to 0, "UNREPAIRED" to 0)
        val modules = model.optJSONArray("moduleList") ?: JSONArray()
        for (i in 0 until modules.length()) {
            val module = modules.optJSONObject(i) ?: continue
            val moduleName = module.cleanOpt("nameZh").ifBlank { "其他课程" }
            val seenKeys = mutableSetOf<String>()
            val collectedCourses = mutableListOf<Pair<String, JSONObject>>()
            fun collectCourses(node: JSONObject, subName: String) {
                for (child in childModulesOf(node)) {
                    val childName = child.cleanOpt("nameZh").ifBlank { subName }
                    collectCourses(child, childName)
                }
                for (course in coursesOf(node)) {
                    val id = course.optInt("id", 0)
                    val dedupKey = if (id > 0) "id:$id" else "${course.cleanOpt("code")}|${course.cleanOpt("nameZh")}"
                    if (seenKeys.add(dedupKey)) {
                        collectedCourses += subName to course
                    }
                }
            }
            collectCourses(module, "")

            val groupItems = mutableListOf<AcademicEntry>()
            var modPassed = 0
            var modTaking = 0
            var modPassedCredits = 0.0
            var modTakingCredits = 0.0
            for ((subName, course) in collectedCourses) {
                val result = programResult(course)
                counts[result]?.let { counts[result] = it + 1 }
                val isDone = result in setOf("PASSED", "RECOGNIZED", "SKIP", "EXEMPT")
                val courseName = course.cleanOpt("nameZh").ifBlank { course.cleanOpt("code").ifBlank { "未命名课程" } }
                val code = course.cleanOpt("code")
                val creditsVal = course.optDouble("credits", Double.NaN).takeIf { it.isFinite() && it >= 0.0 }
                val gradeStr = course.cleanOpt("gradeStr")
                val termText = programTerm(course.cleanOpt("termsContent"))
                val statusLabel = programStatusLabel(result)
                val effectiveSub = subName.ifBlank {
                    listOf("subModuleName", "moduleName", "courseTypeName")
                        .map { course.cleanOpt(it) }
                        .firstOrNull { it.isNotEmpty() && it != moduleName }
                        .orEmpty()
                }
                val subtitle = if (effectiveSub.isNotEmpty() && effectiveSub != moduleName) {
                    listOf(moduleName, effectiveSub, code).filter(String::isNotBlank).joinToString(" · ")
                } else {
                    listOf(moduleName, code).filter(String::isNotBlank).joinToString(" · ")
                }
                val detail = buildList {
                    creditsVal?.let { add("${formatCreditVal(it)} 学分") }
                    add(if (gradeStr.isNotEmpty()) "成绩：$gradeStr" else "成绩：未出成绩")
                    if (termText.isNotBlank()) add(termText)
                }.joinToString(" · ")
                val entry = AcademicEntry(
                    title = courseName,
                    subtitle = subtitle,
                    detail = detail,
                    badge = statusLabel,
                    finished = isDone,
                )
                items += entry
                groupItems += entry
                if (isDone) {
                    modPassed++
                    modPassedCredits += creditsVal ?: 0.0
                } else if (result == "TAKING") {
                    modTaking++
                    modTakingCredits += creditsVal ?: 0.0
                }
            }
            val explicitModReq = listOf("requireCredits", "requiredCredits", "planCredits", "minCredits", "requireCredit")
                .map { module.optDouble(it, Double.NaN) }
                .firstOrNull { it.isFinite() && it > 0.0 }
            val rawPassed = module.optDouble("passedCredits", Double.NaN).takeIf { it.isFinite() && it >= 0.0 }
            val rawRecognized = module.optDouble("recognizedCredits", 0.0).takeIf { it.isFinite() && it > 0.0 } ?: 0.0
            val rawSkip = module.optDouble("skipCredits", 0.0).takeIf { it.isFinite() && it > 0.0 } ?: 0.0
            val rawTaking = listOf("inCredits", "takingCredits")
                .map { module.optDouble(it, Double.NaN) }
                .firstOrNull { it.isFinite() && it > 0.0 }
            val effectivePassedCredits = when {
                rawPassed != null && explicitModReq != null && rawPassed + rawRecognized + rawSkip > explicitModReq && rawPassed <= explicitModReq -> rawPassed
                rawPassed != null -> rawPassed + rawRecognized + rawSkip
                else -> maxOf(modPassedCredits, rawRecognized + rawSkip)
            }
            val effectiveTakingCredits = rawTaking ?: modTakingCredits
            val modRemaining = incompleteCreditsByModule[moduleName]
                ?: module.optDouble("failedCredits", Double.NaN).takeIf { it.isFinite() && it >= 0.0 }
            val modRequired = when {
                explicitModReq != null -> explicitModReq
                modRemaining != null && effectivePassedCredits + modRemaining > 0.0 -> effectivePassedCredits + modRemaining
                hasIncompleteTree && moduleName !in incompleteCreditsByModule && effectivePassedCredits > 0.0 -> effectivePassedCredits
                else -> null
            }
            if (groupItems.isNotEmpty() || modRequired != null || effectivePassedCredits > 0.0 || childModulesOf(module).isNotEmpty()) {
                val groupSubtitle = buildString {
                    if (modRequired != null && modRequired > 0.0) {
                        append("已修 ${formatCreditVal(effectivePassedCredits)}/${formatCreditVal(modRequired)} 学分")
                    } else {
                        append("已修 ${formatCreditVal(effectivePassedCredits)} 学分")
                    }
                    if (effectiveTakingCredits > 0.0) append(" · 在修 ${formatCreditVal(effectiveTakingCredits)} 学分")
                    if (groupItems.isNotEmpty()) append(" · 已过 $modPassed 门")
                }
                moduleGroups += AcademicGroup(
                    title = moduleName,
                    subtitle = groupSubtitle,
                    items = groupItems,
                    isCurrent = modTaking > 0 || effectiveTakingCredits > 0.0,
                )
            }
        }
        val summary = model.optJSONObject("completionSummary") ?: JSONObject()
        val passedCredits = summary.optDouble("passedCredits", 0.0).takeUnless { it.isNaN() } ?: 0.0
        val recognizedCredits = summary.optDouble("recognizedCredits", 0.0).takeUnless { it.isNaN() } ?: 0.0
        val skipCredits = summary.optDouble("skipCredits", 0.0).takeUnless { it.isNaN() } ?: 0.0
        val earnedCredits = passedCredits + recognizedCredits + skipCredits
        val inProg = inProgressCredits(model)
        val explicitRequired = listOf("requireCredits", "requiredCredits", "planCredits", "totalCredits")
            .map { summary.optDouble(it, Double.NaN) }
            .firstOrNull { it.isFinite() && it > 0.0 }
        val hasFailedCredits = summary.has("failedCredits") && !summary.isNull("failedCredits")
        val failedCredits = summary.optDouble("failedCredits", Double.NaN).takeIf { it.isFinite() && it >= 0.0 }
        val required = explicitRequired
            ?: if (hasFailedCredits && failedCredits != null && earnedCredits + failedCredits > 0.0) {
                earnedCredits + failedCredits
            } else 0.0
        val progSummary = ProgramSummary(
            passedCredits = earnedCredits,
            inProgressCredits = inProg,
            requiredCredits = required,
            passedCount = counts["PASSED"] ?: 0,
            takingCount = counts["TAKING"] ?: 0,
            failedCount = counts["FAILED"] ?: 0,
            unrepairedCount = counts["UNREPAIRED"] ?: 0,
        )
        val text = "已完成 ${progSummary.passedCount} 门 · 未通过 ${progSummary.failedCount} 门\n在修 ${progSummary.takingCount} 门 · 未修 ${progSummary.unrepairedCount} 门\n已完成学分 ${"%.1f".format(earnedCredits)} · 在修学分 ${"%.1f".format(inProg)}"
        return AcademicResult(items, text, groups = moduleGroups, programSummary = progSummary)
    }

    fun lessons(query: String = ""): AcademicResult {
        val id = featureIdentity("/student/for-std/lesson-search")
        val body = JSONObject(json("/student/for-std/lesson-search/semester/${id.semesterId}/search/${id.personId}?queryPage__=1,100"))
        val rows = body.optJSONArray("data") ?: throw IOException("开课查询格式异常")
        val items = mutableListOf<AcademicEntry>()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            val course = row.optJSONObject("course") ?: JSONObject()
            val teachers = mutableListOf<String>()
            val assignments = row.optJSONArray("teacherAssignmentList") ?: JSONArray()
            for (j in 0 until assignments.length()) {
                assignments.optJSONObject(j)?.optJSONObject("person")?.optString("nameZh")?.takeIf(String::isNotBlank)?.let(teachers::add)
            }
            val schedule = row.optJSONObject("scheduleText")?.optJSONObject("dateTimePlacePersonText")?.optString("textZh").orEmpty()
            val haystack = "${course.optString("nameZh")} ${course.optString("code")} ${row.optString("nameZh")} ${teachers.joinToString(" ")}"
            if (query.isNotBlank() && !haystack.contains(query, true)) continue
            val limit = row.optInt("limitCount", -1)
            val count = row.optInt("stdCount", -1)
            items += AcademicEntry(course.optString("nameZh"), "${row.optString("code")} · ${teachers.joinToString("、")}", schedule,
                if (limit >= 0 && count >= 0) "余量 ${limit - count}" else "人数待定")
        }
        return AcademicResult(items, "${items.size} 个教学班")
    }

    fun otherExams(): AcademicResult {
        val html = getFollowing("/student/for-std/other-exam-signup").body
        val items = mutableListOf<AcademicEntry>()
        TABLE.findAll(html).forEach { table ->
            val rows = tableRows(table.value)
            if (rows.isEmpty()) return@forEach
            val headers = rows.first()
            val kind = when {
                headers.any("证书编号"::contains) -> "成绩"
                headers.any("准考证号"::contains) -> "考试安排"
                headers.any("金额"::contains) -> "报名"
                else -> return@forEach
            }
            rows.drop(1).forEach { row ->
                items += AcademicEntry(row.getOrElse(1) { kind }, row.getOrElse(0) { "" },
                    headers.indices.joinToString(" · ") { "${headers[it]} ${row.getOrElse(it) { ""}}" }, kind)
            }
        }
        return AcademicResult(items, "${items.size} 条等级考试记录")
    }

    fun textbooks(): AcademicResult {
        val id = featureIdentity("/student/for-std/student-info")
        val body = JSONObject(json("/student/for-std/my-textbook/search?semesterAssoc=${id.semesterId}&studentId=${id.personId}"))
        val groups = body.optJSONArray("data") ?: throw IOException("教材格式异常")
        val items = mutableListOf<AcademicEntry>()
        for (i in 0 until groups.length()) {
            val rows = groups.optJSONObject(i)?.optJSONArray("studentTextbooks") ?: continue
            for (j in 0 until rows.length()) {
                val row = rows.optJSONObject(j) ?: continue
                val book = row.optJSONObject("textbook") ?: continue
                items += AcademicEntry(book.optString("nameZh"), book.optString("author"),
                    "${book.optString("publishingHouse")} · ${book.optString("edition")}", book.optString("isbn"))
            }
        }
        return AcademicResult(items, "${items.size} 本教材")
    }

    fun adminclasses(grade: String): AcademicResult {
        val suffix = if (grade.isBlank()) "" else "&grades%5B%5D=$grade"
        val rows = JSONArray(json("/student/ws/adminclass/search-adminclass?enabled=true&bizTypeId=2$suffix"))
        val items = mutableListOf<AcademicEntry>()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            items += AcademicEntry(row.optString("nameZh"), row.optString("code"),
                "${row.optString("grade")} 级", "${row.optInt("stdCount")} 人", row.optInt("id"))
        }
        return AcademicResult(items, "${items.size} 个行政班")
    }

    fun adminclass(id: Int, selectedName: String = ""): AcademicResult {
        val semester = identity().semesterId
        val body = JSONObject(json("/student/for-std/adminclass-course-table/get-all-course-data?bizTypeId=2&semesterId=$semester&adminclassId=$id"))
        return parseAdminclass(body, id, selectedName)
    }

    /** 本机课表可能已过期或来自托管副本。用同一教务会话复核本人当学期的排课，再读取所选教学班。 */
    internal fun classmates(studentCode: String, semesterId: Int, lessonId: Int): List<Classmate> {
        require(semesterId > 0 && lessonId > 0)
        val path = SchoolUrls.printData(semesterId).removePrefix(BASE)
        val timetable = try {
            json(path, logErrorBody = false)
        } catch (expired: SchoolSessionExpired) {
            // 电脑端会话可能比统一认证先过期。移动凭据刷新后重查时也只做一次教务续期。
            if (triedRosterRenewal || !jar.hasTgc) throw expired
            triedRosterRenewal = true
            getFollowing(SchoolUrls.SSO.removePrefix(BASE), logErrorBody = false)
            json(path, logErrorBody = false)
        }
        if (!TimetableParser.hasOwnLesson(timetable, studentCode, lessonId)) {
            throw SchoolPageException("无法在你的教务课表中确认这门课，请重新导入课表。")
        }
        return mobile.classmates(studentCode, semesterId, lessonId)
    }

    internal fun authorizeMobile(): String = mobile.authorize()

    internal fun studentCourses(studentCode: String, semester: Int) =
        mobile.courses(semester, MobileAcademicSession.current.tokenFor(studentCode))

    internal fun schoolCalendar(studentCode: String, semester: Int) =
        mobile.calendar(semester, MobileAcademicSession.current.tokenFor(studentCode))

    internal fun studentTodos(studentCode: String) = mobile.todos(MobileAcademicSession.current.tokenFor(studentCode))

    internal fun searchRooms(studentCode: String, semester: Int, name: String, page: Int): ClassroomPage =
        mobile.searchRooms(semester, name, page, MobileAcademicSession.current.tokenFor(studentCode))

    internal fun roomTimetable(studentCode: String, room: Classroom, payload: Payload): ClassroomTimetable {
        val semesterId = payload.semesterId?.toIntOrNull() ?: throw SchoolPageException("请先重新导入本学期课表。")
        val lessons = mobile.roomLessons(semesterId, room, MobileAcademicSession.current.tokenFor(studentCode))
        val last = maxOf(18, lessons.maxOfOrNull { it.week } ?: 1)
        val current = payload.week?.week?.takeIf { it in 1..last } ?: 1
        return ClassroomTimetable(payload.semester.orEmpty(), current, last, lessons)
    }

    fun profile(): AcademicResult {
        val page = getFollowing("/student/for-std/student-info")
        val html = page.body
        val items = profileFields(html)
        if (items.isEmpty()) {
            val counts = listOf("table", "tr", "td", "th", "div", "form", "a").joinToString(" ") { tag ->
                "$tag=${Regex("<$tag\\b", RegexOption.IGNORE_CASE).findAll(html).count()}"
            }
            val path = page.url.encodedPath.replace(Regex("/\\d+(?=/|$)"), "/#")
            Diag.w("profile parser empty path=$path $counts")
        }
        return AcademicResult(items, "学校学籍信息")
    }

    companion object {
        private const val BASE = "https://jwxt.nufe.edu.cn"
        private const val MAX_BODY_BYTES = 8 * 1024 * 1024
        private val ROW = Regex("<tr\\b([^>]*)>(.*?)</tr>", RegexOption.DOT_MATCHES_ALL)
        private val CELLS = Regex("<td\\b[^>]*>(.*?)</td>", RegexOption.DOT_MATCHES_ALL)
        private val SPANS = Regex("<span[^>]*>(.*?)</span>", RegexOption.DOT_MATCHES_ALL)
        private val TABLE = Regex("<table\\b[^>]*>.*?</table>", RegexOption.DOT_MATCHES_ALL)
        private val EXAM_TIME = Regex("class=.time[^>]*>(.*?)</div>", RegexOption.DOT_MATCHES_ALL)
        private val EXAM_COURSE = Regex("<span[^>]*font-weight:\\s*bold[^>]*>(.*?)</span>", RegexOption.DOT_MATCHES_ALL)
        private val EXAM_TYPE = Regex("tag-span[^>]*>(.*?)</span>", RegexOption.DOT_MATCHES_ALL)
        private val EXAM_TIME_PARTS = Regex("(\\d{4}-\\d{2}-\\d{2}) (\\d{2}:\\d{2})~(\\d{2}:\\d{2})")
        private val EXAM_FINISHED = Regex("data-finished\\s*=\\s*[\"']true[\"']")
        private data class CachedResult(val value: AcademicResult, val cachedAtMs: Long)

        private val semesterRangeCache = java.util.concurrent.ConcurrentHashMap<Int, SemesterRange>()
        private val resultCache = java.util.concurrent.ConcurrentHashMap<String, CachedResult>()

        internal fun cachedResult(key: String): AcademicResult? = resultCache[key]?.value

        internal fun isCacheFresh(
            key: String,
            ttlMs: Long,
            nowMs: Long = System.currentTimeMillis(),
        ): Boolean {
            val entry = resultCache[key] ?: return false
            return nowMs - entry.cachedAtMs in 0 until ttlMs
        }

        internal fun putCachedResult(
            key: String,
            value: AcademicResult,
            nowMs: Long = System.currentTimeMillis(),
        ) {
            resultCache[key] = CachedResult(value, nowMs)
        }

        fun clearCache() {
            MobileAcademicSession.current.clear()
            resultCache.clear()
            semesterRangeCache.clear()
        }
        private val profileAllowed = setOf("姓名", "学号", "年级", "学历层次", "学生类别", "专业院系", "专业", "专业方向", "行政班")

        internal fun profileFields(html: String): List<AcademicEntry> {
            val fields = linkedMapOf<String, String>()
            TABLE.findAll(html).forEach { table ->
                tableRows(table.value).forEach { row ->
                    for (i in row.indices) {
                        val key = row[i].trim().trimEnd('：', ':')
                        if (key !in profileAllowed || fields.containsKey(key)) continue
                        var value = ""
                        for (j in i + 1 until row.size) {
                            val candidate = row[j].trim()
                            val candidateKey = candidate.trimEnd('：', ':')
                            if (candidateKey in profileAllowed || candidate.endsWith('：') || candidate.endsWith(':')) break
                            if (candidate.isNotEmpty()) { value = candidate; break }
                        }
                        if (value.isNotEmpty()) fields[key] = value
                    }
                }
            }
            return fields.map { AcademicEntry(it.key, it.value) }
        }

        /** 部分班级没有 adminclass 元数据，但 lessons 仍然有效；以用户从行政班列表选择的班级作标题。 */
        internal fun parseAdminclass(body: JSONObject, id: Int, selectedName: String): AcademicResult {
            val classInfo = body.optJSONObject("adminclass")
            if (classInfo != null && classInfo.optInt("id") != id) throw IOException("学校返回了不同班级")
            val rows = body.optJSONArray("lessons") ?: JSONArray()
            val items = mutableListOf<AcademicEntry>()
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val course = row.optJSONObject("course") ?: JSONObject()
                val selected = row.optInt("stdCount", -1)
                val limit = row.optInt("limitCount", -1)
                items += AcademicEntry(
                    course.optString("nameZh").ifBlank { row.optString("nameZh") }, row.optString("code"),
                    row.optJSONObject("scheduleText")?.optJSONObject("dateTimePlacePersonText")?.optString("textZh").orEmpty(),
                    if (selected >= 0 && limit >= 0) "$selected/$limit 人" else "", row.optInt("id"),
                )
            }
            val name = classInfo?.optString("nameZh")?.ifBlank { selectedName } ?: selectedName
            val week = body.optInt("currentWeek", 0)
            val summary = listOf(name.ifBlank { "班级课表" }, if (week > 0) "第 $week 周" else "本学期", "${items.size} 门")
            return AcademicResult(items, summary.joinToString(" · "))
        }

        internal fun parseIdentity(html: String): AcademicIdentity {
            val person = Regex("\\bpersonId\\s*=\\s*(\\d+)").find(html)?.groupValues?.get(1)?.toIntOrNull()
                ?: throw IOException("课表页缺少学生标识")
            // 复用能识别引号、嵌套对象和顶层 id 的课表解析器，避免误取 calendarAssoc.id。
            return AcademicIdentity(person, TimetableParser.semesterId(html), TimetableParser.semesterOptions(html))
        }

        internal fun dateOnly(value: Any?): LocalDate? = runCatching {
            LocalDate.parse((value as? String)?.take(10).orEmpty())
        }.getOrNull()

        internal fun semesterRange(option: SemesterOption, detail: JSONObject): SemesterRange? {
            if (!detail.isNull("id") && detail.optInt("id", option.id) != option.id) return null
            val start = listOf("startDate", "beginDate", "startOn", "start")
                .firstNotNullOfOrNull { dateOnly(detail.opt(it)) } ?: return null
            val end = listOf("endDate", "endOn", "end")
                .firstNotNullOfOrNull { dateOnly(detail.opt(it)) } ?: return null
            if (end < start) return null
            return SemesterRange(option.id, option.name.ifBlank { option.id.toString() }, start, end)
        }

        internal fun examEntry(exam: ParsedExam, semester: String = "") = AcademicEntry(
            title = exam.course,
            subtitle = exam.time,
            detail = listOf(exam.campus, exam.building, exam.room).filter(String::isNotBlank).joinToString(" · "),
            badge = exam.type.ifBlank { exam.status },
            finished = exam.finished,
            exam = ExamMeta(
                time = exam.time,
                campus = exam.campus,
                building = exam.building,
                room = exam.room,
                type = exam.type,
                status = exam.status,
                startAt = exam.startAt,
                endAt = exam.endAt,
                semester = semester,
            ),
        )

        /** 与网页一致：学期按开始日期倒序，边界日期计入学期，当前学期即使暂无考试也保留，范围外记录单独保留。 */
        internal fun groupExams(
            exams: List<ParsedExam>,
            ranges: List<SemesterRange>,
            currentSemesterId: Int? = null,
        ): List<AcademicGroup> {
            val ordered = ranges.sortedWith(compareBy<SemesterRange>({ it.startDate }, { it.semesterId }).reversed())
            val grouped = ordered.map { it to mutableListOf<ParsedExam>() }
            val ungrouped = mutableListOf<ParsedExam>()
            exams.forEach { exam ->
                val date = dateOnly(exam.startAt?.ifBlank { null } ?: exam.time)
                val target = if (date == null) null else grouped.firstOrNull { (range, _) ->
                    date >= range.startDate && date <= range.endDate
                }
                if (target == null) ungrouped += exam else target.second += exam
            }
            val result = mutableListOf<AcademicGroup>()
            grouped.forEach { (range, rows) ->
                val isCurrent = currentSemesterId != null && range.semesterId == currentSemesterId
                if (rows.isNotEmpty() || isCurrent) result += AcademicGroup(
                    range.semesterName, "${range.startDate} 至 ${range.endDate}",
                    rows.map { examEntry(it, range.semesterName) },
                    isCurrent = isCurrent,
                )
            }
            if (ungrouped.isNotEmpty()) result += AcademicGroup(
                "未匹配学期", "考试缺少日期，或日期不在已获取的学期范围内", ungrouped.map { examEntry(it) },
            )
            return result
        }

        internal fun clean(value: String): String = value.replace(Regex("<[^>]+>"), " ")
            .replace(Regex("\\s+"), " ").trim()

        /** 必须先按原始 HTML 单元格提取字段；提前 clean 会把课程和地点的 span 一并删掉。 */
        internal fun parseExams(html: String): List<ParsedExam> {
            val exams = mutableListOf<ParsedExam>()
            ROW.findAll(html).forEach { match ->
                val attrs = match.groupValues[1]
                if (!attrs.contains("data-finished")) return@forEach
                val cells = CELLS.findAll(match.groupValues[2]).map { it.groupValues[1] }.toList()
                if (cells.size != 3) return@forEach
                val time = EXAM_TIME.find(cells[0])?.let { clean(it.groupValues[1]) }.orEmpty()
                val parts = EXAM_TIME_PARTS.matchEntire(time)
                val startAt = parts?.let { "${it.groupValues[1]}T${it.groupValues[2]}:00+08:00" }
                val endAt = parts?.let { "${it.groupValues[1]}T${it.groupValues[3]}:00+08:00" }
                val places = SPANS.findAll(cells[0]).map { clean(it.groupValues[1]) }.toList()
                val course = EXAM_COURSE.find(cells[1])?.let { clean(it.groupValues[1]) }.orEmpty()
                val type = EXAM_TYPE.find(cells[1])?.let { clean(it.groupValues[1]) }.orEmpty()
                exams += ParsedExam(
                    course = course,
                    time = time,
                    campus = places.getOrElse(0) { "" },
                    building = places.getOrElse(1) { "" },
                    room = places.getOrElse(2) { "" },
                    type = type,
                    status = clean(cells[2]),
                    finished = EXAM_FINISHED.containsMatchIn(attrs),
                    startAt = startAt,
                    endAt = endAt,
                )
            }
            return exams
        }

        internal fun selectNextExam(exams: List<ParsedExam>, now: OffsetDateTime): JSONObject? {
            val upcoming = exams.filter { exam ->
                if (exam.finished || exam.startAt == null || exam.endAt == null) return@filter false
                runCatching { OffsetDateTime.parse(exam.startAt).isAfter(now) }.getOrDefault(false)
            }
            val exam = upcoming.minByOrNull { OffsetDateTime.parse(it.startAt).toInstant() } ?: return null
            return JSONObject().put("course", exam.course)
                .put("start_at", requireNotNull(exam.startAt)).put("end_at", requireNotNull(exam.endAt))
                .put("time", exam.time).put("campus", exam.campus)
                .put("building", exam.building).put("room", exam.room)
                .put("type", exam.type.ifBlank { "考试" })
        }

        internal fun programResult(course: JSONObject): String = listOf("finalResultType", "resultType", "systemResultType")
            .map { course.optJSONObject(it)?.optString("\$name").orEmpty() }
            .firstOrNull(String::isNotBlank).orEmpty()

        internal fun programStatusLabel(result: String): String = when (result) {
            "PASSED" -> "已完成"
            "TAKING" -> "在修"
            "FAILED" -> "未通过"
            "UNREPAIRED" -> "未修"
            "RECOGNIZED" -> "已认定"
            "SKIP", "EXEMPT" -> "免修"
            else -> "状态待确认"
        }

        internal fun programTerm(value: String): String {
            if (value.isBlank()) return "未指定学期"
            return value.split(',').map { part ->
                val match = Regex("TERM_(\\d+)", RegexOption.IGNORE_CASE).matchEntire(part.trim())
                match?.groupValues?.get(1)?.toIntOrNull()?.let { "第 $it 学期" } ?: "学期待确认"
            }.distinct().joinToString("、")
        }

        /** 学校汇总可能为 0；优先非零汇总，否则汇总明细中状态为 TAKING 的课程。 */
        internal fun inProgressCredits(model: JSONObject): Double {
            val summary = model.optJSONObject("completionSummary")
            if (summary != null) {
                for (key in listOf("inCredits", "takingCredits")) {
                    val value = summary.optDouble(key)
                    if (!value.isNaN() && value > 0) return value
                }
            }
            var total = 0.0
            val modules = model.optJSONArray("moduleList") ?: return total
            for (i in 0 until modules.length()) {
                val courses = modules.optJSONObject(i)?.optJSONArray("allCourseList") ?: continue
                for (j in 0 until courses.length()) {
                    val course = courses.optJSONObject(j) ?: continue
                    if (programResult(course) == "TAKING") total += course.optDouble("credits", 0.0)
                }
            }
            return total
        }

        private fun tableRows(table: String): List<List<String>> = ROW.findAll(table).map { row ->
            // ROW 的第 1 组是 tr 属性，第 2 组才是包含单元格的行内容。
            Regex("<t[dh]\\b[^>]*>(.*?)</t[dh]>", RegexOption.DOT_MATCHES_ALL)
                .findAll(row.groupValues[2]).map { clean(it.groupValues[1]) }.toList()
        }.filter(List<String>::isNotEmpty).toList()

        /** 提取并转换学校页面的单引号 JS 对象为 JSON，支持嵌套括号和字符串中的括号。 */
        internal fun jsObject(html: String, name: String): String? {
            val startMatch = Regex("\\b(?:var|let|const)\\s+${Regex.escape(name)}\\s*=").find(html) ?: return null
            val start = html.substring(startMatch.range.last + 1).indexOfFirst { it == '{' || it == '[' }
                .let { if (it < 0) return null else startMatch.range.last + 1 + it }
            val opening = html[start]
            val closing = if (opening == '{') '}' else ']'
            var depth = 0
            var quote = ' '
            var escaped = false
            for (i in start until html.length) {
                val ch = html[i]
                if (quote != ' ') {
                    if (escaped) escaped = false
                    else if (ch == '\\') escaped = true
                    else if (ch == quote) quote = ' '
                    continue
                }
                if (ch == '\'' || ch == '"') quote = ch
                else if (ch == opening) depth++
                else if (ch == closing && --depth == 0) return jsQuotes(html.substring(start..i))
            }
            return null
        }

        private fun jsQuotes(raw: String): String {
            val out = StringBuilder(raw.length)
            var quote = ' '
            var escaped = false
            raw.forEach { ch ->
                if (quote == ' ') {
                    if (ch == '\'' || ch == '"') { quote = ch; out.append('"') } else out.append(ch)
                    return@forEach
                }
                if (escaped) {
                    if (ch == '\'' && quote == '\'') out.append('\'') else out.append('\\').append(ch)
                    escaped = false
                    return@forEach
                }
                if (ch == '\\') { escaped = true; return@forEach }
                if (ch == quote) { quote = ' '; out.append('"'); return@forEach }
                if (ch == '"' && quote == '\'') out.append('\\')
                out.append(ch)
            }
            return out.toString()
        }
    }
}
