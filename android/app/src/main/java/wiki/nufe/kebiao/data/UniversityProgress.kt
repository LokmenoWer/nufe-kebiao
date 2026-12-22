package wiki.nufe.kebiao.data

import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/** 课表页「大学进度」票券计算结果。 */
data class UniversityProgress(
    val enrollYear: Int,
    val durationYears: Int,
    val startDate: LocalDate,
    val endDate: LocalDate,
    val totalDays: Int,
    val passedDays: Int,
    val remainingDays: Int,
    val fraction: Float,
    val currentSemesterIndex: Int,
    val totalSemesters: Int,
    val gradeLabel: String,
    val statusLabel: String,
    val isGraduated: Boolean,
    val isBeforeStart: Boolean,
) {
    val graduationYear: Int get() = enrollYear + durationYears
    val percent: Float get() = fraction * 100f
}

private val SHANGHAI_ZONE: ZoneId = ZoneId.of("Asia/Shanghai")
private val FOUR_DIGIT_YEAR = Regex("(20(?:1[89]|2\\d|3[0-5]))")
private val SEMESTER_PATTERN = Regex("(20\\d{2})\\s*[-–]\\s*(20\\d{2})\\s*[-–]\\s*([12])")

/**
 * 从本机缓存学号、当前学期或当前日期自动推断入学年份：
 * 1. 优先从学号中提取 4 位年份（如南财学号 `212024xxxx` / `2024xxxx`）；
 * 2. 若无 4 位年份，尝试匹配 8 位以上学号前 2 位年份（如 `24xxxxxx` -> `2024`）；
 * 3. 回退到当前学期起始年或当前自然学年。
 */
internal fun inferEnrollYear(
    studentCode: String?,
    semester: String?,
    today: LocalDate = LocalDate.now(SHANGHAI_ZONE),
): Int {
    val code = studentCode?.trim().orEmpty()
    val maxYear = today.year
    val minYear = today.year - 6

    FOUR_DIGIT_YEAR.find(code)?.groupValues?.get(1)?.toIntOrNull()?.let { year ->
        if (year in minYear..maxYear) return year
    }
    if (code.length >= 8 && code.take(2).all(Char::isDigit)) {
        val candidate = 2000 + code.take(2).toInt()
        if (candidate in minYear..maxYear) return candidate
    }
    SEMESTER_PATTERN.find(semester.orEmpty())?.groupValues?.get(1)?.toIntOrNull()?.let { semStart ->
        return semStart
    }
    return if (today.monthValue >= 9) today.year else today.year - 1
}

internal fun computeUniversityProgress(
    enrollYear: Int,
    durationYears: Int = 4,
    semester: String? = null,
    today: LocalDate = LocalDate.now(SHANGHAI_ZONE),
): UniversityProgress {
    val safeDuration = durationYears.coerceIn(2, 6)
    val startDate = LocalDate.of(enrollYear, 9, 1)
    val endDate = LocalDate.of(enrollYear + safeDuration, 6, 30)
    val totalDays = ChronoUnit.DAYS.between(startDate, endDate).toInt().coerceAtLeast(1)
    val rawPassed = ChronoUnit.DAYS.between(startDate, today).toInt()
    val passedDays = rawPassed.coerceIn(0, totalDays)
    val remainingDays = (totalDays - passedDays).coerceAtLeast(0)
    val fraction = (passedDays.toFloat() / totalDays.toFloat()).coerceIn(0f, 1f)
    val totalSemesters = safeDuration * 2
    val isBeforeStart = today.isBefore(startDate)
    val isGraduated = today.isAfter(endDate)

    val parsedSem = SEMESTER_PATTERN.find(semester.orEmpty())?.let { m ->
        val startYr = m.groupValues[1].toIntOrNull() ?: return@let null
        val term = m.groupValues[3].toIntOrNull() ?: return@let null
        (startYr - enrollYear) * 2 + term
    }
    val dateSem = run {
        val academicStartYear = if (today.monthValue >= 9) today.year else today.year - 1
        val term = if (today.monthValue in 2..8) 2 else 1
        (academicStartYear - enrollYear) * 2 + term
    }
    val currentSem = (parsedSem?.takeIf { it in 1..totalSemesters } ?: dateSem)
        .coerceIn(1, totalSemesters)

    val gradeIndex = ((currentSem - 1) / 2) + 1
    val gradeLabel = when {
        isBeforeStart -> "待入学"
        isGraduated -> "已毕业"
        else -> when (gradeIndex) {
            1 -> "大一"
            2 -> "大二"
            3 -> "大三"
            4 -> "大四"
            5 -> "大五"
            else -> "大六"
        }
    }
    val statusLabel = when {
        isBeforeStart -> "启程前"
        isGraduated -> "已抵达"
        else -> "旅途中"
    }

    return UniversityProgress(
        enrollYear = enrollYear,
        durationYears = safeDuration,
        startDate = startDate,
        endDate = endDate,
        totalDays = totalDays,
        passedDays = passedDays,
        remainingDays = remainingDays,
        fraction = fraction,
        currentSemesterIndex = currentSem,
        totalSemesters = totalSemesters,
        gradeLabel = gradeLabel,
        statusLabel = statusLabel,
        isGraduated = isGraduated,
        isBeforeStart = isBeforeStart,
    )
}
