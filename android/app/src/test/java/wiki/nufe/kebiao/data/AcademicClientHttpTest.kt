package wiki.nufe.kebiao.data

import java.util.concurrent.TimeUnit
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test

class AcademicClientHttpTest {
    @Test
    fun gradesAndLessonsUseSchoolAjaxHeadersAndExpectedParameters() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""
                <script>var personId = 123456;
                var currentSemester = {'calendarAssoc': {'id': 1}, 'id': 901};</script>
                <select id="allSemesters"><option selected value="901">2026-2027-1</option></select>
            """.trimIndent()))
            server.enqueue(MockResponse().setBody("""{"semesterId2studentGrades":{}}"""))
            server.enqueue(MockResponse().setBody("""{"data":[]}"""))
            val client = AcademicClient(SchoolCookieJar(), "emulator-test", server.url("/"), allowed = { true })

            assertEquals(0, client.grades().items.size)
            server.takeRequest(5, TimeUnit.SECONDS).let { request ->
                assertEquals("/student/for-std/course-table", checkNotNull(request).path)
            }
            server.takeRequest(5, TimeUnit.SECONDS).let { request ->
                checkNotNull(request)
                assertEquals("/student/for-std/grade/sheet/info/123456?semester=901", request.path)
                assertEquals("XMLHttpRequest", request.getHeader("X-Requested-With"))
                assertEquals("application/json, text/plain, */*", request.getHeader("Accept"))
            }

            assertEquals(0, client.lessons().items.size)
            server.takeRequest(5, TimeUnit.SECONDS).let { request ->
                checkNotNull(request)
                assertEquals("/student/for-std/lesson-search/semester/901/search/123456", request.requestUrl?.encodedPath)
                assertEquals("1,100", request.requestUrl?.queryParameter("queryPage__"))
                assertEquals("XMLHttpRequest", request.getHeader("X-Requested-With"))
                assertEquals("application/json, text/plain, */*", request.getHeader("Accept"))
            }
        } finally {
            server.shutdown()
        }
    }
}
