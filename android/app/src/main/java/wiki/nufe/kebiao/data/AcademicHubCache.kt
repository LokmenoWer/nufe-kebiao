package wiki.nufe.kebiao.data

import android.content.Context
import android.util.AtomicFile
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONArray
import org.json.JSONObject

/**
 * 学业Hub 加密本地缓存（academic_hub.enc）：
 * 按模块变化频率分项记录时间戳，冷启动 0ms 秒出可视化总览与已缓存子页，
 * 超过保鲜期再在后台静默刷新；退出/清数据/切换账号时同步销毁。
 */
internal object AcademicHubCache {
    private const val FILE_NAME = "academic_hub.enc"
    private const val PURPOSE = "academic-hub-v1"
    const val TTL_PROGRAM_MS = 24 * 60 * 60_000L
    const val TTL_GRADES_MS = 6 * 60 * 60_000L
    const val TTL_EXAMS_MS = 6 * 60 * 60_000L
    const val TTL_NOTICES_MS = 2 * 60 * 60_000L

    data class Section(val result: AcademicResult, val fetchedAtMs: Long) {
        fun isFresh(ttlMs: Long, nowMs: Long = System.currentTimeMillis()): Boolean =
            nowMs - fetchedAtMs in 0 until ttlMs
    }

    data class Snapshot(
        val program: Section? = null,
        val exams: Section? = null,
        val grades: Section? = null,
        val notices: Section? = null,
    )

    private val lock = Any()
    @Volatile
    private var memory: Snapshot? = null
    private val _version = MutableStateFlow(0L)
    val version: StateFlow<Long> = _version

    fun peek(): Snapshot? = memory

    fun load(context: Context): Snapshot {
        memory?.let { return it }
        return synchronized(lock) {
            memory?.let { return it }
            val file = AtomicFile(File(context.applicationContext.filesDir, FILE_NAME))
            val loaded = if (!file.baseFile.exists()) {
                Snapshot()
            } else {
                runCatching {
                    val plain = String(DeviceKeys.decrypt(file.readFully(), PURPOSE), Charsets.UTF_8)
                    fromJson(JSONObject(plain))
                }.getOrElse { Snapshot() }
            }
            memory = loaded
            seedProcessCache(loaded)
            loaded
        }
    }

    fun update(context: Context, transform: (Snapshot) -> Snapshot): Snapshot {
        return synchronized(lock) {
            val base = memory ?: load(context)
            val next = transform(base)
            memory = next
            seedProcessCache(next)
            _version.value = _version.value + 1
            runCatching {
                val file = AtomicFile(File(context.applicationContext.filesDir, FILE_NAME))
                val bytes = DeviceKeys.encrypt(toJson(next).toString().toByteArray(Charsets.UTF_8), PURPOSE)
                val out = file.startWrite()
                try {
                    out.write(bytes)
                    file.finishWrite(out)
                } catch (e: Exception) {
                    file.failWrite(out)
                    throw e
                }
            }
            next
        }
    }

    fun clear(context: Context) {
        synchronized(lock) {
            memory = null
            AcademicClient.clearCache()
            AtomicFile(File(context.applicationContext.filesDir, FILE_NAME)).delete()
            _version.value = _version.value + 1
        }
    }

    private fun seedProcessCache(snap: Snapshot) {
        snap.program?.let { AcademicClient.putCachedResult("program", it.result, it.fetchedAtMs) }
        snap.exams?.let { AcademicClient.putCachedResult("exams", it.result, it.fetchedAtMs) }
        snap.notices?.let { AcademicClient.putCachedResult("notices", it.result, it.fetchedAtMs) }
        snap.grades?.let { section ->
            val grades = section.result
            grades.selectedSemesterId?.let { AcademicClient.putCachedResult("grades:$it", grades, section.fetchedAtMs) }
            if (grades.selectedSemesterId == grades.currentSemesterId) {
                AcademicClient.putCachedResult("grades:current", grades, section.fetchedAtMs)
            }
        }
    }

    internal fun toJson(snapshot: Snapshot): JSONObject = JSONObject().apply {
        put("schema_version", 1)
        snapshot.program?.let { put("program", sectionToJson(it)) }
        snapshot.exams?.let { put("exams", sectionToJson(it)) }
        snapshot.grades?.let { put("grades", sectionToJson(it)) }
        snapshot.notices?.let { put("notices", sectionToJson(it)) }
    }

    internal fun fromJson(root: JSONObject): Snapshot = Snapshot(
        program = root.optJSONObject("program")?.let(::sectionFromJson),
        exams = root.optJSONObject("exams")?.let(::sectionFromJson),
        grades = root.optJSONObject("grades")?.let(::sectionFromJson),
        notices = root.optJSONObject("notices")?.let(::sectionFromJson),
    )

    private fun sectionToJson(section: Section): JSONObject = JSONObject()
        .put("fetched_at", section.fetchedAtMs)
        .put("result", resultToJson(section.result))

    private fun sectionFromJson(o: JSONObject): Section? {
        val resObj = o.optJSONObject("result") ?: return null
        val fetched = o.optLong("fetched_at", 0L)
        return Section(resultFromJson(resObj), fetched)
    }

    private fun resultToJson(r: AcademicResult): JSONObject = JSONObject().apply {
        put("summary", r.summary)
        put("unread_notices", r.unreadNotices)
        r.selectedSemesterId?.let { put("selected_semester_id", it) }
        r.currentSemesterId?.let { put("current_semester_id", it) }
        r.weightedGpa?.let { put("weighted_gpa", it) }
        put("items", JSONArray(r.items.map(::entryToJson)))
        put("groups", JSONArray(r.groups.map { g ->
            JSONObject()
                .put("title", g.title)
                .put("subtitle", g.subtitle)
                .put("is_current", g.isCurrent)
                .put("items", JSONArray(g.items.map(::entryToJson)))
        }))
        put("semesters", JSONArray(r.semesters.map { s ->
            JSONObject().put("id", s.id).put("name", s.name)
        }))
        r.programSummary?.let { p ->
            put(
                "program_summary",
                JSONObject()
                    .put("passed_credits", p.passedCredits)
                    .put("in_progress_credits", p.inProgressCredits)
                    .put("required_credits", p.requiredCredits)
                    .put("estimated_required_credits", p.estimatedRequiredCredits)
                    .put("passed_count", p.passedCount)
                    .put("taking_count", p.takingCount)
                    .put("failed_count", p.failedCount)
                    .put("unrepaired_count", p.unrepairedCount),
            )
        }
    }

    private fun resultFromJson(o: JSONObject): AcademicResult {
        val items = o.optJSONArray("items").objects().map(::entryFromJson)
        val groups = o.optJSONArray("groups").objects().map { g ->
            AcademicGroup(
                title = g.optString("title"),
                subtitle = g.optString("subtitle"),
                items = g.optJSONArray("items").objects().map(::entryFromJson),
                isCurrent = g.optBoolean("is_current"),
            )
        }
        val semesters = o.optJSONArray("semesters").objects().map { s ->
            SemesterOption(id = s.optInt("id"), name = s.optString("name"))
        }
        val prog = o.optJSONObject("program_summary")?.let { p ->
            ProgramSummary(
                passedCredits = p.optDouble("passed_credits", 0.0),
                inProgressCredits = p.optDouble("in_progress_credits", 0.0),
                requiredCredits = p.optDouble("required_credits", 0.0),
                estimatedRequiredCredits = p.optDouble("estimated_required_credits", Double.NaN)
                    .takeIf { it.isFinite() && it > 0 },
                passedCount = p.optInt("passed_count"),
                takingCount = p.optInt("taking_count"),
                failedCount = p.optInt("failed_count"),
                unrepairedCount = p.optInt("unrepaired_count"),
            )
        }
        val gpa = if (o.has("weighted_gpa") && !o.isNull("weighted_gpa")) o.optDouble("weighted_gpa") else null
        return AcademicResult(
            items = items,
            summary = o.optString("summary"),
            groups = groups,
            semesters = semesters,
            selectedSemesterId = if (o.has("selected_semester_id") && !o.isNull("selected_semester_id")) o.optInt("selected_semester_id") else null,
            currentSemesterId = if (o.has("current_semester_id") && !o.isNull("current_semester_id")) o.optInt("current_semester_id") else null,
            programSummary = prog,
            weightedGpa = gpa,
            unreadNotices = o.optInt("unread_notices"),
        )
    }

    private fun entryToJson(e: AcademicEntry): JSONObject = JSONObject().apply {
        put("title", e.title)
        put("subtitle", e.subtitle)
        put("detail", e.detail)
        put("badge", e.badge)
        e.id?.let { put("id", it) }
        put("finished", e.finished)
        e.exam?.let { ex ->
            put(
                "exam",
                JSONObject()
                    .put("time", ex.time)
                    .put("campus", ex.campus)
                    .put("building", ex.building)
                    .put("room", ex.room)
                    .put("type", ex.type)
                    .put("status", ex.status)
                    .put("start_at", ex.startAt ?: JSONObject.NULL)
                    .put("end_at", ex.endAt ?: JSONObject.NULL)
                    .put("semester", ex.semester),
            )
        }
        e.grade?.let { gr ->
            put(
                "grade",
                JSONObject()
                    .put("course_code", gr.courseCode)
                    .put("lesson_code", gr.lessonCode)
                    .put("credits", gr.credits)
                    .put("grade", gr.grade)
                    .put("grade_point", gr.gradePoint ?: JSONObject.NULL)
                    .put("passed", gr.passed)
                    .put("published", gr.published)
                    .put("course_type", gr.courseType)
                    .put("course_property", gr.courseProperty)
                    .put("compulsory", gr.compulsory ?: JSONObject.NULL)
                    .put("semester", gr.semester),
            )
        }
    }

    private fun entryFromJson(o: JSONObject): AcademicEntry {
        val exam = o.optJSONObject("exam")?.let { ex ->
            ExamMeta(
                time = ex.optString("time"),
                campus = ex.optString("campus"),
                building = ex.optString("building"),
                room = ex.optString("room"),
                type = ex.optString("type"),
                status = ex.optString("status"),
                startAt = ex.cleanStr("start_at"),
                endAt = ex.cleanStr("end_at"),
                semester = ex.optString("semester"),
            )
        }
        val grade = o.optJSONObject("grade")?.let { gr ->
            GradeMeta(
                courseCode = gr.optString("course_code"),
                lessonCode = gr.optString("lesson_code"),
                credits = gr.optDouble("credits", 0.0),
                grade = gr.optString("grade"),
                gradePoint = if (gr.has("grade_point") && !gr.isNull("grade_point")) gr.optDouble("grade_point") else null,
                passed = gr.optBoolean("passed"),
                published = gr.optBoolean("published"),
                courseType = gr.optString("course_type"),
                courseProperty = gr.optString("course_property"),
                compulsory = if (gr.has("compulsory") && !gr.isNull("compulsory")) gr.optBoolean("compulsory") else null,
                semester = gr.optString("semester"),
            )
        }
        return AcademicEntry(
            title = o.optString("title"),
            subtitle = o.optString("subtitle"),
            detail = o.optString("detail"),
            badge = o.optString("badge"),
            id = if (o.has("id") && !o.isNull("id")) o.optInt("id") else null,
            finished = o.optBoolean("finished"),
            exam = exam,
            grade = grade,
        )
    }

    private fun JSONObject.cleanStr(key: String): String? =
        if (!has(key) || isNull(key)) null else optString(key).ifBlank { null }

    private fun JSONArray?.objects(): List<JSONObject> =
        if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }
}
