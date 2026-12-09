package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CourseSelectionModelsTest {
    @Test fun parsesTurnAndLessonFromServerShape() {
        val turn = SelectionTurn.parse(JSONObject("""
            {"id":1321,"student_id":122385,"name":"体育2选课","start_at":1781000000.0,
             "end_at":1781100000.0,"start_text":"明天 12:30","rules":["不允许时间冲突"]}
        """.trimIndent()))
        assertEquals(1321, turn.id)
        assertEquals(listOf("不允许时间冲突"), turn.rules)
        val lesson = SelectionLesson.parse(JSONObject("""
            {"id":118785,"code":"62A1640.014","name":"瑜伽2","course_name":"体育2",
             "teachers":["马老师"],"time":"星期三 3~4节","campus":"仙林校区","limit_count":34,"selected":false}
        """.trimIndent()))
        assertEquals("瑜伽2", lesson.name)
        assertEquals(34, lesson.limitCount)
        assertEquals("马老师", lesson.teachers.single())
    }

    @Test fun parsesPlanAndNullableSuccess() {
        val plan = SelectionPlan.parse(JSONObject("""
            {"id":9,"turn_id":1321,"turn_name":"体育2选课","start_at":1781000000.0,
             "end_at":1781100000.0,"status":"success","attempts":1,"selected_lesson_id":null,
             "result_text":null,"last_error":null,"lessons":[]}
        """.trimIndent()))
        assertEquals("success", plan.status)
        assertNull(plan.selectedLessonId)
        assertEquals("", plan.resultText)
        assertEquals("", plan.lastError)
        assertNull(plan.nextAttemptAt)
        assertTrue(plan.lessons.isEmpty())
    }
}
