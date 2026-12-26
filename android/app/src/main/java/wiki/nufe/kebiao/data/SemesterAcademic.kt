package wiki.nufe.kebiao.data

import java.io.IOException
import java.time.LocalDate
import org.json.JSONArray
import org.json.JSONObject

// 来自移动教务 /system/course-units，数字为本地 HHmm。课次自带的节次和时间优先。
internal val mobileCourseUnits = listOf(
    820 to 900, 905 to 945, 1000 to 1040, 1045 to 1125, 1135 to 1215,
    1330 to 1410, 1415 to 1455, 1510 to 1550, 1555 to 1635, 1645 to 1725,
    1830 to 1910, 1920 to 2000, 2010 to 2050,
)

internal data class CourseMeeting(
    val date: LocalDate,
    val original: LocalDate?,
    val start: String,
    val end: String,
    val room: String,
    val teacher: String,
)

internal data class SemesterCourse(
    val lessonId: Int,
    val name: String,
    val code: String,
    val count: Int?,
    val courseType: String,
    val credits: Double?,
    val teachers: List<String>,
    val unpublished: Boolean,
    val meetings: List<CourseMeeting>,
)

internal data class CalendarEvent(val name: String, val start: LocalDate, val end: LocalDate)

internal data class SemesterCalendar(
    val start: LocalDate, val end: LocalDate, val weeks: Int,
    val sundayFirst: Boolean, val events: List<CalendarEvent>,
) {
    /** 已有课表可能只生成到最后一节课，补齐校历末尾的无课周，保持课表的周一锚点。 */
    fun completeWeeks(existing: List<WeekBlock>): List<WeekBlock> {
        if (weeks !in 1..60 || existing.size >= weeks) return existing
        val first = existing.firstOrNull()?.let { runCatching { LocalDate.parse(it.monday) }.getOrNull() }
            ?: start.minusDays((start.dayOfWeek.value - 1).toLong())
        return existing + (existing.size until weeks).map { index ->
            val monday = first.plusWeeks(index.toLong())
            WeekBlock(index + 1, monday.toString(), (0L..6L).map { offset ->
                Day(monday.plusDays(offset).toString(), offset.toInt() + 1, index + 1, emptyList(), emptyList())
            })
        }
    }
}

internal data class AcademicTodo(val name: String, val count: Int)

private fun text(value: Any?): String =
    (value as? String)?.trim()?.takeUnless { it.equals("null", true) }.orEmpty()

private fun JSONObject.number(key: String) = opt(key)?.toString()?.toIntOrNull()?.takeIf { it > 0 }

private fun JSONObject.date(key: String): LocalDate? =
    runCatching { LocalDate.parse(text(opt(key)).take(10)) }.getOrNull()

internal fun JSONObject.time(key: String): String {
    val raw = opt(key)?.toString()?.replace(":", "").orEmpty()
    if (raw.length !in 3..4 || raw.any { it !in '0'..'9' }) return ""
    val padded = raw.padStart(4, '0')
    if (padded.take(2).toInt() > 23 || padded.takeLast(2).toInt() > 59) return ""
    return "${padded.take(2)}:${padded.takeLast(2)}"
}

private fun JSONArray.objects() = (0 until length()).mapNotNull { optJSONObject(it) }

internal fun parseSemesterCourses(rows: JSONArray): List<SemesterCourse> =
    rows.objects().mapNotNull { item ->
        val lessonId = item.number("id") ?: return@mapNotNull null
        val course = item.optJSONObject("course")
        val title = text(course?.opt("nameZh")).ifEmpty { text(item.opt("nameZh")) }
        if (title.isBlank()) return@mapNotNull null
        val teachers = item.optJSONArray("teacherAssignmentList") ?: JSONArray()
        val slots = item.optJSONArray("schedules") ?: JSONArray()
        val meetings = slots.objects().mapNotNull meeting@{ slot ->
            val day = slot.date("date") ?: return@meeting null
            CourseMeeting(
                day, slot.date("originalDate")?.takeUnless { it == day }, slot.time("startTime"), slot.time("endTime"),
                text(slot.optJSONObject("room")?.opt("nameZh")).ifEmpty { text(slot.opt("customPlace")) },
                text(slot.opt("teacherName")),
            )
        }.sortedWith(compareBy({ it.date }, { it.start }))
        SemesterCourse(
            lessonId, title, text(item.opt("code")), item.number("stdCount"),
            text(item.optJSONObject("courseType")?.opt("nameZh")),
            course?.optDouble("credits")?.takeIf { it in 0.0..1000.0 },
            (0 until teachers.length()).map { text(teachers.opt(it)) }.filter { it.isNotBlank() },
            item.optString("scheduleState") == "unpublish", meetings,
        )
    }.distinctBy { it.lessonId }

internal fun parseSemesterCalendar(semesterId: Int, semesters: JSONArray, events: JSONArray): SemesterCalendar {
    val semester = semesters.objects().firstOrNull { it.number("id") == semesterId }
        ?: throw SchoolPageException("校历中暂无这个学期。")
    val start = semester.date("startDate")
    val end = semester.date("endDate")
    val weeks = semester.optJSONArray("weekIndices")?.length() ?: 0
    if (start == null || end == null || start > end || weeks !in 1..60) throw IOException("校历日期或周次格式异常")
    val normalized = events.objects().mapNotNull { row ->
        val a = row.date("startDate") ?: return@mapNotNull null
        val b = row.date("endDate") ?: return@mapNotNull null
        val name = text(row.opt("nameZh")).ifEmpty { text(row.opt("name")) }
        if (name.isBlank() || b < a) return@mapNotNull null
        CalendarEvent(name, a, b)
    }.sortedBy { it.start }
    return SemesterCalendar(start, end, weeks, semester.optBoolean("weekStartOnSunday"), normalized)
}
