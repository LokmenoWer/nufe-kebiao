package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class LocalVpnTest {
    @Test
    fun configRoundTripKeepsLocalEndpointAndCredentials() {
        val original = LocalVpnConfig(
            deviceToken = "device-token", deviceId = "device", twfid = "twfid",
            server = "vpn.nufe.edu.cn", serverPort = 443,
            keepAliveUrl = "https://jwxt.nufe.edu.cn/student/login",
            socksPort = 17890, socksUsername = "campus", socksPassword = "socks-secret",
            subscriptionUrl = "https://example.com/proxy-sub/token?target=mihomo",
            heartbeatUrl = "https://example.com/local-vpn/heartbeat",
        )
        val restored = LocalVpnConfig.parse(JSONObject(original.json().toString()))
        assertEquals(original, restored)
    }
}
