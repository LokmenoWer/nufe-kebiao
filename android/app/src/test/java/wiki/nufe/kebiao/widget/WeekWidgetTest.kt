package wiki.nufe.kebiao.widget

import org.junit.Assert.assertEquals
import org.junit.Test
import wiki.nufe.kebiao.data.Day
import wiki.nufe.kebiao.data.Lesson
import wiki.nufe.kebiao.data.Now
import wiki.nufe.kebiao.data.WeekBlock
import wiki.nufe.kebiao.data.lessonMs
import wiki.nufe.kebiao.data.weekColumns

class WeekWidgetTest {
    @Test
    fun singleColumnDoesNotHideOtherLessonsWhenTodayIsEmpty() {
        val now = Now(lessonMs("2026-12-15", "12:00"))
        val lesson = Lesson("高数", "08:20", "10:00", "101", "1–2", "王老师", "#4b63e0", false, null)
        val week = WeekBlock(15, "2026-12-14", listOf(
            Day("2026-12-14", 1, 15, listOf(lesson), emptyList()),
            Day("2026-12-15", 2, 15, emptyList(), emptyList()),
            Day("2026-12-16", 3, 15, listOf(lesson), emptyList()),
        ))
        val columns = weekColumns(week, now)
        assertEquals("2026-12-16", visibleColumns(columns, 1, now.date).single().day.date)
        assertEquals("2026-12-14", visibleColumns(columns.take(2), 1, now.date).single().day.date)
        assertEquals(now.date, visibleColumns(columns, 2, now.date).first().day.date)
    }
}
