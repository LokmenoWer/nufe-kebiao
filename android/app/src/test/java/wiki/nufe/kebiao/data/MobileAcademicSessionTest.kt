package wiki.nufe.kebiao.data

import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import java.time.LocalDate

class MobileAcademicSessionTest {
    private fun client(server: MockWebServer, session: MobileAcademicSession = MobileAcademicSession { 0L }): MobileAcademicClient {
        val auth = server.url("/authserver/login")
        val cookie = Cookie.Builder().name("CASTGC").value("school-only").hostOnlyDomain(auth.host)
            .path("/authserver").build()
        val jar = object : CookieJar {
            override fun loadForRequest(url: HttpUrl) = listOf(cookie)
            override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) = error("unexpected persistent cookie")
        }
        return MobileAcademicClient(OkHttpClient.Builder().cookieJar(jar).build(), "test-client", server.url("/"), auth, session)
    }

    @Test fun schoolSessionMakesOnlyTwoFixedRequestsAndKeepsCredentialsSeparate() {
        MockWebServer().use { server ->
            val home = server.url("/uniapp/index.html")
            val login = server.url("/eams-door/jwt/cas/login")
            val service = "$login?redirect_uri=$home"
            server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "$service&ticket=example-ticket"))
            server.enqueue(MockResponse().setResponseCode(302)
                .addHeader("Location", "$home?state=null&idToken=example-token")
                .addHeader("Set-Cookie", "portal=hidden"))
            server.enqueue(MockResponse().setBody("""{"result":0,"data":[{"id":23,"course":{"nameZh":"课程"}}]}"""))
            server.enqueue(MockResponse().setBody("""{"result":0,"data":[]}"""))
            val session = MobileAcademicSession { 0L }
            val mobile = client(server, session)
            val token = mobile.authorize()
            session.set("student", token)
            assertEquals("example-token", token)
            val request = server.takeRequest()
            assertEquals("GET", request.method)
            assertEquals("/authserver/login", request.requestUrl!!.encodedPath)
            assertEquals(service, request.requestUrl!!.queryParameter("service"))
            assertEquals("CASTGC=school-only", request.getHeader("Cookie"))
            val callback = server.takeRequest()
            assertEquals(login.encodedPath, callback.requestUrl!!.encodedPath)
            assertEquals("example-ticket", callback.requestUrl!!.queryParameter("ticket"))
            assertNull(callback.getHeader("Cookie"))
            assertNull(callback.getHeader("Authorization"))
            assertEquals(emptyList<Classmate>(), mobile.classmates("student", 161, 23))
            val check = server.takeRequest()
            assertEquals("/eams-micro-server/api/v1/lesson/student/course-table/161", check.path)
            assertNull(check.getHeader("Cookie"))
            val roster = server.takeRequest()
            assertNull(roster.getHeader("Cookie"))
            assertEquals("example-token", roster.getHeader("Authorization"))
            assertFalse(roster.path!!.contains("token"))
            assertEquals(4, server.requestCount)
        }
    }

    @Test fun missingAndExpiredCourseAccessNeverReachesTheRoster() {
        MockWebServer().use { server ->
            val session = MobileAcademicSession { 0L }.apply { set("student", "test-token") }
            val mobile = client(server, session)
            server.enqueue(MockResponse().setBody("""{"data":[{"id":1,"course":{"id":23,"nameZh":"课程"}}]}"""))
            assertThrows(SchoolPageException::class.java) { mobile.classmates("student", 161, 23) }
            assertEquals(1, server.requestCount)
            var now = 0L
            val expiring = MobileAcademicSession { now.also { now += 1000000L } }.apply { set("student", "test-token") }
            server.enqueue(MockResponse().setBody("""{"data":[{"id":23,"course":{"nameZh":"实践"}}]}"""))
            assertThrows(SchoolSessionExpired::class.java) { client(server, expiring).classmates("student", 161, 23) }
            assertEquals(2, server.requestCount)
            repeat(2) { assertEquals("/eams-micro-server/api/v1/lesson/student/course-table/161", server.takeRequest().path) }
        }
    }

    @Test fun missingOrExpiredCasAndUnexpectedRedirectsNeverSendASecondRequest() {
        MockWebServer().use { server ->
            val home = server.url("/uniapp/index.html")
            val login = server.url("/eams-door/jwt/cas/login")
            val mobile = client(server)
            val noAuth = MobileAcademicClient(OkHttpClient(), "test-client", server.url("/"), server.url("/authserver/login"))
            assertThrows(SchoolSessionExpired::class.java) { noAuth.authorize() }
            assertEquals(0, server.requestCount)
            val replies = listOf(
                MockResponse().setBody("<html>private</html>"),
                MockResponse().setResponseCode(302).addHeader("Location", "https://other.invalid/?ticket=private"),
                MockResponse().setResponseCode(302).addHeader("Location", "$login?redirect_uri=https://other.invalid/&ticket=fake"),
                MockResponse().setResponseCode(302).addHeader("Location", "$login?redirect_uri=$home&ticket=a&ticket=b"),
            )
            replies.forEachIndexed { i, reply ->
                server.enqueue(reply)
                val error = assertThrows(SchoolSessionExpired::class.java) { mobile.authorize() }
                assertFalse(error.message.orEmpty().contains("private"))
                assertEquals(i + 1, server.requestCount)
            }
            server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "$login?redirect_uri=$home&ticket=a"))
            server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "https://other.invalid/?idToken=private"))
            assertThrows(SchoolSessionExpired::class.java) { mobile.authorize() }
            assertEquals(6, server.requestCount)
        }
    }

    @Test fun mobileSemesterCoursesCalendarAndTodoRoutesRetainOnlyDisplayFields() {
        MockWebServer().use { server ->
            val mobile = client(server)
            server.enqueue(MockResponse().setBody("""{"result":0,"data":[
                {"id":1,"course":{"nameZh":"实践","credits":1},"scheduleState":"unpublish","stdCount":21},
                {"id":"2","course":{"nameZh":"数学"},"teacherAssignmentList":["甲"],"students":["private"],
                 "schedules":[{"date":"2026-10-02","originalDate":"2026-10-01","room":{"nameZh":"A"},
                  "startTime":820,"endTime":"09:45","teacherId":"private"},{"date":"2026-09-08"},{"date":"bad"}]}]}"""))
            val courses = mobile.courses(161, "temporary")
            assertEquals(2, courses.size)
            assertEquals(true, courses.first().unpublished)
            assertEquals(21, courses.first().count)
            assertEquals(2, courses.last().meetings.size)
            val meeting = courses.last().meetings.last()
            assertEquals("08:20", meeting.start)
            assertEquals("09:45", meeting.end)
            assertEquals("2026-10-01", meeting.original.toString())
            assertFalse(courses.toString().contains("private"))
            assertEquals("/eams-micro-server/api/v1/lesson/student/course-table/161", server.takeRequest().path)
            server.enqueue(MockResponse().setBody("""{"data":[{"id":161,"startDate":"2026-09-07","endDate":"2026-10-04",
                "weekStartOnSunday":false,"weekIndices":[1,2,3,4]}]}"""))
            server.enqueue(MockResponse().setBody("""{"data":[{"nameZh":"教学周","startDate":"2026-09-10","endDate":"2026-09-12"}]}"""))
            val calendar = mobile.calendar(161, "temporary")
            assertEquals(4, calendar.weeks)
            assertEquals("教学周", calendar.events.single().name)
            assertEquals("/eams-door/api/v1/calendar/get-all-semesters", server.takeRequest().path)
            assertEquals("/eams-door/api/v1/calendar/get-calendar-event?semesterId=161", server.takeRequest().path)
            server.enqueue(MockResponse().setBody("""{"todos":[{"item":"评教","todoCount":2,"appUrl":"private"},{"item":"无","todoCount":0}]}"""))
            assertEquals(listOf(AcademicTodo("评教", 2)), mobile.todos("temporary"))
            val task = server.takeRequest()
            assertEquals("/eams-door/api/v1/todo/getTodos", task.path)
            assertEquals("JWTToken  temporary", task.getHeader("Authorization"))
            assertEquals("temporary", task.getHeader("X-FORWARD-ID-TOKEN"))
            assertNull(task.getHeader("Cookie"))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"todos":[{"item":"评教","todoCount":1}]}}"""))
            assertEquals(listOf(AcademicTodo("评教", 1)), mobile.todos("temporary"))
            server.enqueue(MockResponse().setBody("""{"code":500,"todos":[]}"""))
            assertThrows(java.io.IOException::class.java) { mobile.todos("temporary") }
        }
    }

    @Test fun calendarIncludesUnscheduledWeeksAfterTheLastClass() {
        val start = LocalDate.parse("2026-09-07")
        val calendar = SemesterCalendar(start, LocalDate.parse("2027-01-17"), 19, false, emptyList())
        val first = WeekBlock(1, start.toString(), emptyList())
        val full = calendar.completeWeeks(listOf(first))
        assertEquals(19, full.size)
        assertEquals(first, full.first())
        assertEquals("2027-01-11", full.last().monday)
        assertEquals("2027-01-17", full.last().days.last().date)
        assertEquals(19, full.last().days.last().week)
        assertEquals(full, calendar.copy(weeks = 18).completeWeeks(full))
        assertEquals(19, calendar.completeWeeks(emptyList()).size)
    }

    @Test fun tokensAreScopedToTheAccountAndExpireAfterThirtyMinutesEvenWhenUsed() {
        var now = 500L
        val session = MobileAcademicSession { now }
        session.set("00123", "old")
        assertThrows(SchoolSessionExpired::class.java) { session.tokenFor("456") }
        session.set("456", "new")
        session.clear("old")
        now += 30 * 60_000L - 1
        assertEquals("new", session.tokenFor("456"))
        now++
        assertThrows(SchoolSessionExpired::class.java) { session.tokenFor("456") }
        assertNull(session.expiresAt.value)
        session.set("456", "newer")
        session.clear()
        assertThrows(SchoolSessionExpired::class.java) { session.tokenFor("456") }
    }
}
