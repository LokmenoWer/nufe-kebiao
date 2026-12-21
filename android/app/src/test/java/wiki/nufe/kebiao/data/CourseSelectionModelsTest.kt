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
             "end_at":1781100000.0,"start_text":"明天 12:30","rules":["不允许时间冲突"],"limit_count":2}
        """.trimIndent()))
        assertEquals(1321, turn.id)
        assertEquals(listOf("不允许时间冲突"), turn.rules)
        assertEquals(2, turn.limitCount)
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
             "selected_lesson_ids":[2,3],"mode":"multiple","limit_count":2,"target_count":2,
             "result_text":null,"last_error":null,"lessons":[]}
        """.trimIndent()))
        assertEquals("success", plan.status)
        assertNull(plan.selectedLessonId)
        assertEquals(listOf(2, 3), plan.selectedLessonIds)
        assertEquals("multiple", plan.mode)
        assertEquals(2, plan.limitCount)
        assertEquals(2, plan.targetCount)
        assertEquals("", plan.resultText)
        assertEquals("", plan.lastError)
        assertNull(plan.nextAttemptAt)
        assertTrue(plan.lessons.isEmpty())
    }

    @Test fun parsesMockOverviewCatalogAndSavePayloadLocally() {
        val overviewJson = JSONObject("""
            {
              "turns": [
                {
                  "id": 2001,
                  "student_id": 122385,
                  "name": "2026秋通识选修第一轮",
                  "start_at": 1781000000.0,
                  "end_at": 1781100000.0,
                  "start_text": "今天 12:30",
                  "rules": ["限选2门", "不允许时间冲突"],
                  "limit_count": 2
                }
              ],
              "plans": [
                {
                  "id": 42,
                  "turn_id": 2001,
                  "turn_name": "2026秋通识选修第一轮",
                  "start_at": 1781000000.0,
                  "end_at": 1781100000.0,
                  "status": "scheduled",
                  "attempts": 0,
                  "selected_lesson_id": null,
                  "selected_lesson_ids": [],
                  "mode": "multiple",
                  "limit_count": 2,
                  "target_count": 2,
                  "result_text": "",
                  "last_error": "",
                  "lessons": [
                    {
                      "id": 3001,
                      "code": "GE101.01",
                      "name": "人工智能导论",
                      "course_name": "人工智能导论",
                      "teachers": ["张教授", "李老师"],
                      "time": "星期二 3~4节",
                      "campus": "仙林校区",
                      "limit_count": 60,
                      "selected": false
                    }
                  ]
                }
              ]
            }
        """.trimIndent())

        val overview = CourseSelectionClient.parseOverview(overviewJson)
        assertEquals(1, overview.turns.size)
        assertEquals(1, overview.plans.size)
        val turn = overview.turns.single()
        assertEquals(2001, turn.id)
        assertEquals(2, turn.rules.size)
        assertEquals(2, turn.limitCount)
        assertEquals("scheduled", overview.plans.single().status)
        assertEquals("multiple", overview.plans.single().mode)

        val catalogJson = JSONObject("""
            {
              "lessons": [
                {
                  "id": 3001,
                  "code": "GE101.01",
                  "name": "人工智能导论",
                  "course_name": "人工智能导论",
                  "teachers": ["张教授", "李老师"],
                  "time": "星期二 3~4节",
                  "campus": "仙林校区",
                  "limit_count": 60,
                  "selected": false
                },
                {
                  "id": 3002,
                  "code": "GE102.02",
                  "name": "金融科技前沿",
                  "course_name": "金融科技前沿",
                  "teachers": ["王老师"],
                  "time": "星期四 5~6节",
                  "campus": "仙林校区",
                  "limit_count": null,
                  "selected": true
                }
              ],
              "total": 2,
              "truncated": false
            }
        """.trimIndent())

        val catalog = CourseSelectionClient.parseCatalog(turn, catalogJson)
        assertEquals(2, catalog.total)
        assertEquals(false, catalog.truncated)
        assertEquals(2, catalog.lessons.size)
        assertNull(catalog.lessons[1].limitCount)
        assertTrue(catalog.lessons[1].selected)

        val savePayload = CourseSelectionClient.buildSaveBody(turn, listOf(3001, 3002), "multiple")
        assertEquals("multiple", savePayload.getString("mode"))
        assertEquals(122385, savePayload.getInt("student_id"))
        assertEquals(2001, savePayload.getInt("turn_id"))
        assertEquals(listOf(3001, 3002), List(2) { savePayload.getJSONArray("lesson_ids").getInt(it) })
    }

    @Test fun parsesCatalogScopeTabsAndSelectedCount() {
        val turn = SelectionTurn(
            id = 2002,
            studentId = 122385,
            name = "2026秋选课",
            startAt = 1781000000.0,
            endAt = 1781100000.0,
            startText = "今天 12:30",
            rules = emptyList(),
            limitCount = 2,
        )
        val json = JSONObject("""
            {
              "active_scope": "public",
              "tabs": [
                {"id": "plan", "label": "方案内"},
                {"id": "public", "label": "公选"},
                {"id": "", "label": "忽略"}
              ],
              "lessons": [
                {
                  "id": 4001,
                  "code": "PUB.01",
                  "name": "设计思维",
                  "course_name": "设计思维",
                  "teachers": ["赵老师"],
                  "time": "星期五 3~4节",
                  "campus": "仙林校区",
                  "limit_count": 40,
                  "selected_count": 38,
                  "selected": false
                }
              ],
              "total": 1,
              "truncated": false
            }
        """.trimIndent())
        val catalog = CourseSelectionClient.parseCatalog(turn, json)
        assertEquals("public", catalog.activeScope)
        assertEquals(listOf(SelectionTab("plan", "方案内"), SelectionTab("public", "公选")), catalog.tabs)
        assertEquals(38, catalog.lessons.single().selectedCount)
    }

    @Test fun displayTitleAndCompactTurnHelpers() {
        val generic = SelectionLesson(
            id = 1, code = "C1", name = "全校", courseName = "改革开放史",
            teachers = emptyList(), time = "", campus = "仙林校区", limitCount = 100, selected = false,
        )
        assertEquals("改革开放史", generic.displayTitle)
        assertEquals("全校", generic.displaySubtitle)

        val sport = SelectionLesson(
            id = 2, code = "S1", name = "瑜伽2", courseName = "体育2",
            teachers = emptyList(), time = "", campus = "仙林校区", limitCount = 34, selected = false,
        )
        assertEquals("瑜伽2", sport.displayTitle)
        assertEquals("体育2", sport.displaySubtitle)

        assertEquals("四史课选课", cleanTurnTitle("2026-2027-2 四史课选课"))

        val now = 1797834000.0
        assertEquals("已结束", formatCompactTurnTime(now - 7200, now - 3600, "old", now))
        assertTrue(formatCompactTurnTime(now - 3600, now + 86400, "running", now).endsWith("截止"))
        assertTrue(formatCompactTurnTime(now + 3600, now + 86400, "upcoming", now).endsWith("开抢"))
    }

    @Test fun localClientParsesTurnAndPrefersCourseName() {
        val rawTurn = JSONObject("""
            {
              "id": 3001,
              "name": "2026-2027-2 四史课选课",
              "selectDateTimeRange": {
                "startDateTime": "2026-12-21 12:30:00",
                "endDateTime": "2026-12-22 12:30:00"
              },
              "selectDateTimeText": "2026-12-21 12:30~2026-12-22 12:30",
              "limitCount": 1,
              "addRulesText": ["不允许时间冲突"]
            }
        """.trimIndent())
        val turn = LocalCourseSelectionClient.parseLocalTurn(rawTurn, 122385)!!
        assertEquals(3001, turn.id)
        assertEquals(122385, turn.studentId)
        assertTrue(turn.startAt > 0.0)
        assertEquals(listOf("不允许时间冲突"), turn.rules)

        val rawLesson = JSONObject("""
            {
              "id": 9001,
              "code": "SS01.01",
              "nameZh": "全校",
              "course": {"nameZh": "改革开放史"},
              "campus": {"nameZh": "仙林校区"},
              "teachers": [{"nameZh": "张老师"}],
              "dateTimePlace": {"textZh": "线上"},
              "limitCount": 1125,
              "selectedCount": 1007
            }
        """.trimIndent())
        val lesson = LocalCourseSelectionClient.parseLocalLesson(rawLesson, setOf(9001))!!
        assertEquals("改革开放史", lesson.name)
        assertEquals("改革开放史", lesson.displayTitle)
        assertTrue(lesson.selected)
        assertEquals(1007, lesson.selectedCount)

        val nullTimeRaw = JSONObject("""
            {
              "id": 9002,
              "code": "SS01.02",
              "nameZh": null,
              "course": {"nameZh": "党史"},
              "campus": {"nameZh": "仙林校区"},
              "teachers": [],
              "dateTimePlace": {"textZh": null},
              "limitCount": 1125
            }
        """.trimIndent())
        val nullTimeLesson = LocalCourseSelectionClient.parseLocalLesson(nullTimeRaw, emptySet())!!
        assertEquals("党史", nullTimeLesson.displayTitle)
        assertEquals("", nullTimeLesson.time)

        assertEquals(1007, LocalCourseSelectionClient.parseTakenCount(1007))
        assertEquals(1007, LocalCourseSelectionClient.parseTakenCount("1007-1125"))
        assertNull(LocalCourseSelectionClient.parseTakenCount(null))
        assertNull(LocalCourseSelectionClient.parseTakenCount(JSONObject.NULL))
    }
}
