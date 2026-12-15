package wiki.nufe.kebiao.sync

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.Payload
import wiki.nufe.kebiao.data.TimetableChange
import wiki.nufe.kebiao.remind.Reminders
import wiki.nufe.kebiao.ui.MainActivity

object ChangeAlert {
    private const val ID = 41_002
    private const val CHANNEL = "timetable_changes_v2"
    private const val LEGACY_CHANNEL = "timetable_changes"
    internal const val PREF_SIGNATURE = "change_alert_signature"

    internal fun signature(changes: List<TimetableChange>): String = changes.map { change ->
        listOf(change.week?.toString().orEmpty(), change.date, change.name, change.kind, change.detail)
            .joinToString("\u001f")
    }.sorted().joinToString("\u001e")

    internal fun shouldNotify(
        changedAt: Long?,
        changes: List<TimetableChange>,
        lastAt: Long,
        lastSignature: String?,
    ): Boolean = changedAt != null && changes.isNotEmpty() && changedAt > lastAt && signature(changes) != lastSignature

    fun update(context: Context, payload: Payload) {
        val prefs = context.getSharedPreferences("kebiao", Context.MODE_PRIVATE)
        if (!shouldNotify(
                payload.changedAt,
                payload.changes,
                prefs.getLong("change_alert_at", 0),
                prefs.getString(PREF_SIGNATURE, null),
            ) || !Reminders.canNotify(context)
        ) return
        val changed = requireNotNull(payload.changedAt)
        val manager = context.getSystemService(NotificationManager::class.java)
        runCatching { manager.deleteNotificationChannel(LEGACY_CHANNEL) }
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "调课通知", NotificationManager.IMPORTANCE_DEFAULT).apply {
                enableVibration(true)
                vibrationPattern = Reminders.VIBRATION_PATTERN
            },
        )
        val target = Intent(context, MainActivity::class.java)
            .putExtra(MainActivity.EXTRA_VIEW, MainActivity.VIEW_CHANGES)
        val open = PendingIntent.getActivity(
            context, ID, target, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val weeks = payload.changes.mapNotNull { it.week }.distinct().sorted()
        val text = if (weeks.isEmpty()) "本机发现课程调整，点击查看详细信息。"
        else "第${weeks.joinToString("、")}周调整了课程，点击查看详细信息。"
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify_calendar)
            .setContentTitle("课表有变化")
            .setContentText(text)
            .setVibrate(Reminders.VIBRATION_PATTERN)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(ID, notification)
            prefs.edit().putLong("change_alert_at", changed)
                .putString(PREF_SIGNATURE, signature(payload.changes)).apply()
        } catch (_: SecurityException) {
        }
    }

    fun clear(context: Context) = NotificationManagerCompat.from(context).cancel(ID)
}
