package wiki.nufe.kebiao.data

import android.content.Context
import android.util.Base64
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import wiki.nufe.kebiao.assist.Community

/** 本机连接器配对信息；学校 VPN 密码从不进入 Android。 */
data class LocalVpnConfig(
    val deviceToken: String,
    val deviceId: String,
    val twfid: String,
    val server: String,
    val serverPort: Int,
    val keepAliveUrl: String,
    val socksPort: Int,
    val socksUsername: String,
    val socksPassword: String,
    val subscriptionUrl: String,
    val heartbeatUrl: String,
) {
    fun json() = JSONObject()
        .put("device_token", deviceToken).put("device_id", deviceId).put("twfid", twfid)
        .put("server", server).put("port", serverPort).put("keep_alive_url", keepAliveUrl)
        .put("socks_port", socksPort).put("socks_username", socksUsername).put("socks_password", socksPassword)
        .put("subscription_url", subscriptionUrl).put("heartbeat_url", heartbeatUrl)

    companion object {
        fun parse(raw: JSONObject) = LocalVpnConfig(
            deviceToken = raw.getString("device_token"), deviceId = raw.getString("device_id"),
            twfid = raw.getString("twfid"), server = raw.getString("server"), serverPort = raw.getInt("port"),
            keepAliveUrl = raw.getString("keep_alive_url"), socksPort = raw.getInt("socks_port"),
            socksUsername = raw.getString("socks_username"), socksPassword = raw.getString("socks_password"),
            subscriptionUrl = raw.getString("subscription_url"), heartbeatUrl = raw.getString("heartbeat_url"),
        )
    }
}

data class LocalVpnHeartbeat(val active: Boolean, val reason: String = "") {
    val deviceRevoked: Boolean get() = !active && reason == "设备已撤销"
}

object LocalVpnStore {
    private const val PREFS = "local_vpn"
    private const val CONFIG = "config"
    private const val ERROR = "last_error"
    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun save(context: Context, config: LocalVpnConfig) {
        val encrypted = DeviceKeys.encrypt(config.json().toString().toByteArray(), "local_vpn_config_v1")
        prefs(context).edit().putString(CONFIG, Base64.encodeToString(encrypted, Base64.NO_WRAP)).remove(ERROR).commit()
    }

    fun load(context: Context): LocalVpnConfig? = runCatching {
        val encoded = prefs(context).getString(CONFIG, null) ?: return null
        val encrypted = Base64.decode(encoded, Base64.NO_WRAP)
        val plain = DeviceKeys.decrypt(encrypted, "local_vpn_config_v1").toString(Charsets.UTF_8)
        LocalVpnConfig.parse(JSONObject(plain))
    }.getOrNull()

    fun error(context: Context): String = prefs(context).getString(ERROR, "").orEmpty()
    fun rememberError(context: Context, message: String) { prefs(context).edit().putString(ERROR, message.take(160)).apply() }

    /** 撤销后允许重新配对，但保留原因供设置页和冷启动后的界面展示。 */
    fun invalidate(context: Context, message: String) {
        prefs(context).edit().remove(CONFIG).putString(ERROR, message.take(160)).commit()
    }

    fun clear(context: Context) { prefs(context).edit().clear().apply() }
}

object LocalVpnApi {
    fun pair(context: Context, code: String): LocalVpnConfig {
        val reply = request(context, "${Community.site(context)}/local-vpn/pair",
            JSONObject().put("code", code).put("platform", "android"))
        return LocalVpnConfig.parse(reply)
    }

    /** active=false 表示网站撤销了本机模式；网络失败抛出异常并保留下次重试。 */
    fun heartbeat(context: Context, config: LocalVpnConfig, error: String = ""): LocalVpnHeartbeat {
        val addresses = runCatching {
            InetAddress.getAllByName(config.server).mapNotNull { it.hostAddress }.filter { it.contains('.') }.take(8)
        }.getOrDefault(emptyList())
        val body = JSONObject().put("port", config.socksPort).put("error", error)
            .put("server_ips", org.json.JSONArray(addresses))
        return parseHeartbeat(request(context, config.heartbeatUrl, body, config.deviceToken))
    }

    internal fun parseHeartbeat(reply: JSONObject) = LocalVpnHeartbeat(
        active = reply.optBoolean("active"),
        reason = if (reply.isNull("reason")) "" else reply.optString("reason").trim(),
    )

    private fun request(context: Context, url: String, body: JSONObject, bearer: String? = null): JSONObject {
        val builder = Request.Builder().url(url).post(body.toString().toRequestBody(Community.JSON))
        bearer?.let { builder.header("Authorization", "Bearer $it") }
        Community.http.newCall(builder.build()).execute().use { response ->
            val raw = response.body?.string().orEmpty()
            val reply = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
            if (!response.isSuccessful) {
                throw IOException(reply.optString("detail").ifEmpty { "本机 VPN 请求失败（${response.code}）" })
            }
            return reply
        }
    }
}

object LocalVpnManager {
    fun pairAndStart(context: Context, code: String): LocalVpnConfig {
        val app = context.applicationContext
        val config = LocalVpnApi.pair(app, code)
        LocalVpnStore.save(app, config)
        LocalVpnService.start(app)
        return config
    }

    fun availablePort(config: LocalVpnConfig): Int {
        fun bind(port: Int): ServerSocket = ServerSocket().apply {
            reuseAddress = false
            bind(java.net.InetSocketAddress(InetAddress.getByName("127.0.0.1"), port))
        }
        runCatching { bind(config.socksPort).close() }.getOrNull()?.let { return config.socksPort }
        return runCatching { bind(0).use { it.localPort } }.getOrDefault(config.socksPort)
    }
}

/** 反射隔离 gomobile 产物：未打包 AAR 时其余 App 功能仍能编译和运行。 */
internal object AndroidProxyBridge {
    fun start(config: LocalVpnConfig): String {
        val type = Class.forName("mobile.Mobile")
        // gomobile 将 Go 的 int 映射到 Java long，反射查找必须匹配准确的参数类型。
        val method = type.getMethod(
            "startProxy", String::class.java, java.lang.Long.TYPE, String::class.java, String::class.java,
            String::class.java, String::class.java, String::class.java,
        )
        return method.invoke(null, config.server, config.serverPort.toLong(), config.twfid, config.keepAliveUrl,
            "127.0.0.1:${config.socksPort}", config.socksUsername, config.socksPassword) as String
    }

    fun stop() {
        runCatching { Class.forName("mobile.Mobile").getMethod("stopProxy").invoke(null) }
    }
}
