package wiki.nufe.kebiao.data

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.Process
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.ui.MainActivity

/** 独立进程运行 gomobile/gVisor，避免上游协议栈退出影响课表主进程。 */
class LocalVpnService : Service() {
    private var scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var stopping = false
    @Volatile private var running = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        enterForeground("正在启动本机校园 VPN")
        if (intent?.action == ACTION_STOP) {
            stopping = true
            stopSelf()
            return START_NOT_STICKY
        }
        if (running) return START_STICKY
        running = true
        val original = LocalVpnStore.load(this) ?: run {
            stopping = true
            stopSelf()
            return START_NOT_STICKY
        }
        val port = LocalVpnManager.availablePort(original)
        val config = original.copy(socksPort = port)
        if (port != original.socksPort) LocalVpnStore.save(this, config)
        scope.launch {
            val error = runCatching { AndroidProxyBridge.start(config) }.getOrElse {
                "本机 VPN 组件不可用，请更新 App 后重试"
            }
            if (error.isNotEmpty()) {
                val heartbeat = runCatching { LocalVpnApi.heartbeat(this@LocalVpnService, config, error) }.getOrNull()
                val message = if (heartbeat?.active == false) inactiveMessage(heartbeat) else error
                if (heartbeat?.active == false) LocalVpnStore.invalidate(this@LocalVpnService, message)
                else LocalVpnStore.rememberError(this@LocalVpnService, message)
                updateNotification(message)
                delay(2_000)
                stopping = true
                stopSelf()
                return@launch
            }
            updateNotification("校园 SOCKS5：127.0.0.1:$port")
            while (isActive && !stopping) {
                // 网络失败时维持现状，下个周期重试；只有服务端明确 inactive 才撤销本机配置。
                val heartbeat = runCatching { LocalVpnApi.heartbeat(this@LocalVpnService, config) }.getOrNull()
                if (heartbeat?.active == false) {
                    val message = inactiveMessage(heartbeat)
                    LocalVpnStore.invalidate(this@LocalVpnService, message)
                    updateNotification(message)
                    stopping = true
                    stopSelf()
                    break
                }
                delay(30_000)
            }
        }
        return START_STICKY
    }

    private fun inactiveMessage(reply: LocalVpnHeartbeat): String = when {
        reply.deviceRevoked -> "设备已撤销，请重新生成并配对"
        reply.reason.isNotEmpty() -> reply.reason
        else -> "本站已撤销本机模式，请重新配对"
    }

    private fun enterForeground(text: String) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "本机校园 VPN", NotificationManager.IMPORTANCE_LOW))
        val notification = notification(text)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(ID, notification)
        }
    }

    private fun updateNotification(text: String) {
        getSystemService(NotificationManager::class.java)?.notify(ID, notification(text))
    }

    private fun notification(text: String): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_notify_calendar)
            .setContentTitle("本机校园 VPN").setContentText(text).setOngoing(true).setOnlyAlertOnce(true)
            .setContentIntent(open).build()
    }

    override fun onDestroy() {
        stopping = true
        running = false
        scope.cancel()
        AndroidProxyBridge.stop()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
        // gomobile 的全局 hook 只支持一次完整生命周期；独立进程退出后下次启动才是干净状态。
        Process.killProcess(Process.myPid())
    }

    companion object {
        private const val CHANNEL = "local_campus_vpn"
        private const val ID = 4101
        const val ACTION_STOP = "wiki.nufe.kebiao.localvpn.STOP"

        fun start(context: Context) {
            val intent = Intent(context, LocalVpnService::class.java)
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            context.startService(Intent(context, LocalVpnService::class.java).setAction(ACTION_STOP))
        }
    }
}
