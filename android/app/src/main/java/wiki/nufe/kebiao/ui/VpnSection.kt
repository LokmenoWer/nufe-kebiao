package wiki.nufe.kebiao.ui

import android.widget.Toast
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.data.LocalVpnManager
import wiki.nufe.kebiao.data.LocalVpnService
import wiki.nufe.kebiao.data.LocalVpnStore
import wiki.nufe.kebiao.data.VpnClient

/**
 * 账号与设置里的学校 VPN：登录、短信验证、启停与退出。
 * 密码只用于本次登录，随后立刻被服务器用掉；本机不保存。
 */
@Composable
internal fun VpnSection(hosted: Boolean) {
    val context = LocalContext.current
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    var status by remember { mutableStateOf<VpnClient.Status?>(null) }
    var loading by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var showLogin by remember { mutableStateOf(false) }
    var password by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var flowId by remember { mutableStateOf<String?>(null) }
    var phone by remember { mutableStateOf("") }
    var confirmLeave by remember { mutableStateOf(false) }
    var version by remember { mutableIntStateOf(0) }
    var sourceUrl by remember { mutableStateOf("") }
    var target by remember { mutableStateOf("mihomo") }
    var localConfig by remember { mutableStateOf(LocalVpnStore.load(context)) }
    val clipboard = LocalClipboardManager.current
    val divider = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f)

    LaunchedEffect(hosted, version) {
        if (!hosted) {
            status = null
            loading = false
            return@LaunchedEffect
        }
        loading = true
        val result = withContext(Dispatchers.IO) { runCatching { VpnClient.status(context) } }
        result.onSuccess { status = it }.onFailure { error = it.message }
        loading = false
    }

    fun resetFlow() {
        error = null
        flowId = null
        phone = ""
        code = ""
        password = ""
        showLogin = false
    }

    fun login() {
        if (busy != null || password.isBlank()) return
        busy = "login"
        error = null
        val secret = password
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { VpnClient.login(context, secret) } }
            busy = null
            result.onSuccess { reply ->
                password = ""
                if (reply.needsSms) {
                    flowId = reply.flowId
                    phone = reply.phone
                    reply.notice?.let { error = it }
                } else {
                    status = reply.status
                    resetFlow()
                }
            }.onFailure { error = it.message ?: "登录失败" }
        }
    }

    fun verify() {
        val flow = flowId ?: return
        if (busy != null || code.length < 4) return
        busy = "sms"
        error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { VpnClient.verifySms(context, flow, code.trim()) } }
            busy = null
            result.onSuccess {
                status = it
                resetFlow()
            }.onFailure { error = it.message ?: "验证失败" }
        }
    }

    fun resend() {
        val flow = flowId ?: return
        if (busy != null) return
        busy = "resend"
        error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { VpnClient.sendSms(context, flow) } }
            busy = null
            result.onSuccess {
                Toast.makeText(context, it, Toast.LENGTH_SHORT).show()
            }.onFailure { error = it.message ?: "发送失败" }
        }
    }

    fun toggle(enabled: Boolean) {
        if (busy != null) return
        busy = "toggle"
        error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { VpnClient.setEnabled(context, enabled) } }
            busy = null
            result.onSuccess { status = it }.onFailure { error = it.message ?: "切换失败" }
        }
    }

    fun leave() {
        if (busy != null) return
        busy = "leave"
        error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { VpnClient.disconnect(context) } }
            busy = null
            result.onSuccess {
                status = it
                resetFlow()
            }.onFailure { error = it.message ?: "退出失败" }
        }
    }

    fun startLocal() {
        if (busy != null || sourceUrl.isBlank()) return
        busy = "local"
        error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val created = VpnClient.createLocal(context, sourceUrl.trim(), target)
                    LocalVpnManager.pairAndStart(context, created.getString("pair_code"))
                }
            }
            busy = null
            result.onSuccess {
                localConfig = it
                Toast.makeText(context, "本机校园 VPN 已启动", Toast.LENGTH_SHORT).show()
            }.onFailure { error = it.message ?: "本机 VPN 启动失败" }
        }
    }

    fun stopLocal() {
        val config = localConfig ?: return
        if (busy != null) return
        busy = "local-stop"
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { VpnClient.removeLocal(context, config.deviceId) }
                LocalVpnService.stop(context)
                LocalVpnStore.clear(context)
            }
            localConfig = null
            busy = null
        }
    }

    SectionCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("学校 VPN", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.width(6.dp))
            val state = status
            Tag(
                when {
                    !hosted -> "未启用"
                    loading && state == null -> "读取中"
                    state == null -> "读取失败"
                    !state.loggedIn -> "未登录"
                    state.enabled -> "已启用"
                    else -> "已登录 · 当前直连"
                },
                when {
                    !hosted || state == null -> MaterialTheme.colorScheme.onSurfaceVariant
                    state.enabled -> SuccessGreen
                    state.loggedIn -> MaterialTheme.colorScheme.primary
                    else -> WarmOrange
                },
            )
        }
        Spacer(Modifier.height(4.dp))
        Hint(
            when {
                !hosted -> "学校 VPN 由本站服务器建立，请先在「互助与同步」开启服务器托管。"
                status?.enabled == true -> "日常刷新与抢课均通过你的学校 VPN 隧道访问教务系统。"
                status?.loggedIn == true -> "VPN 会话已保存，但目前使用校园网直连；需要内网访问时可重新启用。"
                status != null -> "学校限制内网访问或需要 VPN 选课时，请先登录。登录后可随时暂停，恢复直连。"
                error != null -> "VPN 状态读取失败，请稍后重试。"
                else -> "正在读取服务器上的 VPN 状态…"
            },
        )

        if (hosted) {
            status?.let { state ->
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(color = divider)
                Spacer(Modifier.height(10.dp))
                DetailRow("VPN 账号", state.studentId.ifEmpty { "当前学号" })
                state.updatedAt?.let { DetailRow("最近登录", vpnTime(it)) }

                Spacer(Modifier.height(8.dp))
                if (state.loggedIn) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("使用 VPN 通道", fontSize = 14.sp)
                            Hint("启用后刷新与抢课走 VPN，关闭则切回校园网直连。")
                        }
                        Spacer(Modifier.width(8.dp))
                        Switch(
                            checked = state.enabled,
                            enabled = busy == null,
                            onCheckedChange = {
                                view.performHapticFeedback(android.view.HapticFeedbackConstants.VIRTUAL_KEY)
                                toggle(it)
                            },
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    HorizontalDivider(color = divider)
                    Spacer(Modifier.height(10.dp))
                    Text("本机智能订阅", fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    Hint("校园 VPN 和你的代理都在手机本机运行，网站不中继业务流量。")
                    localConfig?.let { config ->
                        DetailRow("本机 SOCKS5", "127.0.0.1:${config.socksPort}")
                        LocalVpnStore.error(context).takeIf { it.isNotEmpty() }?.let { Hint(it) }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Button(onClick = { clipboard.setText(AnnotatedString(config.subscriptionUrl)) },
                                modifier = Modifier.weight(1f)) { Text("复制智能订阅") }
                            Spacer(Modifier.width(8.dp))
                            TextButton(onClick = ::stopLocal, enabled = busy == null) { Text("停用") }
                        }
                    } ?: run {
                        Spacer(Modifier.height(8.dp))
                        OutlinedTextField(
                            value = sourceUrl, onValueChange = { sourceUrl = it },
                            modifier = Modifier.fillMaxWidth(), singleLine = true,
                            label = { Text("原代理订阅链接") }, shape = RoundedCornerShape(16.dp),
                        )
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            listOf("mihomo", "clash", "sing-box").forEach { item ->
                                TextButton(onClick = { target = item }) {
                                    Text((if (target == item) "✓ " else "") + item, fontSize = 12.sp)
                                }
                            }
                        }
                        Button(
                            onClick = ::startLocal, enabled = sourceUrl.isNotBlank() && busy == null,
                            modifier = Modifier.fillMaxWidth().height(46.dp), shape = RoundedCornerShape(16.dp),
                        ) { Text(if (busy == "local") "正在生成并配对…" else "生成并启动本机 VPN") }
                    }
                    TextButton(
                        onClick = { confirmLeave = true },
                        enabled = busy == null,
                    ) {
                        Text("退出并删除会话", color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
                    }
                } else if (!showLogin) {
                    Button(
                        onClick = { showLogin = true; error = null },
                        modifier = Modifier.fillMaxWidth().height(46.dp),
                        shape = RoundedCornerShape(16.dp),
                    ) { Text("登录学校 VPN") }
                } else if (flowId == null) {
                    Text("统一身份认证密码", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    Spacer(Modifier.height(6.dp))
                    OutlinedTextField(
                        value = password,
                        onValueChange = { password = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("密码") },
                        visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                        shape = RoundedCornerShape(16.dp),
                    )
                    Spacer(Modifier.height(6.dp))
                    Hint("密码只用于本次登录，不会保存；学校要求短信验证时会在下方继续。")
                    Spacer(Modifier.height(10.dp))
                    Button(
                        onClick = ::login,
                        enabled = password.isNotBlank() && busy == null,
                        modifier = Modifier.fillMaxWidth().height(46.dp),
                        shape = RoundedCornerShape(16.dp),
                    ) { Text(if (busy == "login") "正在登录…" else "登录并启用") }
                    TextButton(onClick = ::resetFlow, enabled = busy == null) { Text("取消", fontSize = 13.sp) }
                } else {
                    Text("短信验证", fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    Spacer(Modifier.height(4.dp))
                    Hint("验证码已发送至 ${phone.ifEmpty { "学校绑定的手机" }}。")
                    Spacer(Modifier.height(8.dp))
                    OutlinedTextField(
                        value = code,
                        onValueChange = { code = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("短信验证码") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        shape = RoundedCornerShape(16.dp),
                    )
                    Spacer(Modifier.height(10.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Button(
                            onClick = ::verify,
                            enabled = code.length >= 4 && busy == null,
                            modifier = Modifier.weight(1f).height(46.dp),
                            shape = RoundedCornerShape(16.dp),
                        ) { Text(if (busy == "sms") "正在验证…" else "验证并启用") }
                        Spacer(Modifier.width(8.dp))
                        TextButton(onClick = ::resend, enabled = busy == null) { Text("重新发送", fontSize = 13.sp) }
                    }
                    TextButton(onClick = ::resetFlow, enabled = busy == null) { Text("取消", fontSize = 13.sp) }
                }
            }
        }

        if (hosted && status == null && !loading) {
            Spacer(Modifier.height(4.dp))
            TextButton(onClick = { version++ }) { Text("重新读取", fontSize = 13.sp) }
        }
        error?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
        }
    }

    if (confirmLeave) {
        AlertDialog(
            onDismissRequest = { confirmLeave = false },
            title = { Text("退出学校 VPN？") },
            text = {
                Text("将清空服务器上保存的 VPN 会话并停止隧道；日常刷新会切回校园网直连。", fontSize = 13.sp)
            },
            confirmButton = {
                TextButton(
                    enabled = busy == null,
                    onClick = { confirmLeave = false; leave() },
                ) { Text("退出", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmLeave = false }) { Text("保留") } },
        )
    }
}

@Composable
private fun DetailRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        Text(value, fontSize = 12.sp, fontWeight = FontWeight.Medium)
    }
}

private fun vpnTime(epochSeconds: Double): String =
    SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA).format(Date((epochSeconds * 1000).toLong()))
