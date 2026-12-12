package wiki.nufe.kebiao.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.data.TimetableChange

class ChangeAlertTest {
    private fun change(
        detail: String = "原 A101 → B202",
        date: String = "2026-12-14",
        name: String = "测试课程",
    ) = TimetableChange(week = 15, date = date, name = name, detail = detail, kind = "moved")

    @Test
    fun emptyDetailsAndAlreadySentTimestampDoNotNotify() {
        val changes = listOf(change())
        assertFalse(ChangeAlert.shouldNotify(100, emptyList(), 0, null))
        assertFalse(ChangeAlert.shouldNotify(null, changes, 0, null))
        assertFalse(ChangeAlert.shouldNotify(100, changes, 100, null))
        assertFalse(ChangeAlert.shouldNotify(99, changes, 100, null))
        assertTrue(ChangeAlert.shouldNotify(101, changes, 100, null))
    }

    @Test
    fun sameVisibleDetailsDoNotNotifyAgainWhenTimestampAdvances() {
        val first = listOf(change(), change(detail = "周二 12/15 新增", date = "2026-12-15", name = "另一课程"))
        val reordered = first.reversed()
        assertEquals(ChangeAlert.signature(first), ChangeAlert.signature(reordered))
        val signature = ChangeAlert.signature(first)
        assertFalse(ChangeAlert.shouldNotify(101, reordered, 100, signature))
        assertTrue(ChangeAlert.shouldNotify(102, first + change(detail = "周三 12/16 停课"), 100, signature))
        assertTrue(ChangeAlert.shouldNotify(102, listOf(change(detail = "原 B202 → C303")), 100, signature))
    }
}
