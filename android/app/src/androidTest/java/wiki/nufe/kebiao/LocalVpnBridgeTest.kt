package wiki.nufe.kebiao

import android.os.Build
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test
import wiki.nufe.kebiao.data.AndroidProxyBridge
import wiki.nufe.kebiao.data.LocalVpnConfig

class LocalVpnBridgeTest {
    @Test fun nativeMethodCanBeInvokedWithoutRealCredentials() {
        // 无可选 AAR 的开发构建仍应可以运行其他测试。
        assumeTrue("arm64-v8a" in Build.SUPPORTED_ABIS)
        val packaged = try {
            Class.forName("mobile.Mobile", false, javaClass.classLoader)
            true
        } catch (_: ClassNotFoundException) {
            false
        }
        assumeTrue(packaged)
        // 仅连接模拟器自身不可连接的 0 端口，验证完整 JNI 调用及错误回传。
        val fixture = LocalVpnConfig(
            deviceToken = "", deviceId = "", twfid = "synthetic",
            server = "127.0.0.1", serverPort = 0, keepAliveUrl = "",
            socksPort = 0, socksUsername = "", socksPassword = "",
            subscriptionUrl = "", heartbeatUrl = "",
        )
        assertEquals("学校 VPN 登录态已失效，请重新登录并配对", AndroidProxyBridge.start(fixture))
    }
}
