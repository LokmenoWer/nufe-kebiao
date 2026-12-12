package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.remind.Reminders
import java.time.OffsetDateTime

class AcademicClientTest {
    @Test
    fun extractsNestedSingleQuotedJsModel() {
        val html = """<script>var model = {'name':'a}b','ok':true,'empty':null,
            'nested':[{'value':'null','enabled':false}]};</script>"""
        val model = JSONObject(AcademicClient.jsObject(html, "model")!!)
        assertEquals("a}b", model.getString("name"))
        assertTrue(model.getBoolean("ok"))
        assertTrue(model.isNull("empty"))
        assertEquals("null", model.getJSONArray("nested").getJSONObject(0).getString("value"))
    }

    @Test
    fun payloadRetainsNextExam() {
        val exam = JSONObject().put("course", "期末课程").put("start_at", "2099-01-10T08:40:00+08:00")
            .put("end_at", "2099-01-10T10:40:00+08:00").put("time", "2099-01-10 08:40~10:40")
            .put("campus", "仙林校区").put("room", "A101").put("type", "期末")
        val payload = Payload.fromJson(JSONObject().put("next_exam", exam))
        assertEquals("期末课程", payload.nextExam?.course)
        assertEquals("A101", payload.nextExam?.room)
    }

    @Test
    fun examUsesExistingLocalAlarmPlan() {
        val start = "2099-01-10T08:40:00+08:00"
        val payload = Payload.parse("{}").copy(nextExam = Exam("期末课程", start,
            "2099-01-10T10:40:00+08:00", "2099-01-10 08:40~10:40", "仙林校区", "A101", "期末"))
        val now = OffsetDateTime.parse("2099-01-10T08:00:00+08:00").toInstant().toEpochMilli()
        val items = Reminders.plan(payload, Now(now), 30)
        assertEquals(1, items.size)
        assertTrue(items[0].title.contains("期末课程"))
        assertEquals(OffsetDateTime.parse("2099-01-10T08:10:00+08:00").toInstant().toEpochMilli(), items[0].atMs)
    }
}
