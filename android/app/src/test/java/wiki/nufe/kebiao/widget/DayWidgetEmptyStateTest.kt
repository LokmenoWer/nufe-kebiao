package wiki.nufe.kebiao.widget

import org.junit.Assert.assertEquals
import org.junit.Test

class DayWidgetEmptyStateTest {
    @Test
    fun compactCardsDoNotForceACourseRowBelowTheBanner() {
        assertEquals(0, emptyPreviewRows(140f, hasCancellation = false, hasExam = false))
        assertEquals(0, emptyPreviewRows(180f, hasCancellation = true, hasExam = false))
        assertEquals(0, emptyPreviewRows(180f, hasCancellation = false, hasExam = true))
    }

    @Test
    fun tallerCardsReserveSpaceForNoticesAndRespectGlanceLimit() {
        assertEquals(2, emptyPreviewRows(250f, hasCancellation = false, hasExam = false))
        assertEquals(1, emptyPreviewRows(250f, hasCancellation = true, hasExam = false))
        assertEquals(1, emptyPreviewRows(250f, hasCancellation = false, hasExam = true))
        assertEquals(1, emptyPreviewRows(280f, hasCancellation = true, hasExam = true))
        assertEquals(10, emptyPreviewRows(1000f, hasCancellation = false, hasExam = false))
    }
}
