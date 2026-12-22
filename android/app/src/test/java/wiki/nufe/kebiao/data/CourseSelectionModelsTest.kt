package wiki.nufe.kebiao.data

import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.assertThrows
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

    @Test fun racePreservesRankAndTracksEachPendingRequest() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 2)
        val plan = SelectionPlan.parse(JSONObject("""
            {"id":12,"turn_id":7,"student_id":41,"status":"scheduled","start_at":100,"end_at":300,
             "mode":"race","limit_count":2,"target_count":1,"pending_lesson_id":31,
             "pending_lesson_ids":[31,12],"selected_lesson_ids":[22],
             "lessons":[{"id":31},{"id":22},{"id":12}]}
        """))
        assertEquals("race", plan.mode)
        assertEquals(2, plan.limitCount)
        assertEquals(1, plan.targetCount)
        assertEquals(listOf(31, 12), plan.pendingLessonIds)
        assertEquals(listOf(22), plan.selectedLessonIds)
        assertTrue(plan.shouldPoll(110.0))
        assertTrue(plan.editBlockReason(turn) != null)
        assertNull(plan.copy(pendingLessonIds = emptyList()).editBlockReason(turn))

        val body = CourseSelectionClient.buildSaveBody(turn, plan.lessons.map { it.id }, plan.mode)
        assertEquals("race", body.getString("mode"))
        assertEquals("[31,22,12]", body.getJSONArray("lesson_ids").toString())
        assertFalse(body.getBoolean("monitor_first"))
        assertFalse(body.getBoolean("auto_drop"))
    }

    @Test fun raceRequiresTwoToTenDistinctChoicesAndKeepsLegacyDefaults() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 1)
        for (ids in listOf(listOf(9), listOf(9, 9), (1..11).toList())) {
            assertThrows(IllegalArgumentException::class.java) {
                CourseSelectionClient.buildSaveBody(turn, ids, "race")
            }
        }
        assertTrue(validSelectionChoices("race", listOf(9, 1)))
        assertTrue(validSelectionChoices("race", (1..10).toList()))
        assertEquals("single", CourseSelectionClient.buildSaveBody(turn, listOf(9)).getString("mode"))
        val legacy = SelectionPlan.parse(JSONObject("""
            {"id":12,"turn_id":7,"status":"scheduled","pending_lesson_id":9}
        """))
        assertEquals("single", legacy.mode)
        assertEquals(listOf(9), legacy.pendingLessonIds)
        assertTrue(legacy.editBlockReason(turn) != null)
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

    @Test fun schoolResponsesBoundKnownAndStreamingBodies() {
        assertEquals("选课", LocalCourseSelectionClient.readSchoolBody("选课".toResponseBody()))
        val tooLarge = ByteArray(8 * 1024 * 1024 + 1)
        for (length in listOf(-1L, tooLarge.size.toLong())) {
            Buffer().write(tooLarge).asResponseBody(contentLength = length).use { body ->
                assertThrows(java.io.IOException::class.java) { LocalCourseSelectionClient.readSchoolBody(body) }
            }
        }
    }

    @Test fun serverOverviewRoundTripsPlansForHostedAndOmitsForLocal() {
        val overview = CourseSelectionClient.parseOverview(JSONObject("""
            {"turns":[{"id":7,"student_id":41,"name":"选课","start_at":null,"end_at":null}],
             "plans":[{"id":12,"turn_id":7,"status":"scheduled","mode":"race",
                       "pending_lesson_ids":[33],"lessons":[{"id":33,"course_name":"逻辑学导论"}]}]}
        """))
        val ts = 10_000_000L
        val payload = CourseSelectionClient.diskPayload(overview, ts)
        assertTrue(overview.hosted)
        assertTrue(payload.has("plans"))
        val restored = CourseSelectionClient.parseOverview(payload)
        assertTrue(restored.hosted)
        assertEquals(overview.turns, restored.turns)
        assertEquals(1, restored.plans.size)
        assertEquals("race", restored.plans.single().mode)
        assertEquals(listOf(33), restored.plans.single().pendingLessonIds)
        assertEquals("逻辑学导论", restored.plans.single().lessons.single().courseName)

        val localOverview = overview.copy(hosted = false, plans = emptyList())
        val localPayload = CourseSelectionClient.diskPayload(localOverview, ts)
        assertFalse(localPayload.has("plans"))
        assertFalse(CourseSelectionClient.parseOverview(localPayload).hosted)

        assertEquals(0.0, overview.turns.single().startAt, 0.0)
        assertTrue(CourseSelectionClient.isFresh(ts, ts + 179_999))
        assertFalse(CourseSelectionClient.isFresh(ts, ts + 180_000))
        assertFalse(CourseSelectionClient.isFresh(ts, ts - 1))
        assertFalse(CourseSelectionClient.isFresh(0, 1))
    }

    @Test fun unknownTurnLimitDoesNotPromiseASingleSeat() {
        val raw = JSONObject("""{"id":7,"student_id":41,"limit_count":1,"limit_count_known":false}""")
        assertEquals("限选门数未知", SelectionTurn.parse(raw).limitLabel)
        raw.remove("limit_count_known")
        assertEquals("限选 1 门", SelectionTurn.parse(raw).limitLabel)
        assertEquals("限选门数未知", LocalCourseSelectionClient.parseLocalTurn(raw, 41)!!.limitLabel)
    }

    @Test fun catalogToJsonRoundTripsLessonsTabsAndMeta() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 1)
        val original = SelectionCatalog(
            turn = turn,
            lessons = listOf(
                SelectionLesson(
                    id = 55, code = "C55", name = "全校", courseName = "逻辑学导论",
                    teachers = listOf("通识网络课11"), time = "1~11周 星期三 11~13节",
                    campus = "仙林校区", limitCount = 62, selectedCount = 12, selected = true,
                ),
            ),
            total = 1,
            truncated = true,
            tabs = listOf(SelectionTab("public", "公选")),
            activeScope = "public",
        )
        val json = CourseSelectionClient.catalogToJson(original, 10_000_000L)
        val restored = CourseSelectionClient.parseCatalog(turn, json)
        assertEquals(original.activeScope, restored.activeScope)
        assertEquals(original.total, restored.total)
        assertEquals(original.truncated, restored.truncated)
        assertEquals(original.tabs, restored.tabs)
        assertEquals(original.lessons, restored.lessons)
    }

    @Test fun savedPlansPollAtOpeningAndProtectExistingMonitorOrOtherStudent() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 1)
        val plan = SelectionPlan.parse(JSONObject("""
            {"id":12,"turn_id":7,"student_id":41,"start_at":100,"end_at":300,
             "status":"scheduled","next_attempt_at":null,"monitor_first":true,"auto_drop":true}
        """))
        assertFalse(plan.shouldPoll(99.0))
        assertTrue(plan.shouldPoll(100.0))
        assertFalse(plan.shouldPoll(301.0))
        assertTrue(plan.copy(status = "running").shouldPoll(301.0))
        assertFalse(plan.copy(status = "success").shouldPoll(150.0))
        assertTrue(plan.editBlockReason(turn) != null)
        val simple = plan.copy(monitorFirst = false, autoDrop = false)
        assertNull(simple.editBlockReason(turn))
        assertTrue(simple.editBlockReason(turn.copy(studentId = 42)) != null)
        assertNull(plan.copy(status = "cancelled").editBlockReason(turn))
    }

    @Test fun localDefaultMergesPersonalTabsUsingLessonIdsAndDeduplicates() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 1)
        val options = JSONObject("""
            {"semester":{"id":99},"turn":{"turnTab":{"showPlanTab":true,"showPublicCourseTab":true,
            "showRetakeTab":true,"showAcrossMajorTab":true,"showAllCourseTab":true}},"substituteCourseRetake":true}
        """)
        val queries = mutableListOf<JSONObject>()
        var indexRequests = 0
        fun catalog(scope: String?) = LocalCourseSelectionClient.queryCatalog(turn, options, setOf(21), scope) { path, body ->
            when (path) {
                "/major-plan/7/41" -> JSONObject("""
                    {"programId":10,"courseModules":[{"children":[{"planCourses":[{"id":"2"}]}]}]}
                """)
                "/repaired-courses/7/41" -> JSONArray("""
                    [{"id":3,"substituteCourseProfileVms":[{"substituteCourse":{"id":4}}]}]
                """)
                "/simplest-lessons/7" -> {
                    indexRequests++
                    JSONArray("""
                        [{"id":21,"courseId":2},{"id":31,"courseId":3},{"id":41,"courseId":4},{"id":51,"courseId":5}]
                    """)
                }
                "/query-lesson/41/7" -> {
                    val query = requireNotNull(body)
                    queries.add(query)
                    val ids = query.optJSONArray("ids") ?: JSONArray("[21,51]")
                    JSONObject().put("lessons", JSONArray(List(ids.length()) { JSONObject().put("id", ids.getInt(it)) }))
                }
                else -> error("Unexpected request: $path")
            }
        }
        val merged = catalog(null)
        assertEquals(listOf("plan", "public", "retake", "cross", "all"), merged.tabs.map { it.id })
        assertEquals("default", merged.activeScope)
        assertEquals(1, indexRequests)
        assertEquals("[21]", queries[0].getJSONArray("ids").toString())
        assertEquals("PUBLIC", queries[1].getString("flag"))
        assertEquals("[31,41]", queries[2].getJSONArray("ids").toString())
        assertEquals(listOf(21, 51, 31, 41), merged.lessons.map { it.id })
        assertTrue(merged.lessons.first().selected)
        assertEquals(4, merged.total)
        assertEquals(listOf(31, 41), catalog("retake").lessons.map { it.id })
        catalog("cross")
        assertFalse(queries.last().getBoolean("inProgram"))
        assertEquals(10, queries.last().getInt("programId"))
        catalog("all")
        assertFalse(queries.last().has("inProgram"))
        assertFalse(queries.last().has("ids"))
    }

    @Test fun localRetakeWithoutLessonIndexFiltersByCourseAndHonorsSubstituteSetting() {
        val turn = SelectionTurn(7, 41, "选课", 100.0, 300.0, "", emptyList(), 1)
        val options = JSONObject("""{"semester":{"id":99},"turn":{"turnTab":{"showRetakeTab":true}}}""")
        val result = LocalCourseSelectionClient.queryCatalog(turn, options, emptySet(), "retake") { path, _ ->
            when (path) {
                "/repaired-courses/7/41" -> JSONArray("""
                    [{"id":3,"substituteCourseProfileVms":[{"substituteCourse":{"id":4}}]}]
                """)
                "/simplest-lessons/7" -> throw java.io.IOException()
                "/query-lesson/41/7" -> JSONObject("""
                    {"lessons":[{"id":31,"course":{"id":3}},{"id":41,"course":{"id":4}},{"id":51,"course":{"id":5}}]}
                """)
                else -> error("Unexpected request: $path")
            }
        }
        assertEquals(listOf(31), result.lessons.map { it.id })
        assertEquals(1, result.total)
    }

    @Test fun extractsDynamicWeekdayAndOnlineFilters() {
        val mon = SelectionLesson(
            id = 1, code = "A1", name = "篮球", courseName = "体育",
            teachers = listOf("王老师"), time = "星期一 3~4节", campus = "仙林校区", limitCount = 40, selected = false,
        )
        val wed = SelectionLesson(
            id = 2, code = "A2", name = "瑜伽", courseName = "体育",
            teachers = listOf("李老师"), time = "星期三 5~6节; 星期一 1~2节", campus = "仙林校区", limitCount = 40, selected = false,
        )
        val online = SelectionLesson(
            id = 3, code = "A3", name = "党史", courseName = "党史",
            teachers = listOf("网络通识课1"), time = "", campus = "仙林校区", limitCount = 500, selected = false,
        )

        assertTrue(online.isOnlineCourse)
        assertFalse(mon.isOnlineCourse)
        assertEquals(listOf(1, 3), wed.weekdays)
        assertTrue(online.weekdays.isEmpty())
        val weekend = mon.copy(time = "1~11周 星期天 3~4节; 周六 5~6节; 星期六 7~8节")
        assertEquals(listOf(6, 7), weekend.weekdays)
        assertTrue(mon.copy(time = "周日 7~8节").matchesQuickFilter("day:7"))

        val filters = extractSelectionFilters(listOf(mon, wed, online))
        assertEquals(listOf("all", "day:1", "day:3", "online"), filters.map { it.key })
        assertEquals(listOf("全部", "星期一", "星期三", "网课"), filters.map { it.label })

        assertTrue(wed.matchesQuickFilter("day:3"))
        assertFalse(mon.matchesQuickFilter("day:3"))
        assertTrue(online.matchesQuickFilter("online"))
        assertTrue(mon.matchesQuickFilter("all"))

        assertTrue(extractSelectionFilters(listOf(online)).isEmpty())
    }

    @Test fun onlineFilterUsesOnlyTeacherMarkers() {
        val lesson = SelectionLesson.parse(JSONObject("""
            {"id":5,"name":"计算机网络","course_name":"计算机网络","teachers":["张老师"],"time":"星期二 3~4节"}
        """))
        assertFalse(lesson.isOnlineCourse)
        assertFalse(lesson.copy(name = "《尔雅》研读").isOnlineCourse)
        assertFalse(lesson.copy(courseName = "慕课设计").isOnlineCourse)
        assertFalse(lesson.copy(time = "星期二 3~4节 超星智慧教室").matchesQuickFilter("online"))
        assertTrue(lesson.copy(teachers = listOf("通识网络课11")).isOnlineCourse)
        assertTrue(lesson.copy(teachers = listOf("张老师", "MoOc平台")).matchesQuickFilter("online"))
    }
}
