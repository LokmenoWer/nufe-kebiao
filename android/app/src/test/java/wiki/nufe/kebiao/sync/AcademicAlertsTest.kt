package wiki.nufe.kebiao.sync

import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.ExamMeta
import wiki.nufe.kebiao.data.GradeMeta

class AcademicAlertsTest {
    private fun gradeEntry(name: String, code: String, score: String, published: Boolean = true) = AcademicEntry(
        title = name,
        badge = if (published) score else "未发布",
        grade = GradeMeta(
            courseCode = code, lessonCode = "01", credits = 3.0,
            grade = if (published) score else "", gradePoint = if (published) 4.0 else null,
            passed = published, published = published,
        ),
    )

    private fun examEntry(course: String, startAt: String, room: String, finished: Boolean = false) = AcademicEntry(
        title = course,
        subtitle = startAt,
        detail = "仙林校区 · 德经楼 · $room",
        finished = finished,
        exam = ExamMeta(
            time = startAt, campus = "仙林校区", building = "德经楼", room = room,
            type = "期末考试", status = if (finished) "已结束" else "正常",
            startAt = startAt, endAt = startAt,
        ),
    )

    @Test
    fun suppressesFirstRunBaselineAndDetectsNewPublishedGradesWithPrivacy() {
        val g1 = gradeEntry("高等数学", "MA101", "95", published = true)
        val g2Unpub = gradeEntry("线性代数", "MA102", "", published = false)
        val g2Pub = gradeEntry("线性代数", "MA102", "88", published = true)
        val current = AcademicResult(listOf(g1, g2Pub), selectedSemesterId = 161, currentSemesterId = 161)

        // First run baseline (previous == null) emits nothing
        assertTrue(AcademicAlerts.diffNewGrades(null, current).isEmpty())

        // Previous semester fallback emits nothing
        val fallbackPrev = AcademicResult(listOf(g1, g2Pub), selectedSemesterId = 141, currentSemesterId = 161)
        assertTrue(AcademicAlerts.diffNewGrades(AcademicResult(emptyList(), selectedSemesterId = 141, currentSemesterId = 161), fallbackPrev).isEmpty())
        assertEquals(current.items, AcademicAlerts.diffNewGrades(fallbackPrev, current))

        // Newly published course detected
        val prev = AcademicResult(listOf(g1, g2Unpub), selectedSemesterId = 161, currentSemesterId = 161)
        val added = AcademicAlerts.diffNewGrades(prev, current)
        assertEquals(listOf("线性代数"), added.map { it.title })

        // Already notified key is deduplicated
        val key = AcademicAlerts.gradeKey(161, g2Pub)
        assertTrue(AcademicAlerts.diffNewGrades(prev, current, alreadyNotified = setOf(key)).isEmpty())

        // Privacy formatting hides score by default
        val (tHide, msgHide) = AcademicAlerts.formatGradeNotification(added, hideScore = true)
        assertEquals("新成绩已发布", tHide)
        assertFalse(msgHide.contains("88"))
        val (_, msgShow) = AcademicAlerts.formatGradeNotification(added, hideScore = false)
        assertTrue(msgShow.contains("88"))
    }

    @Test
    fun examPollingServesUpdatesAndRemindersIndependently() {
        assertFalse(AcademicAlerts.shouldPollExams(false, false, cacheFresh = false))
        assertTrue(AcademicAlerts.shouldPollExams(true, false, cacheFresh = false))
        assertTrue(AcademicAlerts.shouldPollExams(false, true, cacheFresh = false))
        assertFalse(AcademicAlerts.shouldPollExams(true, true, cacheFresh = true))
    }

    @Test
    fun detectsAddedAndUpdatedUpcomingExamsWhileIgnoringFinished() {
        val e1 = examEntry("概率论", "2026-12-20T08:30:00+08:00", "204", finished = false)
        val e1Moved = examEntry("概率论", "2026-12-20T08:30:00+08:00", "308", finished = false)
        val e2 = examEntry("宏观经济学", "2026-12-24T14:00:00+08:00", "101", finished = false)
        val eDone = examEntry("数据库", "2026-12-01T08:30:00+08:00", "212", finished = true)

        assertTrue(AcademicAlerts.diffExamChanges(null, AcademicResult(listOf(e1))).isEmpty)

        val diff = AcademicAlerts.diffExamChanges(
            previous = AcademicResult(listOf(e1)),
            current = AcademicResult(listOf(e1Moved, e2, eDone)),
        )
        assertEquals(listOf("宏观经济学"), diff.added.map { it.title })
        assertEquals(listOf("概率论"), diff.updated.map { it.title })

        val (title, text) = AcademicAlerts.formatExamNotification(diff)
        assertTrue(title.contains("新增 1 场") && title.contains("变动 1 场"))
        val restored = AcademicAlerts.diffExamChanges(AcademicResult(listOf(e1Moved)), AcademicResult(listOf(e1)))
        assertEquals(listOf(e1), restored.updated)
        val later = examEntry("概率论", "2026-12-21T08:30:00+08:00", "308")
        val twoSessions = AcademicResult(listOf(e1, later))
        assertTrue(AcademicAlerts.diffExamChanges(twoSessions, twoSessions).isEmpty)
        assertTrue(text.contains("宏观经济学") && text.contains("概率论"))
    }

    @Test
    fun detectsNewNoticesAndRespectsQuietHours() {
        val n1 = AcademicEntry("选课通知", "2026-12-10")
        val n2 = AcademicEntry("期末考试须知", "2026-12-15")
        assertTrue(AcademicAlerts.diffNewNotices(null, AcademicResult(listOf(n1))).isEmpty())
        val added = AcademicAlerts.diffNewNotices(AcademicResult(listOf(n1)), AcademicResult(listOf(n1, n2)))
        assertEquals(listOf("期末考试须知"), added.map { it.title })

        assertTrue(AcademicAlerts.isQuietHours(ZonedDateTime.parse("2026-12-15T23:15:00+08:00")))
        assertTrue(AcademicAlerts.isQuietHours(ZonedDateTime.parse("2026-12-15T06:30:00+08:00")))
        assertFalse(AcademicAlerts.isQuietHours(ZonedDateTime.parse("2026-12-15T07:00:00+08:00")))
        assertFalse(AcademicAlerts.isQuietHours(ZonedDateTime.parse("2026-12-15T15:00:00+08:00")))
    }
}
