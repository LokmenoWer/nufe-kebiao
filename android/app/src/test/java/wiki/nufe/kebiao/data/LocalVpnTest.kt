package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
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

    @Test
    fun heartbeatKeepsInactiveReasonAndDistinguishesDeletedDevice() {
        val revoked = LocalVpnApi.parseHeartbeat(JSONObject().put("active", false).put("reason", "设备已撤销"))
        assertFalse(revoked.active)
        assertTrue(revoked.deviceRevoked)
        assertEquals("设备已撤销", revoked.reason)

        val paused = LocalVpnApi.parseHeartbeat(JSONObject().put("active", false).put("reason", "本站已撤销本机模式"))
        assertFalse(paused.deviceRevoked)
        assertEquals("本站已撤销本机模式", paused.reason)

        val active = LocalVpnApi.parseHeartbeat(JSONObject().put("active", true))
        assertTrue(active.active)
        assertEquals("", active.reason)
    }
}
