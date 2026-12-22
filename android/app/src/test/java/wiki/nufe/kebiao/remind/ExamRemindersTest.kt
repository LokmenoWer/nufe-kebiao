package wiki.nufe.kebiao.remind

import java.time.OffsetDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.Exam
import wiki.nufe.kebiao.data.ExamMeta

class ExamRemindersTest {
    private fun entry(course: String, startAt: String, endAt: String, room: String, finished: Boolean = false) =
        AcademicEntry(
            title = course,
            subtitle = startAt,
            detail = "仙林校区 · 德经楼 · $room",
            finished = finished,
            exam = ExamMeta(
                time = startAt,
                campus = "仙林校区",
                building = "德经楼",
                room = room,
                type = "期末考试",
                status = if (finished) "已结束" else "正常",
                startAt = startAt,
                endAt = endAt,
            ),
        )

    @Test
    fun plansEveSummaryAndPreExamAlarmsForMultipleExamsOnSameDay() {
        val nowMs = OffsetDateTime.parse("2026-12-19T12:00:00+08:00").toInstant().toEpochMilli()
        val exams = listOf(
            entry("概率论", "2026-12-20T08:30:00+08:00", "2026-12-20T10:30:00+08:00", "204"),
            entry("宏观经济学", "2026-12-20T14:00:00+08:00", "2026-12-20T16:00:00+08:00", "101"),
            entry("已考课程", "2026-12-18T08:30:00+08:00", "2026-12-18T10:30:00+08:00", "301", finished = true),
            entry("超远考试", "2027-01-20T08:30:00+08:00", "2027-01-20T10:30:00+08:00", "102"),
        )
        val items = ExamReminders.plan(
            entries = exams,
            fallbackNextExam = null,
            nowMs = nowMs,
            leadMinutes = 60,
            includeEve = true,
        )
        // 1 combined eve summary at 12-19 20:00 + 2 pre-exam alarms (12-20 07:30, 12-20 13:00)
        assertEquals(3, items.size)
        assertEquals(ExamReminders.Kind.EVE, items[0].kind)
        assertEquals(
            OffsetDateTime.parse("2026-12-19T20:00:00+08:00").toInstant().toEpochMilli(),
            items[0].atMs,
        )
        assertEquals("明天有 2 场考试", items[0].title)
        assertTrue(items[0].text.contains("概率论") && items[0].text.contains("宏观经济学"))

        assertEquals(ExamReminders.Kind.BEFORE, items[1].kind)
        assertEquals("1 小时后考试：概率论", items[1].title)
        assertEquals(
            OffsetDateTime.parse("2026-12-20T07:30:00+08:00").toInstant().toEpochMilli(),
            items[1].atMs,
        )

        assertEquals(ExamReminders.Kind.BEFORE, items[2].kind)
        assertEquals("1 小时后考试：宏观经济学", items[2].title)
        assertEquals(
            OffsetDateTime.parse("2026-12-20T13:00:00+08:00").toInstant().toEpochMilli(),
            items[2].atMs,
        )
    }

    @Test
    fun fallsBackToLegacyNextExamOnlyBeforeAnAuthoritativeExamListIsAvailable() {
        val nowMs = OffsetDateTime.parse("2026-12-20T07:00:00+08:00").toInstant().toEpochMilli()
        val legacy = Exam(
            course = "线性代数",
            startAt = "2026-12-20T08:30:00+08:00",
            endAt = "2026-12-20T10:30:00+08:00",
            time = "2026-12-20 08:30~10:30",
            campus = "仙林校区",
            room = "德业楼 308",
            type = "期末",
        )
        val items = ExamReminders.plan(
            entries = null,
            fallbackNextExam = legacy,
            nowMs = nowMs,
            leadMinutes = 30,
            includeEve = true,
        )
        // Eve 20:00 already passed, only 08:00 pre-exam alarm remains
        assertEquals(1, items.size)
        assertEquals(ExamReminders.Kind.BEFORE, items[0].kind)
        assertEquals("30 分钟后考试：线性代数", items[0].title)
        assertTrue(ExamReminders.plan(emptyList(), legacy, nowMs, 30, true).isEmpty())

        assertEquals(
            "15分钟后开考",
            OemIslandExtras.formatCountdownStatus(isBeforeClass = true, remainMs = 15 * 60_000L, isExam = true),
        )
        assertEquals(
            "15分钟后上课",
            OemIslandExtras.formatCountdownStatus(isBeforeClass = true, remainMs = 15 * 60_000L, isExam = false),
        )
        assertEquals(
            "正在考试",
            OemIslandExtras.formatCapsuleShortText(isBeforeClass = false, remainMinutes = 10L, isExam = true),
        )
    }

    @Test
    fun dropsStalePrematureAndDisabledEveBroadcasts() {
        val minute = 60_000L
        val at = 60 * minute
        val start = at + 10 * minute
        fun shouldDeliver(now: Long, kind: ExamReminders.Kind = ExamReminders.Kind.BEFORE, eve: Boolean = false) =
            ExamReminders.shouldDeliver(kind, at, start, now, eve)
        assertTrue(shouldDeliver(at))
        assertFalse(shouldDeliver(at - 1))
        assertFalse(shouldDeliver(start))
        assertFalse(shouldDeliver(at, ExamReminders.Kind.EVE))
        assertTrue(shouldDeliver(at, ExamReminders.Kind.EVE, true))
        assertFalse(ExamReminders.shouldDeliver(ExamReminders.Kind.BEFORE, at, at + 45 * minute, at + 16 * minute, true))
    }
}
