package wiki.nufe.kebiao.data

import android.content.Context
import java.io.IOException
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import wiki.nufe.kebiao.assist.Community
import wiki.nufe.kebiao.data.Hosting.signed

/**
 * 学校官方 EasyConnect VPN 的账号设置。登录、短信验证与隧道都跑在本站服务器上，
 * 手机只负责把密码和验证码通过已绑定的设备签名送过去，密码不落本机。
 */
object VpnClient {
    class VpnRejected(message: String) : IOException(message)

    data class Status(
        val enabled: Boolean,
        val loggedIn: Boolean,
        val studentId: String,
        val updatedAt: Double?,
        val officialUrl: String,
    ) {
        val active: Boolean get() = enabled && loggedIn

        companion object {
            fun parse(raw: JSONObject) = Status(
                enabled = raw.optBoolean("enabled"),
                loggedIn = raw.optBoolean("logged_in"),
                studentId = raw.optNonNullString("student_id").orEmpty(),
                updatedAt = (raw.opt("updated_at") as? Number)?.toDouble(),
                officialUrl = raw.optNonNullString("official_url") ?: "https://vpn.nufe.edu.cn/portal",
            )
        }
    }

    data class LoginReply(val status: Status?, val flowId: String?, val phone: String, val notice: String?) {
        val needsSms: Boolean get() = flowId != null
    }

    fun status(context: Context): Status = Status.parse(request(context, "/mobile/me/vpn", "GET"))

    fun login(context: Context, password: String): LoginReply =
        parseLoginReply(request(context, "/mobile/me/vpn/login", "POST", JSONObject().put("password", password)))

    internal fun parseLoginReply(reply: JSONObject): LoginReply {
        if (reply.optString("need") != "sms") {
            return LoginReply(Status.parse(reply), null, "", null)
        }
        return LoginReply(
            status = null,
            flowId = reply.optNonNullString("flow_id"),
            phone = reply.optNonNullString("phone").orEmpty(),
            notice = reply.optNonNullString("error"),
        )
    }

    fun sendSms(context: Context, flowId: String): String =
        request(context, "/mobile/me/vpn/sms/send", "POST", JSONObject().put("flow_id", flowId))
            .optString("message", "验证码已发送")

    fun verifySms(context: Context, flowId: String, code: String): Status = Status.parse(
        request(context, "/mobile/me/vpn/sms/verify", "POST",
            JSONObject().put("flow_id", flowId).put("code", code)),
    )

    fun setEnabled(context: Context, enabled: Boolean): Status = Status.parse(
        request(context, "/mobile/me/vpn/preference", "POST", JSONObject().put("enabled", enabled)),
    )

    fun localStatus(context: Context): JSONObject = request(context, "/mobile/me/vpn/local", "GET")

    fun createLocal(context: Context, sourceUrl: String, target: String): JSONObject = request(
        context, "/mobile/me/vpn/local", "POST",
        JSONObject().put("source_url", sourceUrl).put("target", target),
    )

    fun removeLocal(context: Context, deviceId: String) {
        request(context, "/mobile/me/vpn/local/$deviceId/remove", "POST")
    }

    fun disconnect(context: Context): Status {
        val reply = request(context, "/mobile/me/vpn/disconnect", "POST")
        return Status.parse(reply.getJSONObject("webvpn"))
    }

    private fun request(context: Context, path: String, method: String, body: JSONObject? = null): JSONObject {
        val app = context.applicationContext
        if (!Hosting.active(app)) throw VpnRejected("请先在「互助与同步」开启服务器托管")
        val payload = body?.toString()?.toByteArray() ?: ByteArray(0)
        val builder = Request.Builder().url("${Community.site(app)}$path")
        when (method) {
            "GET" -> builder.get()
            "POST" -> builder.post(payload.toRequestBody(if (body != null) Community.JSON else null))
            else -> throw IllegalArgumentException("Unsupported method")
        }
        Community.http.newCall(signed(app, builder).build()).execute().use { response ->
            val reply = runCatching { JSONObject(response.body?.string().orEmpty()) }.getOrDefault(JSONObject())
            if (!response.isSuccessful) {
                throw VpnRejected(reply.optString("detail").ifEmpty { "VPN 请求失败（${response.code}）" })
            }
            return reply
        }
    }
}

private fun JSONObject.optNonNullString(key: String): String? =
    if (isNull(key)) null else optString(key).ifEmpty { null }
