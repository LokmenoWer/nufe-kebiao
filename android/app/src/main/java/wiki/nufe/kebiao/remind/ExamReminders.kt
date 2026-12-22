package wiki.nufe.kebiao.remind

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.security.MessageDigest
import java.time.LocalDate
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import wiki.nufe.kebiao.BuildConfig
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicHubCache
import wiki.nufe.kebiao.data.Exam
import wiki.nufe.kebiao.data.ExamMeta
import wiki.nufe.kebiao.data.LiveDismissMode
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.diag.Diag
import wiki.nufe.kebiao.ui.MainActivity

/**
 * 考前双节点提醒引擎（独立于上课提醒）：
 * 1. 考前一天 20:00 晚间汇总预告（提醒次日全部考试的时间与考场，便于准备证件与文具）；
 * 2. 考前临场提醒（默认提前 45 分钟，支持 1–120 分钟滚轮选择），支持联动灵动显示并在开考瞬间严格自动收起。
 */
object ExamReminders {
    const val CHANNEL = "exam_reminder_v1"
    const val ACTION = "wiki.nufe.kebiao.EXAM_REMIND"
    private const val PREFS = "exam_reminders"
    private const val ACCOUNT_TOKEN = "account_token"
    private const val REQUEST_OFFSET = 200_000
    private const val MAX_ALARMS = 40
    private const val HORIZON_DAYS = 14L
    private val SHANGHAI: ZoneId = ZoneId.of("Asia/Shanghai")
    private val HM_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm")
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    enum class Kind { EVE, BEFORE }

    data class AlarmItem(
        val atMs: Long,
        val kind: Kind,
        val title: String,
        val text: String,
        val date: String,
        val start: String,
        val end: String,
        val course: String,
        val room: String,
        val examStartMs: Long,
    )

    private data class NormalizedExam(
        val course: String,
        val startMs: Long,
        val endMs: Long,
        val date: LocalDate,
        val startHm: String,
        val endHm: String,
        val place: String,
        val roomShort: String,
    )

    fun rescheduleAsync(context: Context) {
        val app = context.applicationContext
        ioScope.launch { reschedule(app) }
    }

    internal fun plan(
        entries: List<AcademicEntry>?,
        fallbackNextExam: Exam?,
        nowMs: Long,
        leadMinutes: Int,
        includeEve: Boolean,
    ): List<AlarmItem> {
        val horizonEndMs = nowMs + HORIZON_DAYS * 86_400_000L
        val normalized = normalizeExams(entries, fallbackNextExam)
            .filter { it.startMs in (nowMs + 1L)..horizonEndMs }
            .sortedBy { it.startMs }
        if (normalized.isEmpty()) return emptyList()

        val out = mutableListOf<AlarmItem>()

        if (includeEve) {
            normalized.groupBy { it.date }.forEach { (examDate, dayExams) ->
                val eveMs = examDate.minusDays(1)
                    .atTime(LocalTime.of(20, 0))
                    .atZone(SHANGHAI)
                    .toInstant()
                    .toEpochMilli()
                if (eveMs > nowMs) {
                    val first = dayExams.first()
                    val (title, text) = if (dayExams.size == 1) {
                        val loc = first.place.ifBlank { "地点待定" }
                        "明日考试：${first.course}" to "${first.startHm}–${first.endHm} · $loc，记得带好证件与文具。"
                    } else {
                        val summary = dayExams.joinToString("、") { e ->
                            val r = e.roomShort.ifBlank { e.place }.ifBlank { "地点待定" }
                            "${e.startHm} ${e.course}（$r）"
                        }
                        "明天有 ${dayExams.size} 场考试" to "$summary，记得带好证件。"
                    }
                    out += AlarmItem(
                        atMs = eveMs,
                        kind = Kind.EVE,
                        title = title,
                        text = text,
                        date = examDate.toString(),
                        start = first.startHm,
                        end = first.endHm,
                        course = first.course,
                        room = first.roomShort.ifBlank { first.place },
                        examStartMs = first.startMs,
                    )
                }
            }
        }

        if (leadMinutes > 0) {
            val leadText = if (leadMinutes % 60 == 0) "${leadMinutes / 60} 小时" else "$leadMinutes 分钟"
            for (exam in normalized) {
                val atMs = exam.startMs - leadMinutes * 60_000L
                if (atMs <= nowMs) continue
                val loc = exam.place.ifBlank { "地点待定" }
                out += AlarmItem(
                    atMs = atMs,
                    kind = Kind.BEFORE,
                    title = "${leadText}后考试：${exam.course}",
                    text = "${exam.startHm}–${exam.endHm} · $loc",
                    date = exam.date.toString(),
                    start = exam.startHm,
                    end = exam.endHm,
                    course = exam.course,
                    room = exam.roomShort.ifBlank { loc },
                    examStartMs = exam.startMs,
                )
            }
        }

        return out.sortedBy { it.atMs }.take(MAX_ALARMS)
    }

    private fun normalizeExams(entries: List<AcademicEntry>?, fallbackNextExam: Exam?): List<NormalizedExam> {
        // 只有尚未拉取完整考表才回退。最新考表已明确清空时，旧课表中一周才刷一次的 nextExam 可能已取消。
        if (entries == null) return listOfNotNull(fallbackNextExam?.let(::fromLegacyExam))
        val list = mutableListOf<NormalizedExam>()
        val seen = mutableSetOf<String>()
        for (entry in entries) {
            if (entry.finished) continue
            val meta = entry.exam ?: continue
            val item = fromMeta(entry.title, meta, entry.detail) ?: continue
            if (seen.add("${item.course}|${item.startMs}")) list += item
        }
        return list
    }

    private fun fromMeta(course: String, meta: ExamMeta, fallbackDetail: String): NormalizedExam? {
        val start = meta.startAt?.let { runCatching { OffsetDateTime.parse(it) }.getOrNull() } ?: return null
        val startZdt = start.atZoneSameInstant(SHANGHAI)
        val endZdt = meta.endAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(SHANGHAI) }.getOrNull() }
            ?: startZdt.plusHours(2)
        val place = listOf(meta.campus, meta.building, meta.room)
            .filter(String::isNotBlank)
            .joinToString(" · ")
            .ifBlank { fallbackDetail }
        val roomShort = listOf(meta.building, meta.room).filter(String::isNotBlank).joinToString(" ")
        return NormalizedExam(
            course = course.trim(),
            startMs = startZdt.toInstant().toEpochMilli(),
            endMs = endZdt.toInstant().toEpochMilli(),
            date = startZdt.toLocalDate(),
            startHm = startZdt.format(HM_FMT),
            endHm = endZdt.format(HM_FMT),
            place = place,
            roomShort = roomShort,
        )
    }

    private fun fromLegacyExam(exam: Exam): NormalizedExam? {
        val start = runCatching { OffsetDateTime.parse(exam.startAt) }.getOrNull() ?: return null
        val startZdt = start.atZoneSameInstant(SHANGHAI)
        val endZdt = runCatching { OffsetDateTime.parse(exam.endAt).atZoneSameInstant(SHANGHAI) }.getOrNull()
            ?: startZdt.plusHours(2)
        val place = listOf(exam.campus, exam.room).filter(String::isNotBlank).joinToString(" · ")
        return NormalizedExam(
            course = exam.course.trim(),
            startMs = startZdt.toInstant().toEpochMilli(),
            endMs = endZdt.toInstant().toEpochMilli(),
            date = startZdt.toLocalDate(),
            startHm = startZdt.format(HM_FMT),
            endHm = endZdt.format(HM_FMT),
            place = place,
            roomShort = exam.room,
        )
    }

    fun ensureChannel(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) != null) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "考前提醒", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "考试前晚预告与考前临场提醒，开考时自动收起"
                Reminders.configureAlertChannel(this)
            },
        )
    }

    fun reschedule(context: Context, force: Boolean = false) {
        val app = context.applicationContext
        val repo = Repository(app)
        // 和账号导入、清除共用一把锁，避免清理之后旧闹钟又被排回。
        repo.ifAccountCurrent(repo.accountEpoch) {
            if (!repo.hasTimetable || !repo.examReminderEnabled) {
                clear(app)
                return@ifAccountCurrent
            }
            val entries = AcademicHubCache.load(app).exams?.result?.items
            val items = plan(
                entries = entries,
                fallbackNextExam = if (entries == null) repo.cached()?.payload?.nextExam else null,
                nowMs = System.currentTimeMillis(),
                leadMinutes = repo.examRemindLeadMinutes,
                includeEve = repo.examEveReminderEnabled,
            )
            schedule(app, items, force)
        }
    }

    private fun schedule(app: Context, items: List<AlarmItem>, force: Boolean) {
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val useClock = Reminders.needsAlarmClock()
        // 仅保存摘要，避免把课程和考场明文写入偏好文件。
        val signature = java.util.Base64.getEncoder().encodeToString(
            MessageDigest.getInstance("SHA-256").digest("$useClock|$items".toByteArray()),
        )
        val nowMs = System.currentTimeMillis()
        val savedSig = prefs.getString("sig", null)
        val savedMinAt = prefs.getLong("min_at", 0L)
        val armed = items.isEmpty() || pending(app, 0, null) != null
        if (!force && savedSig == signature && armed && (items.isEmpty() || savedMinAt > nowMs)) {
            return
        }
        val alarms = app.getSystemService(AlarmManager::class.java)
        val previous = prefs.getInt("count", MAX_ALARMS)
        for (i in items.size until maxOf(previous, items.size)) {
            pending(app, i, null)?.let { alarms.cancel(it); it.cancel() }
        }
        // PendingIntent 可跨进程存活，不能用进程内的 accountEpoch 作为其凭证。
        val token = prefs.getString(ACCOUNT_TOKEN, null) ?: UUID.randomUUID().toString()
        items.forEachIndexed { i, item ->
            Reminders.schedule(app, item.atMs, REQUEST_OFFSET + i, pending(app, i, item, token)!!, useClock)
        }
        prefs.edit()
            .putString(ACCOUNT_TOKEN, token)
            .putInt("count", items.size)
            .putString("sig", signature)
            .putLong("min_at", items.firstOrNull()?.atMs ?: 0L)
            .apply()
        Diag.i("exam reminders scheduled=${items.size} alarmClock=$useClock")
    }

    fun clear(context: Context) {
        val app = context.applicationContext
        val alarms = app.getSystemService(AlarmManager::class.java)
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val previous = prefs.getInt("count", 0)
        for (i in 0 until previous) {
            pending(app, i, null)?.let { alarms.cancel(it); it.cancel() }
        }
        prefs.edit().clear().apply()
        val notifications = app.getSystemService(NotificationManager::class.java)
        notifications.activeNotifications.filter { it.notification.channelId == CHANNEL }.forEach {
            notifications.cancel(it.tag, it.id)
        }
        if (LiveUpdates.showingExam(app)) LiveUpdates.cancel(app)
    }

    internal fun isCurrentAlarm(context: Context, intent: Intent): Boolean {
        // debug 页直接构造测试广播，不依赖已登录课表。
        if (BuildConfig.DEBUG && !intent.hasExtra(ACCOUNT_TOKEN)) return true
        val token = intent.getStringExtra(ACCOUNT_TOKEN) ?: return false
        return token == context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(ACCOUNT_TOKEN, null)
    }

    internal fun shouldDeliver(kind: Kind, atMs: Long, examStartMs: Long, nowMs: Long, eveEnabled: Boolean): Boolean =
        (kind != Kind.EVE || eveEnabled) && atMs > 0L && nowMs - atMs in 0L..(15 * 60_000L) && nowMs < examStartMs

    private fun pending(context: Context, index: Int, item: AlarmItem?, token: String? = null): PendingIntent? {
        val intent = Intent(context, ExamReminderReceiver::class.java).setAction(ACTION)
        if (item != null) {
            intent.putExtra(ACCOUNT_TOKEN, token)
                .putExtra("kind", item.kind.name)
                .putExtra("at", item.atMs)
                .putExtra("title", item.title)
                .putExtra("text", item.text)
                .putExtra("date", item.date)
                .putExtra("start", item.start)
                .putExtra("end", item.end)
                .putExtra("course", item.course)
                .putExtra("room", item.room)
                .putExtra("exam_start_ms", item.examStartMs)
        }
        val flags = PendingIntent.FLAG_IMMUTABLE or
            if (item == null) PendingIntent.FLAG_NO_CREATE else PendingIntent.FLAG_UPDATE_CURRENT
        return PendingIntent.getBroadcast(context, REQUEST_OFFSET + index, intent, flags)
    }
}

class ExamReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ExamReminders.ACTION) return
        if (!Reminders.canNotify(context)) return
        val repo = Repository(context)
        repo.ifAccountCurrent(repo.accountEpoch) {
            if (repo.examReminderEnabled && ExamReminders.isCurrentAlarm(context, intent)) {
                deliver(context, intent, repo)
            }
        }
    }

    private fun deliver(context: Context, intent: Intent, repo: Repository) {
        val atMs = intent.getLongExtra("at", 0L)
        val nowMs = System.currentTimeMillis()
        val kind = runCatching {
            ExamReminders.Kind.valueOf(intent.getStringExtra("kind").orEmpty())
        }.getOrNull() ?: return
        val examStartMs = intent.getLongExtra("exam_start_ms", 0L)
        if (!ExamReminders.shouldDeliver(kind, atMs, examStartMs, nowMs, repo.examEveReminderEnabled)) return

        val title = intent.getStringExtra("title").orEmpty()
        val text = intent.getStringExtra("text").orEmpty()
        val date = intent.getStringExtra("date").orEmpty()
        val start = intent.getStringExtra("start").orEmpty()
        val end = intent.getStringExtra("end").orEmpty()
        val course = intent.getStringExtra("course").orEmpty()
        val room = intent.getStringExtra("room").orEmpty()

        var silenceAlert = false
        if (kind == ExamReminders.Kind.BEFORE && repo.liveUpdateEnabled) {
            val liveItem = Reminders.Item(
                atMs = atMs,
                title = title,
                text = text,
                date = date,
                start = start,
                end = end,
                name = "考试：$course",
                room = room,
            )
            // 考前灵动显示强制在开考时刻（AT_CLASS_START）自动收起，绝不留在考场内。
            val examLiveConfig = LiveConfig.from(repo).copy(dismissMode = LiveDismissMode.AT_CLASS_START)
            val liveShown = runCatching { LiveUpdates.post(context, liveItem, examLiveConfig) }.getOrDefault(false)
            silenceAlert = liveShown && LiveUpdates.replacesAlert(context)
        }

        ExamReminders.ensureChannel(context)
        val openIntent = Intent(context, MainActivity::class.java)
            .setAction(ExamReminders.ACTION)
            .putExtra(MainActivity.EXTRA_VIEW, MainActivity.VIEW_ACADEMIC_EXAMS)
        val open = PendingIntent.getActivity(
            context,
            (atMs / 60_000L).toInt(),
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(context, ExamReminders.CHANNEL)
            .setSmallIcon(R.drawable.ic_notify_calendar)
            .setLargeIcon(Reminders.appIconBitmap(context))
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(open)
            .setAutoCancel(true)
            .apply {
                setTimeoutAfter(examStartMs - nowMs)
                if (silenceAlert) {
                    setSilent(true)
                } else {
                    setVibrate(Reminders.VIBRATION_PATTERN)
                }
            }
        try {
            NotificationManagerCompat.from(context).notify(ExamReminders.CHANNEL, (atMs / 60_000L).toInt(), builder.build())
            Diag.i("exam reminder posted kind=${kind.name}")
        } catch (_: SecurityException) {
            Diag.w("exam reminder failed: security")
        }
    }
}
