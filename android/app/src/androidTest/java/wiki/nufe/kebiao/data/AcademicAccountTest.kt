package wiki.nufe.kebiao.data

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import wiki.nufe.kebiao.remind.ExamReminderReceiver
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.remind.Reminders

class AcademicAccountTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val repo = Repository(context)

    @Before
    fun setUp() {
        repo.clearLocalData()
        importFixture("SYNTHETIC-001")
    }

    @After
    fun tearDown() {
        repo.clearLocalData()
    }

    private fun importFixture(code: String) = runBlocking {
        fun fixture(name: String) = InstrumentationRegistry.getInstrumentation().context.assets
            .open("timetable/$name").bufferedReader().use { it.readText() }
        repo.importPageData(
            fixture("course.html"), fixture("print-data.json").replace("SYNTHETIC-001", code),
            fixture("detail.json"), SchoolCookieJar(), "emulator-test",
        )
    }

    @Test
    fun reimportRejectsOldResponsesAndCookiesAndClearsAccountData() {
        val oldEpoch = repo.accountEpoch
        val oldSession = CasSessionManager(context).load()
        val oldGrades = AcademicHubCache.Section(
            AcademicResult(listOf(AcademicEntry("合成课程")), selectedSemesterId = 1, currentSemesterId = 1),
            System.currentTimeMillis(),
        )
        AcademicHubCache.update(context) { it.copy(grades = oldGrades) }
        assertNotNull(AcademicClient.cachedResult("grades:current"))
        val selection = context.getSharedPreferences("selection_overview_cache", Context.MODE_PRIVATE)
        selection.edit().putString("overview_json", "old").putString("encrypted", "old").commit()
        repo.universityEnrollYear = 2024
        repo.universityDurationYears = 5

        importFixture("SYNTHETIC-002")
        oldSession.capture(SchoolUrls.COURSE, "TEST=stale")
        assertFalse(CasSessionManager(context).load().hasSession)
        assertFalse(Repository(context).ifAccountCurrent(oldEpoch) {
            AcademicHubCache.update(context) { it.copy(grades = oldGrades) }
        })
        assertNull(AcademicHubCache.load(context).grades)
        assertNull(AcademicClient.cachedResult("grades:current"))
        assertEquals(emptyMap<String, Any>(), selection.all)
        assertNull(repo.universityEnrollYear)
        assertEquals(4, repo.universityDurationYears)
        assertEquals("SYNTHETIC-002", runBlocking { repo.cachedProfile() }?.student?.code)

        val secondEpoch = repo.accountEpoch
        repo.clearLocalData()
        assertFalse(repo.ifAccountCurrent(secondEpoch) { error("stale response") })
    }

    @Test
    fun encryptedCatalogIsBoundedExpiresAndClearsOnReimport() {
        val epoch = repo.accountEpoch
        val turn = SelectionTurn(8, 123456789, "合成测试批次", 0.0, 0.0, "", emptyList(), 1)
        val lesson = SelectionLesson.parse(JSONObject("""{"id":100,"name":"SYNTHETIC-LESSON"}"""))
        val catalog = SelectionCatalog(turn, listOf(lesson), 1, false)
        val dir = File(context.noBackupFilesDir, "selection-catalogs")
        fun save(scope: String, now: Long = System.currentTimeMillis()) {
            val key = SelectionCatalogCache.key(turn, scope, false)
            val cipher = requireNotNull(SelectionCatalogCache.encode(key, catalog, now))
            SelectionCatalogCache.save(context, key, catalog, now, cipher)
        }
        fun read(scope: String) = CourseSelectionClient.loadDiskCatalog(context, epoch, turn, false, scope)?.data
        save("expired", System.currentTimeMillis() - CourseSelectionClient.MAX_STALE_CATALOG_MS)
        assertNull(read("expired"))
        repeat(9) { save("scope$it") }
        assertTrue(dir.listFiles().orEmpty().size in 1..6)
        assertTrue(dir.listFiles().orEmpty().all {
            !it.name.contains("123456789") && !it.readText().contains("SYNTHETIC-LESSON")
        })
        assertEquals(catalog, read("scope8"))
        assertNull(CourseSelectionClient.loadDiskCatalog(context, epoch, turn, true, "scope8"))
        val diskKey = SelectionCatalogCache.key(turn, "disk", false)
        val disk = File(dir, diskKey)
        disk.writeBytes(requireNotNull(SelectionCatalogCache.encode(diskKey, catalog, System.currentTimeMillis())))
        assertEquals(catalog, read("disk"))
        disk.writeBytes(byteArrayOf(0, 1, 2))
        assertNull(read("disk"))
        importFixture("SYNTHETIC-002")
        assertTrue(dir.listFiles().isNullOrEmpty())
        assertNull(read("scope8"))
        assertNull(CourseSelectionClient.loadDiskCatalog(context, repo.accountEpoch, turn, false, "scope8"))
    }

    @Test
    fun hostedOverviewNeverRestoresIntoLocalMode() {
        val hosted = CourseSelectionClient.Overview(emptyList(), emptyList(), hosted = true)
        val json = CourseSelectionClient.diskPayload(hosted, System.currentTimeMillis())
        val encrypted = DeviceKeys.encrypt(json.toString().toByteArray(), "selection-overview-v1")
        val encoded = java.util.Base64.getEncoder().encodeToString(encrypted)
        context.getSharedPreferences("selection_overview_cache", Context.MODE_PRIVATE)
            .edit().putString("encrypted", encoded).commit()
        assertFalse(Hosting.state(context).hosted)
        assertNull(CourseSelectionClient.loadDiskOverview(context))
        assertNull(CourseSelectionClient.cachedOverviewAny)
    }

    @Test
    fun lateEnrollmentResponseCannotBindTheNextAccount() {
        val prefs = context.getSharedPreferences("community", Context.MODE_PRIVATE)
        val previousSite = prefs.getString("dev_site", null)
        val jar = SchoolCookieJar().apply { capture(SchoolUrls.COURSE, "TEST=synthetic") }
        CasSessionManager(context).replace(jar.serialize())
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
            server.soTimeout = 10_000
            prefs.edit().putString("dev_site", "http://localhost:${server.localPort}").commit()
            try {
                val enrollment = FutureTask { runCatching { Hosting.enroll(context) }.exceptionOrNull() }
                Thread(enrollment).start()
                server.accept().use { socket ->
                    socket.soTimeout = 10_000
                    val request = socket.getInputStream().bufferedReader(Charsets.ISO_8859_1)
                    assertTrue(request.readLine().startsWith("POST /api/app/enroll "))
                    val headers = generateSequence { request.readLine() }.takeWhile { it.isNotEmpty() }.toList()
                    val size = headers.first { it.startsWith("Content-Length:", true) }.substringAfter(':').trim().toInt()
                    repeat(size) { check(request.read() != -1) }
                    importFixture("SYNTHETIC-002")
                    val body = """{"token":"synthetic","device_id":"old-device"}"""
                    val response = "HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body"
                    socket.getOutputStream().write(response.toByteArray())
                }
                assertTrue(enrollment.get(10, TimeUnit.SECONDS) is Hosting.HostingRejected)
                assertFalse(Hosting.active(context))
            } finally {
                context.getSharedPreferences("hosting", Context.MODE_PRIVATE).edit().clear().commit()
                prefs.edit().putString("dev_site", previousSite).commit()
            }
        }
    }

    @Test
    fun upgradingNotificationChannelsPreservesMutedChannel() {
        val manager = context.getSystemService(NotificationManager::class.java)
        val old = NotificationChannel("test-muted", "测试", NotificationManager.IMPORTANCE_DEFAULT)
        val new = NotificationChannel("test-v2", "测试", NotificationManager.IMPORTANCE_DEFAULT)
        old.setSound(null, null)
        manager.createNotificationChannel(old)
        try {
            assertEquals(old.id, Reminders.ensureAlertChannel(context, old.id, new))
            assertNull(manager.getNotificationChannel(old.id).sound)
            assertNull(manager.getNotificationChannel(new.id))
        } finally {
            manager.deleteNotificationChannel(old.id)
            manager.deleteNotificationChannel(new.id)
        }
    }

    @Test
    fun disablingRemindersOrChangingAccountCancelsScheduledExam() {
        val enabled = repo.examReminderEnabled
        try {
            val start = OffsetDateTime.now(ZoneOffset.ofHours(8)).plusDays(2)
            val exam = ExamMeta("", "测试校区", "", "A101", "考试", "", start.toString(), start.plusHours(2).toString())
            val section = AcademicHubCache.Section(
                AcademicResult(listOf(AcademicEntry("合成考试", exam = exam))), System.currentTimeMillis(),
            )
            AcademicHubCache.update(context) { it.copy(exams = section) }
            fun firstAlarm() = PendingIntent.getBroadcast(
                context, 200_000, Intent(context, ExamReminderReceiver::class.java).setAction(ExamReminders.ACTION),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
            )
            repo.examReminderEnabled = true
            ExamReminders.reschedule(context)
            assertNotNull(firstAlarm())
            repo.examReminderEnabled = false
            ExamReminders.reschedule(context)
            assertNull(firstAlarm())
            repo.examReminderEnabled = true
            ExamReminders.reschedule(context)
            assertNotNull(firstAlarm())
            importFixture("SYNTHETIC-002")
            assertNull(firstAlarm())
        } finally {
            repo.examReminderEnabled = enabled
        }
    }
}
