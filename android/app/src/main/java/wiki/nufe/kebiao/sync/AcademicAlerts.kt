package wiki.nufe.kebiao.sync

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.time.ZoneId
import java.time.ZonedDateTime
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicHubCache
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.CourseSelectionClient
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.SelectionTurn
import wiki.nufe.kebiao.diag.Diag
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.remind.Reminders
import wiki.nufe.kebiao.ui.MainActivity

/**
 * 学业信息更新通知（出分提醒 / 排考更新 / 教务新公告）：
 * - 搭车 SyncWorker 后台分频拉取（成绩 2h、考试 4h、公告 4h，夜间 23:00–07:00 静默不查教务）；
 * - 基于 AcademicHubCache 加密基线做严格 Diff，首次建立基线不刷屏；
 * - 所有通知通道显式开启震动，点击深链直达学业Hub 对应子页。
 */
object AcademicAlerts {
    const val CHANNEL_GRADES = "academic_grades_v1"
    const val CHANNEL_EXAMS = "academic_exams_v1"
    const val CHANNEL_NOTICES = "academic_notices_v1"
    const val CHANNEL_SELECTION = "academic_selection_v1"

    private const val ID_GRADES = 41_101
    private const val ID_EXAMS = 41_102
    private const val ID_NOTICES = 41_103
    private const val ID_SELECTION = 41_104

    private const val PREFS = "academic_alerts"
    private const val KEY_SEEN_GRADES = "seen_grades"
    private const val KEY_SEEN_EXAMS = "seen_exams"
    private const val KEY_SEEN_NOTICES = "seen_notices"
    private const val KEY_SEEN_SELECTION = "seen_selection_turns"
    private const val KEY_SELECTION_CHECKED_AT = "selection_checked_at"
    private const val KEY_SELECTION_BASELINE_READY = "selection_baseline_ready"

    internal const val POLL_GRADES_MS = 2 * 60 * 60_000L
    internal const val POLL_EXAMS_MS = 4 * 60 * 60_000L
    internal const val POLL_NOTICES_MS = 4 * 60 * 60_000L
    internal const val POLL_SELECTION_MS = 2 * 60 * 60_000L

    private val SHANGHAI: ZoneId = ZoneId.of("Asia/Shanghai")

    data class ExamDiff(
        val added: List<AcademicEntry> = emptyList(),
        val updated: List<AcademicEntry> = emptyList(),
    ) {
        val isEmpty: Boolean get() = added.isEmpty() && updated.isEmpty()
    }

    internal fun isQuietHours(now: ZonedDateTime = ZonedDateTime.now(SHANGHAI)): Boolean {
        val hour = now.withZoneSameInstant(SHANGHAI).hour
        return hour >= 23 || hour < 7
    }

    internal fun gradeKey(semesterId: Int?, entry: AcademicEntry): String {
        val code = entry.grade?.courseCode?.trim().orEmpty().ifBlank { entry.title.trim() }
        val lesson = entry.grade?.lessonCode?.trim().orEmpty()
        return "${semesterId ?: 0}|$code|$lesson"
    }

    private fun isPublishedGrade(entry: AcademicEntry): Boolean =
        entry.grade?.published ?: (entry.badge.isNotBlank() && entry.badge != "未发布")

    internal fun diffNewGrades(
        previous: AcademicResult?,
        current: AcademicResult,
        alreadyNotified: Set<String> = emptySet(),
    ): List<AcademicEntry> {
        if (previous == null) return emptyList()
        if (current.currentSemesterId != null && current.selectedSemesterId != current.currentSemesterId) {
            return emptyList()
        }
        val prevKeys = previous.items
            .filter(::isPublishedGrade)
            .map { gradeKey(previous.selectedSemesterId, it) }
            .toSet()
        return current.items.filter { entry ->
            if (!isPublishedGrade(entry)) return@filter false
            val k = gradeKey(current.selectedSemesterId, entry)
            k !in prevKeys && k !in alreadyNotified
        }
    }

    internal fun examIdentityKey(entry: AcademicEntry): String = entry.title.trim()

    internal fun examDetailSignature(entry: AcademicEntry): String {
        val meta = entry.exam
        return listOf(
            entry.title.trim(),
            meta?.startAt?.trim().orEmpty().ifBlank { entry.subtitle.trim() },
            meta?.campus?.trim().orEmpty(),
            meta?.building?.trim().orEmpty(),
            meta?.room?.trim().orEmpty(),
        ).joinToString("|")
    }

    internal fun diffExamChanges(
        previous: AcademicResult?,
        current: AcademicResult,
        alreadyNotifiedSigs: Set<String> = emptySet(),
    ): ExamDiff {
        if (previous == null) return ExamDiff()
        val prevByCourse = previous.items
            .filterNot { it.finished }
            .associateBy(::examIdentityKey)
        val added = mutableListOf<AcademicEntry>()
        val updated = mutableListOf<AcademicEntry>()
        for (entry in current.items) {
            if (entry.finished) continue
            val sig = examDetailSignature(entry)
            if (sig in alreadyNotifiedSigs) continue
            val old = prevByCourse[examIdentityKey(entry)]
            when {
                old == null -> added += entry
                examDetailSignature(old) != sig -> updated += entry
            }
        }
        return ExamDiff(added = added, updated = updated)
    }

    internal fun noticeKey(entry: AcademicEntry): String =
        "${entry.title.trim()}|${entry.subtitle.trim()}"

    internal fun diffNewNotices(
        previous: AcademicResult?,
        current: AcademicResult,
        alreadyNotified: Set<String> = emptySet(),
    ): List<AcademicEntry> {
        if (previous == null) return emptyList()
        val prevKeys = previous.items.map(::noticeKey).toSet()
        return current.items.filter { entry ->
            val k = noticeKey(entry)
            k !in prevKeys && k !in alreadyNotified
        }
    }

    internal fun formatGradeNotification(newGrades: List<AcademicEntry>, hideScore: Boolean): Pair<String, String> {
        if (newGrades.size == 1) {
            val g = newGrades.first()
            val score = g.grade?.grade?.ifBlank { null } ?: g.badge.ifBlank { null }
            val text = if (hideScore || score == null) {
                "《${g.title}》已出成绩，点击查看详情。"
            } else {
                "《${g.title}》成绩：$score，点击查看详情。"
            }
            return "新成绩已发布" to text
        }
        val names = newGrades.take(3).joinToString("、") { it.title }
        val suffix = if (newGrades.size > 3) " 等 ${newGrades.size} 门" else ""
        return "本学期新出 ${newGrades.size} 门成绩" to "$names$suffix，点击查看详情。"
    }

    internal fun formatExamNotification(diff: ExamDiff): Pair<String, String> {
        val total = diff.added.size + diff.updated.size
        if (total == 1) {
            val isAdded = diff.added.isNotEmpty()
            val entry = (diff.added.firstOrNull() ?: diff.updated.first())
            val title = if (isAdded) "新增考试安排" else "考试安排有变动"
            val detail = listOf(entry.subtitle, entry.detail).filter(String::isNotBlank).joinToString(" · ")
            return title to "《${entry.title}》$detail"
        }
        val parts = buildList {
            if (diff.added.isNotEmpty()) add("新增 ${diff.added.size} 场")
            if (diff.updated.isNotEmpty()) add("变动 ${diff.updated.size} 场")
        }.joinToString("，")
        val names = (diff.added + diff.updated).take(3).joinToString("、") { it.title }
        return "考试安排更新（$parts）" to "$names，点击查看详情。"
    }

    internal fun formatNoticeNotification(newNotices: List<AcademicEntry>): Pair<String, String> {
        if (newNotices.size == 1) {
            return "新教务公告" to newNotices.first().title
        }
        return "有 ${newNotices.size} 条新教务公告" to "${newNotices.first().title} 等，点击查看。"
    }

    internal fun diffNewSelectionTurns(
        baselineReady: Boolean,
        current: List<SelectionTurn>,
        seenTurnIds: Set<String>,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
    ): List<SelectionTurn> {
        val active = current.filter { it.endAt <= 0.0 || it.endAt >= nowSec }
        if (!baselineReady) return emptyList()
        return active.filter { it.id.toString() !in seenTurnIds }
    }

    internal fun formatSelectionNotification(newTurns: List<SelectionTurn>): Pair<String, String> {
        if (newTurns.size == 1) {
            val turn = newTurns.first()
            return "新选课批次开放" to "${turn.name}（${turn.startText.ifBlank { "点击查看开放时间" }}）"
        }
        val names = newTurns.take(3).joinToString("、") { it.name }
        return "有 ${newTurns.size} 个新选课批次" to "$names，点击提前预设志愿。"
    }

    /** 供 SyncWorker 顺路调用：按分频节流检查成绩/考试/公告更新，同步更新缓存并发送差异通知。 */
    suspend fun checkInBackground(context: Context) {
        val app = context.applicationContext
        val repo = Repository(app)
        if (repo.needsLogin || !repo.hasTimetable) return
        val wantGrades = repo.academicGradeAlertEnabled
        val wantExams = repo.academicExamAlertEnabled
        val wantNotices = repo.academicNoticeAlertEnabled
        val wantSelection = repo.academicSelectionAlertEnabled && Hosting.state(app).hosted
        if (!wantGrades && !wantExams && !wantNotices && !wantSelection) return
        if (isQuietHours()) return

        val snap = AcademicHubCache.load(app)
        val nowMs = System.currentTimeMillis()
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val dueGrades = wantGrades && snap.grades?.isFresh(POLL_GRADES_MS, nowMs) != true
        val dueExams = wantExams && snap.exams?.isFresh(POLL_EXAMS_MS, nowMs) != true
        val dueNotices = wantNotices && snap.notices?.isFresh(POLL_NOTICES_MS, nowMs) != true
        val dueSelection = wantSelection && (nowMs - prefs.getLong(KEY_SELECTION_CHECKED_AT, 0L) >= POLL_SELECTION_MS)
        if (!dueGrades && !dueExams && !dueNotices && !dueSelection) return

        val client = repo.academicClient()
        val canNotify = Reminders.canNotify(app)

        var newGradesRes: AcademicResult? = null
        var newExamsRes: AcademicResult? = null
        var newNoticesRes: AcademicResult? = null

        if (dueGrades) {
            runCatching { client.latestGrades() }
                .onSuccess { fetched ->
                    newGradesRes = fetched
                    val seen = prefs.getStringSet(KEY_SEEN_GRADES, emptySet()).orEmpty()
                    val added = diffNewGrades(snap.grades?.result, fetched, seen)
                    if (added.isNotEmpty()) {
                        val updatedSeen = seen + added.map { gradeKey(fetched.selectedSemesterId, it) }
                        prefs.edit().putStringSet(KEY_SEEN_GRADES, updatedSeen).apply()
                        if (canNotify) {
                            val (title, text) = formatGradeNotification(added, repo.academicGradeAlertHideScore)
                            post(app, CHANNEL_GRADES, "成绩出分提醒", NotificationManager.IMPORTANCE_HIGH, ID_GRADES, title, text, MainActivity.VIEW_ACADEMIC_GRADES)
                        }
                    }
                }
                .onFailure { Diag.w("academic alert grades check failed: ${it.javaClass.simpleName}") }
        }

        if (dueExams) {
            runCatching { client.exams() }
                .onSuccess { fetched ->
                    newExamsRes = fetched
                    val seen = prefs.getStringSet(KEY_SEEN_EXAMS, emptySet()).orEmpty()
                    val diff = diffExamChanges(snap.exams?.result, fetched, seen)
                    if (!diff.isEmpty) {
                        val updatedSeen = seen + (diff.added + diff.updated).map(::examDetailSignature)
                        prefs.edit().putStringSet(KEY_SEEN_EXAMS, updatedSeen).apply()
                        if (canNotify) {
                            val (title, text) = formatExamNotification(diff)
                            post(app, CHANNEL_EXAMS, "考试安排更新", NotificationManager.IMPORTANCE_HIGH, ID_EXAMS, title, text, MainActivity.VIEW_ACADEMIC_EXAMS)
                        }
                    }
                }
                .onFailure { Diag.w("academic alert exams check failed: ${it.javaClass.simpleName}") }
        }

        if (dueNotices) {
            runCatching { client.notices() }
                .onSuccess { fetched ->
                    newNoticesRes = fetched
                    val seen = prefs.getStringSet(KEY_SEEN_NOTICES, emptySet()).orEmpty()
                    val added = diffNewNotices(snap.notices?.result, fetched, seen)
                    if (added.isNotEmpty()) {
                        val updatedSeen = seen + added.map(::noticeKey)
                        prefs.edit().putStringSet(KEY_SEEN_NOTICES, updatedSeen).apply()
                        if (canNotify) {
                            val (title, text) = formatNoticeNotification(added)
                            post(app, CHANNEL_NOTICES, "教务公告提醒", NotificationManager.IMPORTANCE_DEFAULT, ID_NOTICES, title, text, MainActivity.VIEW_ACADEMIC_NOTICES)
                        }
                    }
                }
                .onFailure { Diag.w("academic alert notices check failed: ${it.javaClass.simpleName}") }
        }

        if (dueSelection) {
            runCatching { CourseSelectionClient.overview(app) }
                .onSuccess { fetched ->
                    CourseSelectionClient.cachedOverview = fetched
                    val baselineReady = prefs.getBoolean(KEY_SELECTION_BASELINE_READY, false)
                    val seen = prefs.getStringSet(KEY_SEEN_SELECTION, emptySet()).orEmpty()
                    val added = diffNewSelectionTurns(baselineReady, fetched.turns, seen)
                    val updatedSeen = seen + fetched.turns.map { it.id.toString() }
                    prefs.edit()
                        .putLong(KEY_SELECTION_CHECKED_AT, nowMs)
                        .putBoolean(KEY_SELECTION_BASELINE_READY, true)
                        .putStringSet(KEY_SEEN_SELECTION, updatedSeen)
                        .apply()
                    if (added.isNotEmpty() && canNotify) {
                        val (title, text) = formatSelectionNotification(added)
                        post(
                            app,
                            CHANNEL_SELECTION,
                            "选课开放提醒",
                            NotificationManager.IMPORTANCE_HIGH,
                            ID_SELECTION,
                            title,
                            text,
                            MainActivity.VIEW_ACADEMIC_SELECTION,
                        )
                    }
                }
                .onFailure { Diag.w("academic alert selection check failed: ${it.javaClass.simpleName}") }
        }

        if (newGradesRes != null || newExamsRes != null || newNoticesRes != null) {
            val ts = System.currentTimeMillis()
            AcademicHubCache.update(app) { cur ->
                cur.copy(
                    grades = newGradesRes?.let { AcademicHubCache.Section(it, ts) } ?: cur.grades,
                    exams = newExamsRes?.let { AcademicHubCache.Section(it, ts) } ?: cur.exams,
                    notices = newNoticesRes?.let { AcademicHubCache.Section(it, ts) } ?: cur.notices,
                )
            }
            if (newExamsRes != null) ExamReminders.reschedule(app)
        }
    }

    private fun post(
        context: Context,
        channelId: String,
        channelName: String,
        importance: Int,
        notificationId: Int,
        title: String,
        text: String,
        targetView: String,
    ) {
        if (Build.VERSION.SDK_INT >= 26) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(channelId) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(channelId, channelName, importance).apply {
                        Reminders.configureAlertChannel(this)
                    },
                )
            }
        }
        val intent = Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_VIEW, targetView)
        val open = PendingIntent.getActivity(
            context, notificationId, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notify_calendar)
            .setLargeIcon(Reminders.appIconBitmap(context))
            .setContentTitle(title)
            .setContentText(text)
            .setPriority(if (importance >= NotificationManager.IMPORTANCE_HIGH) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setVibrate(Reminders.VIBRATION_PATTERN)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(notificationId, notification)
        } catch (_: SecurityException) {
        }
    }

    internal fun postTestGradeAlert(context: Context, hideScore: Boolean) {
        val sample = listOf(
            AcademicEntry(
                title = "概率论与数理统计",
                badge = "93",
                grade = wiki.nufe.kebiao.data.GradeMeta(
                    courseCode = "MA201", lessonCode = "01", credits = 3.0,
                    grade = "93", gradePoint = 4.3, passed = true, published = true,
                ),
            ),
        )
        val (title, text) = formatGradeNotification(sample, hideScore)
        post(context, CHANNEL_GRADES, "成绩出分提醒", NotificationManager.IMPORTANCE_HIGH, ID_GRADES, title, text, MainActivity.VIEW_ACADEMIC_GRADES)
    }

    internal fun postTestExamUpdateAlert(context: Context) {
        val sample = ExamDiff(
            added = listOf(
                AcademicEntry(
                    title = "宏观经济学",
                    subtitle = "12月22日 14:00~16:00",
                    detail = "仙林校区 · 德经楼 · 101",
                ),
            ),
        )
        val (title, text) = formatExamNotification(sample)
        post(context, CHANNEL_EXAMS, "考试安排更新", NotificationManager.IMPORTANCE_HIGH, ID_EXAMS, title, text, MainActivity.VIEW_ACADEMIC_EXAMS)
    }

    internal fun postTestNoticeAlert(context: Context) {
        val sample = listOf(AcademicEntry("关于 2026-2027-1 学期期末考试安排的通知", "2026-12-15"))
        val (title, text) = formatNoticeNotification(sample)
        post(context, CHANNEL_NOTICES, "教务公告提醒", NotificationManager.IMPORTANCE_DEFAULT, ID_NOTICES, title, text, MainActivity.VIEW_ACADEMIC_NOTICES)
    }

    internal fun postTestSelectionAlert(context: Context) {
        val sample = listOf(
            SelectionTurn(
                id = 9999,
                studentId = 0,
                name = "2026秋通识选修第一轮",
                startAt = 0.0,
                endAt = 0.0,
                startText = "明天 12:30",
                rules = emptyList(),
                limitCount = 2,
            ),
        )
        val (title, text) = formatSelectionNotification(sample)
        post(context, CHANNEL_SELECTION, "选课开放提醒", NotificationManager.IMPORTANCE_HIGH, ID_SELECTION, title, text, MainActivity.VIEW_ACADEMIC_SELECTION)
    }

    fun clear(context: Context) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
        NotificationManagerCompat.from(context).apply {
            cancel(ID_GRADES)
            cancel(ID_EXAMS)
            cancel(ID_NOTICES)
            cancel(ID_SELECTION)
        }
    }
}
