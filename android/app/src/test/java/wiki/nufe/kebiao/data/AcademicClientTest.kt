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
    fun derivesTakingCreditsWhenSchoolSummaryIsZero() {
        val model = JSONObject("""
            {"completionSummary":{"inCredits":0,"takingCredits":0},"moduleList":[
              {"allCourseList":[
                {"code":"A","credits":3,"resultType":{"${'$'}name":"TAKING"}},
                {"code":"B","credits":0.25,"systemResultType":{"${'$'}name":"TAKING"}},
                {"code":"C","credits":10,"finalResultType":{"${'$'}name":"PASSED"}}
              ]}
            ]}
        """)
        assertEquals(3.25, AcademicClient.inProgressCredits(model), 0.0001)
    }

    @Test
    fun preservesNonzeroSchoolTakingSummary() {
        val model = JSONObject("""
            {"completionSummary":{"inCredits":0,"takingCredits":6},"moduleList":[
              {"allCourseList":[{"code":"A","credits":3,"resultType":{"${'$'}name":"TAKING"}}]}
            ]}
        """)
        assertEquals(6.0, AcademicClient.inProgressCredits(model), 0.0001)
    }

    @Test
    fun translatesProgramStatusesAndTerms() {
        assertEquals("已完成", AcademicClient.programStatusLabel("PASSED"))
        assertEquals("在修", AcademicClient.programStatusLabel("TAKING"))
        assertEquals("未通过", AcademicClient.programStatusLabel("FAILED"))
        assertEquals("未修", AcademicClient.programStatusLabel("UNREPAIRED"))
        assertEquals("状态待确认", AcademicClient.programStatusLabel("NEW_SCHOOL_STATUS"))
        assertEquals("第 5 学期", AcademicClient.programTerm("TERM_5"))
        assertEquals("第 3 学期、第 4 学期", AcademicClient.programTerm("TERM_3,TERM_4"))
        assertEquals("学期待确认", AcademicClient.programTerm("NEW_TERM"))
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
