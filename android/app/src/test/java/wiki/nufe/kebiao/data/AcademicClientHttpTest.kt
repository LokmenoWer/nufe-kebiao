package wiki.nufe.kebiao.data

import java.util.concurrent.TimeUnit
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.OkHttpClient
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class AcademicClientHttpTest {
    private fun take(server: MockWebServer): RecordedRequest =
        checkNotNull(server.takeRequest(5, TimeUnit.SECONDS))

    private fun assertAjax(request: RecordedRequest) {
        assertEquals("XMLHttpRequest", request.getHeader("X-Requested-With"))
        assertEquals("application/json, text/plain, */*", request.getHeader("Accept"))
    }

    @Test
    fun mobileClassmatesUseOnlyTheLessonTokenAndKeepSchoolOrder() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"data":[{"id":101,"course":{"nameZh":"示例课程"}}]}"""))
            server.enqueue(MockResponse().setBody("""
                {"data":[
                    {"nameZh":"测试甲","code":"00123","adminclass":"金融2401","phone":"private"},
                    {"id":2345},
                    {"nameZh":"测试乙","id":3456,"code":null},
                    {"nameZh":"测试甲","code":"  "},
                    {"nameZh":456,"code":"invalid"},
                    {"nameZh":"测试丁","code":900002}
                ]}
            """.trimIndent()))
            val session = MobileAcademicSession { 0L }.apply { set("test-account", "test-token") }
            val client = MobileAcademicClient(OkHttpClient(), "emulator-test", server.url("/"), session = session)
            assertEquals(listOf(
                Classmate("测试甲", "00123", 1, "金融2401"),
                Classmate("测试乙", null, 3),
                Classmate("测试甲", null, 4),
                Classmate("测试丁", "900002", 6),
            ), client.classmates("test-account", 901, 101))
            val courses = take(server)
            assertEquals("/eams-micro-server/api/v1/lesson/student/course-table/901", courses.path)
            assertEquals("test-token", courses.getHeader("Authorization"))
            val request = take(server)
            assertEquals("GET", request.method)
            assertEquals("/eams-micro-server/api/v1/lesson/student/class-mates/101", request.path)
            assertEquals("application/json;charset=UTF-8", request.getHeader("Content-Type"))
            assertEquals("test-token", request.getHeader("Authorization"))
            assertEquals("test-token", request.getHeader("userToken"))
            assertEquals("test-token", request.getHeader("X-Id-Token"))
            assertEquals(null, request.getHeader("Cookie"))
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun mobileClassmatesNeverFollowRedirectsOrReuseTokens() {
        MockWebServer().use { server ->
            fun lesson(id: Int) = MockResponse().setBody("""{"data":[{"id":$id,"course":{"nameZh":"实践"}}]}""")
            server.enqueue(lesson(101))
            server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "/redirected"))
            server.enqueue(lesson(102))
            server.enqueue(MockResponse().setBody("""{"data":[]}"""))
            val session = MobileAcademicSession { 0L }.apply { set("one", "first-token") }
            val client = MobileAcademicClient(OkHttpClient(), "emulator-test", server.url("/"), session = session)
            assertThrows(SchoolSessionExpired::class.java) { client.classmates("one", 901, 101) }
            assertEquals(2, server.requestCount)
            assertEquals(null, session.expiresAt.value)
            repeat(2) { assertEquals("first-token", take(server).getHeader("Authorization")) }
            session.set("two", "second-token")
            assertThrows(SchoolSessionExpired::class.java) { client.classmates("one", 901, 101) }
            assertEquals(emptyList<Classmate>(), client.classmates("two", 901, 102))
            repeat(2) { assertEquals("second-token", take(server).getHeader("Authorization")) }
            assertThrows(java.io.IOException::class.java) { MobileAcademicClient.parseClassmates(JSONObject()) }
        }
    }

    @Test
    fun classmatesRenewsAnExpiredSchoolSessionThenChecksTheSameSemesterAndAccount() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("<html>login</html>"))
            server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "/student/landing"))
            server.enqueue(MockResponse().setBody("<html>OK</html>"))
            // 续期后学校返回了另一个账号。即使它确实选了这门课，也不能获取它的名单。
            server.enqueue(MockResponse().setBody(
                """{"studentTableVms":[{"code":"OTHER","activities":[{"lessonId":101}]}]}""",
            ))
            val jar = SchoolCookieJar().apply { capture(SchoolUrls.AUTH, "CASTGC=synthetic") }
            val client = AcademicClient(jar, "emulator-test", server.url("/"), allowed = { true })
            assertThrows(SchoolPageException::class.java) { client.classmates("SYNTHETIC-001", 901, 101) }
            assertEquals(4, server.requestCount)
            val first = take(server)
            assertAjax(first)
            assertEquals("/student/for-std/course-table/semester/901/print-data?semesterId=901&hasExperiment=true", first.path)
            val sso = take(server)
            assertEquals("/student/sso/login", sso.path)
            assertEquals(null, sso.getHeader("Cookie"))
            assertEquals(null, sso.getHeader("Authorization"))
            assertEquals("/student/landing", take(server).path)
            val second = take(server)
            assertAjax(second)
            assertEquals(first.path, second.path)
        }
    }

    @Test
    fun classmatesDoesNotLoopOrTrySsoWithoutAnAuthSession() {
        for (canRenew in listOf(false, true)) {
            MockWebServer().use { server ->
                server.enqueue(MockResponse().setResponseCode(401))
                server.enqueue(MockResponse().setBody("<html>OK</html>"))
                server.enqueue(MockResponse().setResponseCode(401))
                val jar = SchoolCookieJar()
                if (canRenew) jar.capture(SchoolUrls.AUTH, "CASTGC=synthetic")
                val client = AcademicClient(jar, "emulator-test", server.url("/"), allowed = { true })
                assertThrows(SchoolSessionExpired::class.java) { client.classmates("SYNTHETIC-001", 901, 101) }
                assertEquals(if (canRenew) 3 else 1, server.requestCount)
            }
        }
    }

    @Test
    fun missingOrDroppedLessonDoesNotRequestClassmates() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"studentTableVms":[{"code":"SYNTHETIC-001","activities":[]}]}"""))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })
            assertThrows(SchoolPageException::class.java) { client.classmates("SYNTHETIC-001", 901, 101) }
            assertEquals(1, server.requestCount)
            val check = take(server)
            assertAjax(check)
            assertEquals("/student/for-std/course-table/semester/901/print-data?semesterId=901&hasExperiment=true", check.path)
        }
    }

    @Test
    fun roomTimetableFiltersByRoomIdAndKeepsOnlyTheRequestedSemestersSchedule() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""
                {"data":{"data":[{"id":"31","nameZh":"Z4-101","seatsForLesson":78,
                    "building":{"campus":{"nameZh":"仙林校区"},"nameZh":"德业楼"}},
                    {"id":32.1,"nameZh":"无效教室"}],"total":31}}
            """.trimIndent()))
            server.enqueue(MockResponse().setBody("""
                {"data":[
                    {"course":{"nameZh":"数学"},"teacherAssignmentList":["甲老师"],"schedules":[
                        {"room":{"id":31},"weekIndex":2,"weekday":3,"startTime":820,"endTime":"10:00","teacherName":"甲老师"},
                        {"room":{"id":31},"weekIndex":2,"weekday":2,"startUnit":3,"endUnit":4,"teacherName":"乙老师"},
                        {"room":{"id":31},"weekIndex":19,"weekday":5,"startTime":"18:30","endTime":2050},
                        {"room":{"id":31},"weekIndex":19,"weekday":6,"startTime":"20:10","endTime":"20:50"},
                        {"room":{"id":31},"weekIndex":19,"weekday":7,"startTime":2010,"endTime":2105},
                        {"room":{"id":32,"nameZh":"Z4-101"},"weekIndex":2,"weekday":4,"startUnit":5,"endUnit":6},
                        {"room":{"id":31.1},"weekIndex":2,"weekday":4,"startUnit":5,"endUnit":6},
                        {"weekIndex":2,"weekday":1,"startUnit":5,"endUnit":6}
                    ]},
                    {"nameZh":"英语","scheduleText":{"dateTimePlaceText":{"textZh":
                        "1~4(单)周 星期一 5~6节 仙林校区 Z4-101;2~4(双)周 星期五 5~6节 仙林校区 Z4-102"}}},
                    {"nameZh":"其他教室","schedules":[{"room":{"id":12},"weekIndex":1,"weekday":3,"startUnit":3,"endUnit":4}],
                        "scheduleText":{"dateTimePlaceText":{"textZh":"1~4周 星期三 3~4节 仙林校区 Z4-101"}}}
                ]}
            """.trimIndent()))
            val client = MobileAcademicClient(OkHttpClient(), "emulator-test", server.url("/"))
            val page = client.searchRooms(901, "  Z4-101 ", 1, "test-token")
            assertEquals(true, page.hasMore)
            val room = page.rooms.single()
            assertEquals(Classroom(31, "Z4-101", "仙林校区 · 德业楼 · 78 座"), room)
            val search = take(server).requestUrl!!
            assertEquals("/eams-micro-server/api/v1/lesson/room/searchRooms", search.encodedPath)
            assertEquals("901", search.queryParameter("semesterAssoc"))
            assertEquals("Z4-101", search.queryParameter("name"))
            assertEquals("1,30", search.queryParameter("queryPage__"))
            val rows = client.roomLessons(901, room, "test-token")
            assertEquals(listOf(
                ClassroomLesson("数学", "乙老师", 2, 2, 3, 4),
                ClassroomLesson("数学", "甲老师", 3, 2, 1, 2),
                ClassroomLesson("数学", "", 5, 19, 11, 13),
                ClassroomLesson("数学", "", 6, 19, 13, 13),
            ), rows)
            val schedule = take(server).requestUrl!!
            assertEquals("/eams-micro-server/api/v1/lesson/room/getLessons", schedule.encodedPath)
            assertEquals("901", schedule.queryParameter("semesterAssoc"))
            assertEquals("31", schedule.queryParameter("roomAssoc"))
        }
    }

    @Test
    fun featureLandingPagesResolveTheAuthorizedStudentAssociation() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456;
                var currentSemester = {'calendarAssoc': {'id': 1}, 'id': 901};</script>
                <select id="allSemesters"><option selected value="901">2026-2027-1</option></select>
            """.trimIndent()))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/grade/sheet/info/654321"))
            server.enqueue(MockResponse().setBody("<html>grades</html>"))
            server.enqueue(MockResponse().setBody("""{"semesterId2studentGrades":{}}"""))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/lesson-search/search-index/654321"))
            server.enqueue(MockResponse().setBody("<html>lessons</html>"))
            server.enqueue(MockResponse().setBody("""{"data":[]}"""))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            assertEquals(0, client.grades().items.size)
            assertEquals("/student/for-std/course-table", take(server).path)
            assertEquals("/student/for-std/grade/sheet", take(server).path)
            assertEquals("/student/for-std/grade/sheet/info/654321", take(server).path)
            take(server).let { request ->
                assertEquals("/student/for-std/grade/sheet/info/654321?semester=901", request.path)
                assertAjax(request)
            }

            assertEquals(0, client.lessons().items.size)
            assertEquals("/student/for-std/lesson-search", take(server).path)
            assertEquals("/student/for-std/lesson-search/search-index/654321", take(server).path)
            take(server).let { request ->
                assertEquals("/student/for-std/lesson-search/semester/901/search/654321", request.requestUrl?.encodedPath)
                assertEquals("1,100", request.requestUrl?.queryParameter("queryPage__"))
                assertAjax(request)
            }
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun otherExamsReadTableCellsInsteadOfRowAttributes() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <table><tr><th>证书编号</th><th>考试名称</th></tr>
                <tr><td>TEST-001</td><td>全国大学英语四级</td></tr></table>
            """.trimIndent()))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            val result = client.otherExams()
            assertEquals(1, result.items.size)
            assertEquals("全国大学英语四级", result.items[0].title)
            assertEquals("TEST-001", result.items[0].subtitle)
            assertEquals("1 条等级考试记录", result.summary)
            assertEquals("/student/for-std/other-exam-signup", take(server).path)
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun adminclassReadsLessonsWhenClassMetadataIsNull() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456; var currentSemester = {'id': 901};</script>
                <select id="allSemesters"><option selected value="901">2026-2027-1</option></select>
            """.trimIndent()))
            server.enqueue(MockResponse().setBody("""
                {"adminclass":null,"currentWeek":15,"lessons":[{
                  "id":7,"code":"A.01","course":{"nameZh":"课程A"},"stdCount":42,"limitCount":50
                }]}
            """.trimIndent()))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            val result = client.adminclass(3422, "经济2401")
            assertEquals("经济2401 · 第 15 周 · 1 门", result.summary)
            assertEquals("课程A", result.items[0].title)
            assertEquals("/student/for-std/course-table", take(server).path)
            take(server).let { request ->
                assertEquals("2", request.requestUrl?.queryParameter("bizTypeId"))
                assertEquals("901", request.requestUrl?.queryParameter("semesterId"))
                assertEquals("3422", request.requestUrl?.queryParameter("adminclassId"))
                assertAjax(request)
            }
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun textbooksUseTheCurrentStudentInfoAssociation() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456; var currentSemester = {'id': 901};</script>
                <select id="allSemesters"><option selected value="901">2026-2027-1</option></select>
            """.trimIndent()))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/student-info/info/654321"))
            server.enqueue(MockResponse().setBody("<html>student</html>"))
            server.enqueue(MockResponse().setBody("""{"data":[]}"""))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            assertEquals(0, client.textbooks().items.size)
            assertEquals("/student/for-std/course-table", take(server).path)
            assertEquals("/student/for-std/student-info", take(server).path)
            assertEquals("/student/for-std/student-info/info/654321", take(server).path)
            take(server).let { request ->
                assertEquals("901", request.requestUrl?.queryParameter("semesterAssoc"))
                assertEquals("654321", request.requestUrl?.queryParameter("studentId"))
                assertEquals("/student/for-std/my-textbook/search", request.requestUrl?.encodedPath)
                assertAjax(request)
            }
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun gradesSupportsExplicitSemesterAndPopulatesGradeMeta() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456; var currentSemester = {'id': 901};</script>
                <select id="allSemesters">
                  <option value="900">2025-2026-2</option>
                  <option selected value="901">2026-2027-1</option>
                  <option value="902">2026-2027-2</option>
                </select>
            """.trimIndent()))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/grade/sheet/info/654321"))
            server.enqueue(MockResponse().setBody("<html>grades</html>"))
            server.enqueue(MockResponse().setBody("""
                {"semesterId2studentGrades":{"900":[{
                  "courseName":"线性代数","courseCode":"MA106","lessonCode":"01",
                  "credits":3.0,"gaGrade":"90","gp":4.0,"passed":true,"published":true,
                  "courseType":"学科基础课","courseProperty":"考试","compulsory":true,
                  "semesterName":"2025-2026-2"
                }],"901":[{"courseName":"下一学期的课","credits":4,"gp":2,"published":true}]}}
            """.trimIndent()))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            val result = client.grades(semesterId = 900)
            assertEquals(listOf("2026-2027-1", "2025-2026-2"), result.semesters.map { it.name })
            assertEquals(4.0, result.weightedGpa ?: 0.0, 0.001)
            assertEquals(900, result.selectedSemesterId)
            assertEquals(901, result.currentSemesterId)
            assertEquals(1, result.items.size)
            assertEquals("90", result.items[0].grade?.grade)
            assertEquals(4.0, result.items[0].grade?.gradePoint)
            assertEquals("学科基础课", result.items[0].grade?.courseType)
            assertEquals("2025-2026-2", result.items[0].grade?.semester)

            assertEquals("/student/for-std/course-table", take(server).path)
            assertEquals("/student/for-std/grade/sheet", take(server).path)
            assertEquals("/student/for-std/grade/sheet/info/654321", take(server).path)
            assertEquals("/student/for-std/grade/sheet/info/654321?semester=900", take(server).path)
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun graduationProgressUsesOnlyAnExplicitCreditRequirement() {
        MockWebServer().use { server ->
            server.start()
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })
            fun program(key: String, value: Int): ProgramSummary {
                server.enqueue(MockResponse().setBody("""
                    <script>var model = {"completionSummary":{"passedCredits":20,"inCredits":4,"$key":$value}};</script>
                """.trimIndent()))
                return requireNotNull(client.program().programSummary)
            }
            assertEquals(0.0, program("failedCredits", 3).requiredCredits, 0.001)
            assertEquals(0.0, program("failedCredits", 0).creditTarget, 0.001)
            assertEquals(160.0, program("requiredCredits", 160).requiredCredits, 0.001)
        }
    }

    @Test
    fun programGroupsByModuleAndStripsJsonNulls() {
        MockWebServer().use { server ->
            server.start()
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })
            server.enqueue(MockResponse().setBody("""
                <script>var model = {
                  "completionSummary": {"passedCredits": 4, "inCredits": 2, "failedCredits": 3},
                  "incompletePreviewModule": {
                    "nameZh": "root",
                    "failedCredits": 3,
                    "childrenModuleList": [
                      {"nameZh": "专业基础课", "failedCredits": 3}
                    ]
                  },
                  "moduleList": [
                    {
                      "nameZh": "公共基础课",
                      "allCourseList": [
                        {"nameZh": "高等数学", "code": "MA101", "credits": 4.0, "gradeStr": "92", "termsContent": "TERM_1", "finalResultType": {"${'$'}name": "PASSED"}},
                        {"nameZh": "大学英语", "code": "null", "credits": 2.0, "gradeStr": null, "termsContent": null, "finalResultType": {"${'$'}name": "TAKING"}}
                      ]
                    },
                    {
                      "nameZh": "专业基础课",
                      "allCourseList": [
                        {"nameZh": "数据结构", "code": "CS201", "credits": 3.0, "gradeStr": "null", "termsContent": "TERM_3", "finalResultType": {"${'$'}name": "UNREPAIRED"}}
                      ]
                    }
                  ]
                };</script>
            """.trimIndent()))
            val res = client.program()
            assertEquals(listOf("公共基础课", "专业基础课"), res.groups.map { it.title })
            assertEquals(2, res.groups[0].items.size)
            assertTrue(res.groups[0].isCurrent)
            assertTrue(res.groups[0].items[0].finished)
            assertFalse(res.groups[0].items[1].finished)
            assertFalse(res.groups[0].items[1].subtitle.contains("null"))
            assertFalse(res.groups[0].items[1].detail.contains("null"))
            assertTrue(res.groups[0].items[1].detail.contains("成绩：未出成绩"))
            assertFalse(res.groups[1].items[0].detail.contains("null"))
            val summary = requireNotNull(res.programSummary)
            assertEquals(0.0, summary.requiredCredits, 0.001)
            assertTrue(summary.estimated)
            assertEquals(7.0, summary.creditTarget, 0.001)
            assertTrue(res.groups[0].subtitle.contains("已修 4 学分"))
            assertTrue(res.groups[1].subtitle.contains("估算"))
            assertTrue(res.groups[1].subtitle.contains("已修 0/3 学分"))
        }
    }

    @Test
    fun programRecursivelyParsesSubModulesAndRetainsCreditOnlyModules() {
        MockWebServer().use { server ->
            server.start()
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })
            server.enqueue(MockResponse().setBody("""
                <script>var model = {
                  "completionSummary": {"passedCredits": 8, "inCredits": 0, "failedCredits": 10},
                  "moduleList": [
                    {
                      "nameZh": "通识教育选修课",
                      "requireCredits": 12,
                      "passedCredits": 8,
                      "failedCredits": 4,
                      "allCourseList": [],
                      "childrenModuleList": [
                        {
                          "nameZh": "文明对话与国际视野",
                          "allCourseList": [
                            {"id": 101, "nameZh": "世界文明史", "code": "GE101", "credits": 2.0, "gradeStr": "88", "finalResultType": {"${'$'}name": "PASSED"}}
                          ]
                        },
                        {
                          "nameZh": "人工智能与科技文明",
                          "allCourseList": [
                            {"id": 102, "nameZh": "人工智能导论", "code": "GE102", "credits": 2.0, "gradeStr": "92", "finalResultType": {"${'$'}name": "PASSED"}}
                          ]
                        }
                      ]
                    },
                    {
                      "nameZh": "第二课堂活动",
                      "requireCredits": 6,
                      "passedCredits": 0,
                      "failedCredits": 6,
                      "allCourseList": []
                    }
                  ]
                };</script>
            """.trimIndent()))
            val res = client.program()
            assertEquals(listOf("通识教育选修课", "第二课堂活动"), res.groups.map { it.title })
            assertTrue(res.groups[0].subtitle.contains("已修 8/12 学分"))
            assertEquals(2, res.groups[0].items.size)
            assertEquals("通识教育选修课 · 文明对话与国际视野 · GE101", res.groups[0].items[0].subtitle)
            assertEquals("通识教育选修课 · 人工智能与科技文明 · GE102", res.groups[0].items[1].subtitle)
            assertTrue(res.groups[1].subtitle.contains("已修 0/6 学分"))
            assertTrue(res.groups[1].items.isEmpty())
        }
    }

    @Test
    fun programDetectsSubModulesDuckTypedAndEmptyAllCourseListFallback() {
        MockWebServer().use { server ->
            server.start()
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })
            server.enqueue(MockResponse().setBody("""
                <script>var model = {
                  "completionSummary": {"passedCredits": 2, "failedCredits": 10},
                  "moduleList": [
                    {
                      "nameZh": "通识教育选修课",
                      "requireCredits": 12,
                      "passedCredits": 2,
                      "failedCredits": 10,
                      "customSubTree": [
                        {
                          "nameZh": "文明对话与国际视野",
                          "allCourseList": [],
                          "courseList": [
                            {"id": 201, "nameZh": "从财政看世界", "code": "GE201", "credits": 2.0, "finalResultType": {"${'$'}name": "UNREPAIRED"}}
                          ]
                        }
                      ]
                    }
                  ]
                };</script>
            """.trimIndent()))
            val res = client.program()
            assertEquals(1, res.groups.size)
            assertEquals(1, res.groups[0].items.size)
            assertEquals("通识教育选修课 · 文明对话与国际视野 · GE201", res.groups[0].items[0].subtitle)
        }
    }

    @Test
    fun latestGradesFallsBackToMostRecentSemesterWithPublishedGrades() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456; var currentSemester = {'id': 901};</script>
                <select id="allSemesters">
                  <option value="900">2025-2026-2</option>
                  <option selected value="901">2026-2027-1</option>
                </select>
            """.trimIndent()))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/grade/sheet/info/654321"))
            server.enqueue(MockResponse().setBody("<html>grades</html>"))
            server.enqueue(MockResponse().setBody("""{"semesterId2studentGrades":{}}"""))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "/student/for-std/grade/sheet/info/654321"))
            server.enqueue(MockResponse().setBody("<html>grades</html>"))
            server.enqueue(MockResponse().setBody("""
                {"semesterId2studentGrades":{"900":[{
                  "courseName":"高等数学","courseCode":"MA101","lessonCode":"01",
                  "credits":4.0,"gaGrade":"92","gp":4.2,"passed":true,"published":true,
                  "semesterName":"2025-2026-2"
                }]}}
            """.trimIndent()))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            val result = client.latestGrades()
            assertEquals(900, result.selectedSemesterId)
            assertEquals(901, result.currentSemesterId)
            assertEquals(1, result.items.size)
            assertEquals(4.2, result.weightedGpa ?: 0.0, 0.001)
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun freeRoomsOmitsJsonNullFieldsInsteadOfRenderingNullLiterals() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                {"roomList":[
                  {"nameZh":"德经楼204","floor":2,"seatsForLesson":120,"remark":null,
                   "building":{"nameZh":"德经楼","campus":{"nameZh":"仙林校区"}}},
                  {"nameZh":"德业楼101","floor":null,"seatsForLesson":0,"remark":"null",
                   "building":{"nameZh":"德业楼","campus":null}}
                ]}
            """.trimIndent()))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            val result = client.freeRooms("2026-12-15", listOf(5, 6), 2)
            assertEquals(2, result.items.size)
            assertEquals("仙林校区 · 德经楼 · 2 层", result.items[0].subtitle)
            assertEquals("", result.items[0].detail)
            assertEquals("120 座", result.items[0].badge)

            assertEquals("德业楼", result.items[1].subtitle)
            assertEquals("", result.items[1].detail)
            assertEquals("", result.items[1].badge)
        } finally {
            server.shutdown()
        }
    }
}
