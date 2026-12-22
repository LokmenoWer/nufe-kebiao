package wiki.nufe.kebiao.data

import java.util.concurrent.TimeUnit
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
            assertEquals(23.0, program("failedCredits", 3).requiredCredits, 0.001)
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
            assertEquals(7.0, res.programSummary!!.requiredCredits, 0.001)
            assertTrue(res.groups[0].subtitle.contains("已修 4/4 学分"))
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
