package wiki.nufe.kebiao.ui

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import wiki.nufe.kebiao.data.SelectionPlan

class HubSelectionStatusTest {
    private val plan = SelectionPlan.parse(JSONObject("""
        {"id":12,"turn_id":7,"status":"scheduled","mode":"race","start_at":100,"end_at":300}
    """))

    @Test fun pendingRequestsTakePrecedenceOverRetryAndRunning() {
        val pending = plan.copy(pendingLessonIds = listOf(1), nextAttemptAt = 180.0)
        assertEquals("等待学校确认", pending.hubStatus(150.0).badge)
        assertEquals("等待学校确认", pending.copy(status = "running").hubStatus(150.0).label)
        assertEquals("核对中", pending.copy(selectedLessonId = 2).hubStatus(150.0).badge)
        assertEquals("等待自动重试", plan.copy(nextAttemptAt = 180.0).hubStatus(150.0).label)
    }

    @Test fun raceWithSeveralWinsRequiresReviewEvenAfterSuccess() {
        val success = plan.copy(status = "success", selectedLessonId = 1, selectedLessonIds = listOf(1))
        val extraWin = success.copy(selectedLessonIds = listOf(1, 2))
        assertEquals("✓ 已选上", success.hubStatus(150.0).badge)
        assertEquals("多门需核对", extraWin.hubStatus(150.0).label)
        assertEquals("需核对", listOf(success, extraWin).minOf { it.hubStatus(150.0) }.badge)
        assertEquals("✓ 已选上", extraWin.copy(mode = "multiple").hubStatus(150.0).badge)
    }

    @Test fun onlyOpenTurnsOfferSubmissionOrRetry() {
        val failed = plan.copy(status = "failed")
        assertEquals("已预约", plan.hubStatus(99.0).badge)
        assertEquals("待提交", plan.hubStatus(100.0).badge)
        assertEquals("待重试", failed.hubStatus(300.0).badge)
        assertEquals("已结束", failed.hubStatus(301.0).badge)
        assertEquals("已结束", plan.hubStatus(301.0).label)
        assertEquals("已结束", plan.copy(nextAttemptAt = 240.0).hubStatus(301.0).label)
    }
}
