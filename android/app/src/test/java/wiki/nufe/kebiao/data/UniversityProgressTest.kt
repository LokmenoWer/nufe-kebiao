package wiki.nufe.kebiao.data

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UniversityProgressTest {
    @Test
    fun infersEnrollYearFromStudentCodeFormatsAndFallbacks() {
        val today = LocalDate.of(2026, 12, 15)
        assertEquals(2024, inferEnrollYear("2120240123", "2026-2027-1", today))
        assertEquals(2023, inferEnrollYear("2023000456", "2026-2027-1", today))
        assertEquals(2025, inferEnrollYear("25010203", "2026-2027-1", today))
        assertEquals(2026, inferEnrollYear("", "2026-2027-1", today))
        assertEquals(2026, inferEnrollYear(null, null, today))
        assertEquals(2025, inferEnrollYear(null, null, LocalDate.of(2026, 4, 10)))
    }

    @Test
    fun computesMidJourneyProgressAccurately() {
        val progress = computeUniversityProgress(
            enrollYear = 2024,
            durationYears = 4,
            semester = "2026-2027-1",
            today = LocalDate.of(2026, 12, 15),
        )
        assertEquals(LocalDate.of(2024, 9, 1), progress.startDate)
        assertEquals(LocalDate.of(2028, 6, 30), progress.endDate)
        assertEquals(2028, progress.graduationYear)
        assertEquals("大三", progress.gradeLabel)
        assertEquals("旅途中", progress.statusLabel)
        assertEquals(5, progress.currentSemesterIndex)
        assertEquals(8, progress.totalSemesters)
        assertEquals(progress.totalDays, progress.passedDays + progress.remainingDays)
        assertTrue(progress.percent in 55f..65f)
        assertFalse(progress.isGraduated)
        assertFalse(progress.isBeforeStart)
    }

    @Test
    fun handlesBeforeStartAndGraduatedBoundaries() {
        val before = computeUniversityProgress(
            enrollYear = 2027,
            durationYears = 4,
            today = LocalDate.of(2026, 12, 15),
        )
        assertTrue(before.isBeforeStart)
        assertEquals(0, before.passedDays)
        assertEquals(0f, before.fraction)
        assertEquals("待入学", before.gradeLabel)

        val graduated = computeUniversityProgress(
            enrollYear = 2022,
            durationYears = 4,
            today = LocalDate.of(2026, 12, 15),
        )
        assertTrue(graduated.isGraduated)
        assertEquals(0, graduated.remainingDays)
        assertEquals(1f, graduated.fraction)
        assertEquals("已毕业", graduated.gradeLabel)
    }
}
