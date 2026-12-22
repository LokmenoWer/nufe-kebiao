package wiki.nufe.kebiao.data

import java.time.LocalDate
import java.time.LocalTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class PlanEmptyStateTest {
    private fun nowAt(date: String, hm: String = "14:00"): Now {
        val parts = hm.split(":")
        val ms = LocalDate.parse(date)
            .atTime(LocalTime.of(parts[0].toInt(), parts[1].toInt()))
            .atZone(SHANGHAI)
            .toInstant()
            .toEpochMilli()
        return Now(ms)
    }

    private fun lesson(name: String, start: String = "08:20", end: String = "10:00") = Lesson(
        name = name, start = start, end = end, room = "德经楼204",
        units = "1–2", teachers = "王老师", color = "#4b63e0", changed = false, was = null,
    )

    private fun payload(
        today: Day?,
        tomorrow: Day? = null,
        weeks: List<WeekBlock> = emptyList(),
        term: Term? = Term("2026-09-01", "2027-01-17"),
    ) = Payload(
        now = null, semester = "2026-2027-1", semesterId = "161", updatedAt = 1_700_000_000L,
        status = "ok", today = today, tomorrow = tomorrow,
        week = weeks.firstOrNull(), nextWeek = weeks.getOrNull(1), weeks = weeks,
        changes = emptyList(), term = term, upcoming = null, changedAt = null,
        refresh = Refresh(false, false), delegate = false, pollAfterSeconds = null,
    )

    @Test
    fun classifiesAllEmptyScenariosAndScansFullWeeksForNextClass() {
        val now = nowAt("2026-12-15", "18:00")

        // 1. Finished today + tomorrow has class
        val finishedDay = Day("2026-12-15", 2, 15, listOf(lesson("高数")), emptyList())
        val tomorrowDay = Day("2026-12-16", 3, 15, listOf(lesson("线代")), emptyList())
        val finishedPlan = buildTodayPlan(payload(finishedDay, tomorrowDay), now)
        assertEquals(EmptyKind.FINISHED, finishedPlan.emptyKind)
        assertEquals("今日已下课", finishedPlan.statusSummary)
        assertEquals(1, finishedPlan.preview?.daysAway)
        assertEquals("明天 · 周三", finishedPlan.preview?.title)

        // 2. All cancelled today
        val cancelledDay = Day(
            "2026-12-15", 2, 15, emptyList(),
            listOf(Cancelled("宏观经济学", "08:20", "10:00", "德经楼101", "#495057")),
        )
        val cancelledPlan = buildTodayPlan(payload(cancelledDay, tomorrowDay), now)
        assertEquals(EmptyKind.ALL_CANCELLED, cancelledPlan.emptyKind)
        assertEquals("今日停课", cancelledPlan.statusSummary)

        // 3. Weekday rest + next class 18 days later in weeks (beyond 2-week upcoming)
        val restDay = Day("2026-12-15", 2, 15, emptyList(), emptyList())
        val farFuture = Day("2027-01-02", 6, 17, listOf(lesson("概率论")), emptyList())
        val restPlan = buildTodayPlan(
            payload(restDay, Day("2026-12-16", 3, 15, emptyList(), emptyList()), weeks = listOf(WeekBlock(17, "2026-12-28", listOf(farFuture)))),
            now,
        )
        assertEquals(EmptyKind.REST_WEEKDAY, restPlan.emptyKind)
        assertEquals("今日无课", restPlan.statusSummary)
        assertNotNull(restPlan.preview)
        assertEquals(18, restPlan.preview?.daysAway)
        assertEquals("18 天后 · 周六 1/2", restPlan.preview?.title)

        // 4. All remaining semester classes finished (weeks has no future classes)
        val donePlan = buildTodayPlan(
            payload(restDay, weeks = listOf(WeekBlock(15, "2026-12-14", listOf(restDay)))),
            now,
        )
        assertEquals(EmptyKind.AFTER_TERM, donePlan.emptyKind)
        assertEquals("本学期已结课", donePlan.statusSummary)
        assertNull(donePlan.preview)

        // 5. Before term starts
        val beforePlan = buildTodayPlan(
            payload(Day("2026-08-20", 4, null, emptyList(), emptyList())),
            nowAt("2026-08-20", "10:00"),
        )
        assertEquals(EmptyKind.BEFORE_TERM, beforePlan.emptyKind)
        assertEquals("距开学 12 天", beforePlan.statusSummary)

        // 6. Holiday
        val holidayPlan = buildTodayPlan(
            payload(Day("2026-10-03", 6, null, emptyList(), emptyList())),
            nowAt("2026-10-03", "10:00"),
        )
        assertEquals(EmptyKind.HOLIDAY, holidayPlan.emptyKind)
        assertEquals("假期中", holidayPlan.statusSummary)
    }

    @Test
    fun cancelledFirstOrLastClassTakesPriorityOverRecomputedTermDates() {
        val now = nowAt("2026-12-15", "18:00")
        val today = Day(
            now.date, 2, 15, emptyList(),
            listOf(Cancelled("高数", "08:20", "10:00", "德经楼101", "#495057")),
        )
        val weeks = listOf(WeekBlock(15, "2026-12-14", listOf(today)))
        val terms = listOf(Term("2026-12-16", "2027-01-17"), Term("2026-09-01", "2026-12-14"), null)
        for (term in terms) {
            val plan = buildTodayPlan(payload(today, weeks = weeks, term = term), now)
            assertEquals(EmptyKind.ALL_CANCELLED, plan.emptyKind)
            assertEquals("高数", plan.day?.cancelled?.single()?.name)
        }
    }

    @Test
    fun emptyTimetableWithoutTermDatesDoesNotImplyEndOfTerm() {
        val now = nowAt("2026-12-15")
        val today = Day(now.date, 2, 15, emptyList(), emptyList())
        val weeks = listOf(WeekBlock(15, "2026-12-14", listOf(today)))
        val plan = buildTodayPlan(payload(today, weeks = weeks, term = null), now)
        assertEquals(EmptyKind.REST_WEEKDAY, plan.emptyKind)
    }

    @Test
    fun nearestClassWeekPrefersNextThenFallsBackToPrevious() {
        val emptyWeek = WeekBlock(1, "2026-09-07", listOf(Day("2026-09-07", 1, 1, emptyList(), emptyList())))
        val busyWeek = WeekBlock(2, "2026-09-14", listOf(Day("2026-09-14", 1, 2, listOf(lesson("高数")), emptyList())))
        val weeks = listOf(emptyWeek, busyWeek, emptyWeek.copy(week = 3), emptyWeek.copy(week = 4))
        assertEquals(2, nearestClassWeek(weeks, 1))
        assertEquals(2, nearestClassWeek(weeks, 3))
        assertEquals(2, nearestClassWeek(weeks, 4))
        assertNull(nearestClassWeek(listOf(emptyWeek), 1))
    }
}
