package wiki.nufe.kebiao.data

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import org.json.JSONObject

private val SELECTION_ZONE: ZoneId = ZoneId.of("Asia/Shanghai")
private val SELECTION_HM_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm")
private val SELECTION_MDHM_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("MM-dd HH:mm")
private val SEMESTER_PREFIX_RE = Regex("^\\d{4}-\\d{4}-\\d+\\s*")
private val GENERIC_LESSON_NAMES = setOf("全校", "仙林", "福建路", "桥头")
private val WEEKDAY_RE = Regex("(?:星期|周)([一二三四五六日天])")
private val ONLINE_TEACHER_KEYWORDS = listOf("网络", "网课", "慕课", "mooc", "超星", "智慧树", "尔雅", "线上", "在线")
private val ONLINE_TIME_KEYWORDS = listOf("线上", "网络课", "网络授课", "网课", "慕课", "mooc", "超星", "智慧树", "尔雅")
private val ONLINE_TITLE_KEYWORDS = listOf("网课", "慕课", "mooc", "尔雅", "智慧树", "超星")

internal data class SelectionQuickFilter(val key: String, val label: String)

internal fun weekdayLabel(day: Int): String = when (day) {
    1 -> "星期一"
    2 -> "星期二"
    3 -> "星期三"
    4 -> "星期四"
    5 -> "星期五"
    6 -> "星期六"
    7 -> "星期日"
    else -> "其他"
}

internal fun extractSelectionFilters(lessons: List<SelectionLesson>): List<SelectionQuickFilter> {
    if (lessons.isEmpty()) return emptyList()
    val dayFilters = lessons
        .flatMap { it.weekdays }
        .distinct()
        .sorted()
        .map { SelectionQuickFilter("day:$it", weekdayLabel(it)) }
    val hasOnline = lessons.any { it.isOnlineCourse }
    val hasOffline = lessons.any { !it.isOnlineCourse }
    val showOnlineFilter = hasOnline && (hasOffline || dayFilters.isNotEmpty())
    if (dayFilters.isEmpty() && !showOnlineFilter) return emptyList()
    return buildList {
        add(SelectionQuickFilter("all", "全部"))
        addAll(dayFilters)
        if (showOnlineFilter) add(SelectionQuickFilter("online", "网课"))
    }
}

internal fun SelectionLesson.matchesQuickFilter(filterKey: String): Boolean = when {
    filterKey == "all" || filterKey.isBlank() -> true
    filterKey == "online" -> isOnlineCourse
    filterKey.startsWith("day:") -> filterKey.removePrefix("day:").toIntOrNull()?.let { it in weekdays } ?: true
    else -> true
}

internal fun cleanTurnTitle(raw: String): String =
    raw.replace(SEMESTER_PREFIX_RE, "").trim().ifBlank { raw.trim() }

internal fun formatCompactTurnTime(
    startAt: Double,
    endAt: Double,
    startText: String,
    nowSec: Double = System.currentTimeMillis() / 1000.0,
): String {
    fun shortDate(ts: Double): String {
        val target = Instant.ofEpochMilli((ts * 1000.0).toLong()).atZone(SELECTION_ZONE)
        val today = Instant.ofEpochMilli((nowSec * 1000.0).toLong()).atZone(SELECTION_ZONE).toLocalDate()
        return when (target.toLocalDate()) {
            today -> "今天 ${target.format(SELECTION_HM_FMT)}"
            today.plusDays(1) -> "明日 ${target.format(SELECTION_HM_FMT)}"
            else -> target.format(SELECTION_MDHM_FMT)
        }
    }
    return when {
        endAt > 0.0 && nowSec > endAt -> "已结束"
        startAt > 0.0 && nowSec >= startAt -> if (endAt > 0.0) "${shortDate(endAt)} 截止" else "进行中"
        startAt > 0.0 -> "${shortDate(startAt)} 开抢"
        else -> startText.ifBlank { "时间待定" }
    }
}

private fun JSONObject.optText(key: String): String = if (isNull(key)) "" else optString(key)

internal fun selectionMode(value: String): String = when (value) {
    "multiple", "race" -> value
    else -> "single"
}

internal fun validSelectionChoices(mode: String, ids: List<Int>): Boolean {
    val minSize = if (mode == "race") 2 else 1
    return ids.size in minSize..10 && ids.distinct().size == ids.size
}

data class SelectionTurn(
    val id: Int,
    val studentId: Int,
    val name: String,
    val startAt: Double,
    val endAt: Double,
    val startText: String,
    val rules: List<String>,
    val limitCount: Int,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionTurn(
            id = raw.getInt("id"),
            studentId = raw.getInt("student_id"),
            name = raw.optText("name"),
            startAt = raw.optDouble("start_at", 0.0),
            endAt = raw.optDouble("end_at", 0.0),
            startText = raw.optText("start_text"),
            rules = raw.optJSONArray("rules")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
            limitCount = raw.optInt("limit_count", 1).coerceAtLeast(1),
        )
    }
}

data class SelectionTab(
    val id: String,
    val label: String,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionTab(
            id = raw.optText("id"),
            label = raw.optText("label"),
        )
    }
}

data class SelectionLesson(
    val id: Int,
    val code: String,
    val name: String,
    val courseName: String,
    val teachers: List<String>,
    val time: String,
    val campus: String,
    val limitCount: Int?,
    val selectedCount: Int? = null,
    val selected: Boolean,
) {
    val displayTitle: String
        get() = if (
            courseName.isNotBlank() && (
                name.isBlank() ||
                    name == courseName ||
                    name in GENERIC_LESSON_NAMES ||
                    name.startsWith("全校") ||
                    name.endsWith("班")
                )
        ) {
            courseName
        } else {
            name.ifBlank { courseName }
        }

    val displaySubtitle: String
        get() = when {
            displayTitle != courseName && courseName.isNotBlank() -> courseName
            displayTitle != name && name.isNotBlank() -> name
            else -> ""
        }

    val isOnlineCourse: Boolean
        get() {
            val teacherText = teachers.joinToString(" ")
            if (ONLINE_TEACHER_KEYWORDS.any { teacherText.contains(it, ignoreCase = true) }) return true
            if (ONLINE_TIME_KEYWORDS.any { time.contains(it, ignoreCase = true) }) return true
            val titleText = "$name $courseName"
            return ONLINE_TITLE_KEYWORDS.any { titleText.contains(it, ignoreCase = true) }
        }

    val weekdays: List<Int>
        get() = WEEKDAY_RE.findAll(time)
            .mapNotNull { match ->
                when (match.groupValues[1]) {
                    "一" -> 1
                    "二" -> 2
                    "三" -> 3
                    "四" -> 4
                    "五" -> 5
                    "六" -> 6
                    "日", "天" -> 7
                    else -> null
                }
            }
            .distinct()
            .sorted()
            .toList()

    companion object {
        fun parse(raw: JSONObject) = SelectionLesson(
            id = raw.getInt("id"),
            code = raw.optText("code"),
            name = raw.optText("name"),
            courseName = raw.optText("course_name"),
            teachers = raw.optJSONArray("teachers")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
            time = raw.optText("time"),
            campus = raw.optText("campus"),
            limitCount = if (raw.has("limit_count") && !raw.isNull("limit_count")) raw.optInt("limit_count") else null,
            selectedCount = if (raw.has("selected_count") && !raw.isNull("selected_count")) raw.optInt("selected_count") else null,
            selected = raw.optBoolean("selected"),
        )
    }
}

data class SelectionPlan(
    val id: Int,
    val turnId: Int,
    val turnName: String,
    val startAt: Double,
    val endAt: Double,
    val status: String,
    val attempts: Int,
    val selectedLessonId: Int?,
    val selectedLessonIds: List<Int>,
    val mode: String,
    val limitCount: Int?,
    val targetCount: Int,
    val resultText: String,
    val lastError: String,
    val nextAttemptAt: Double?,
    val lessons: List<SelectionLesson>,
    val studentId: Int? = null,
    val monitorFirst: Boolean = false,
    val autoDrop: Boolean = false,
    val pendingLessonIds: List<Int> = emptyList(),
) {
    internal fun shouldPoll(nowSec: Double): Boolean = when (status) {
        "running", "monitoring" -> true
        "scheduled" -> (endAt <= 0 || nowSec <= endAt) && (nextAttemptAt != null || startAt > 0 && nowSec >= startAt)
        else -> false
    }

    internal fun editBlockReason(turn: SelectionTurn): String? = when {
        status == "cancelled" -> null
        studentId != null && studentId != turn.studentId -> "同批次已有其他学籍的计划"
        status in setOf("running", "monitoring") -> "执行中"
        status == "success" -> "选课成功"
        pendingLessonIds.isNotEmpty() -> "等待学校确认"
        monitorFirst || autoDrop -> "请在网页端修改监控计划"
        else -> null
    }

    companion object {
        fun parse(raw: JSONObject): SelectionPlan {
            val lessons = raw.optJSONArray("lessons")?.let { array ->
                List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
            }.orEmpty()
            val selectedLessonId = if (raw.isNull("selected_lesson_id")) null else raw.optInt("selected_lesson_id")
            val selectedLessonIds = raw.optJSONArray("selected_lesson_ids")?.let { array ->
                List(array.length()) { array.getInt(it) }
            } ?: listOfNotNull(selectedLessonId)
            return SelectionPlan(
                id = raw.getInt("id"),
                turnId = raw.getInt("turn_id"),
                turnName = raw.optText("turn_name"),
                startAt = raw.optDouble("start_at", 0.0),
                endAt = raw.optDouble("end_at", 0.0),
                status = raw.optText("status"),
                attempts = raw.optInt("attempts"),
                selectedLessonId = selectedLessonId,
                selectedLessonIds = selectedLessonIds,
                mode = selectionMode(raw.optString("mode")),
                limitCount = if (raw.has("limit_count") && !raw.isNull("limit_count")) raw.optInt("limit_count") else null,
                targetCount = raw.optInt("target_count", 1).coerceAtLeast(1),
                resultText = raw.optText("result_text"),
                lastError = raw.optText("last_error"),
                nextAttemptAt = if (raw.isNull("next_attempt_at")) null else raw.optDouble("next_attempt_at"),
                lessons = lessons,
                studentId = raw.optInt("student_id").takeIf { it > 0 },
                monitorFirst = raw.optBoolean("monitor_first"),
                autoDrop = raw.optBoolean("auto_drop"),
                pendingLessonIds = raw.optJSONArray("pending_lesson_ids")?.let { array ->
                    List(array.length()) { array.getInt(it) }
                } ?: listOfNotNull(raw.optInt("pending_lesson_id").takeIf { it > 0 }),
            )
        }
    }
}

data class SelectionCatalog(
    val turn: SelectionTurn,
    val lessons: List<SelectionLesson>,
    val total: Int,
    val truncated: Boolean,
    val tabs: List<SelectionTab> = emptyList(),
    val activeScope: String = "",
)
