package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VpnClientTest {
    @Test
    fun parsesLoggedInSnapshot() {
        val status = VpnClient.Status.parse(JSONObject("""
            {"enabled":true,"logged_in":true,"student_id":"2120250000",
             "updated_at":1800000000.0,"official_url":"https://vpn.nufe.edu.cn/portal"}
        """.trimIndent()))
        assertTrue(status.active)
        assertEquals("2120250000", status.studentId)
        assertEquals(1800000000.0, status.updatedAt!!, 0.0)
    }

    @Test
    fun pausedSessionKeepsLoginButIsNotActive() {
        val status = VpnClient.Status.parse(JSONObject("""
            {"enabled":false,"logged_in":true,"student_id":"2120250000","updated_at":null}
        """.trimIndent()))
        assertFalse(status.active)
        assertTrue(status.loggedIn)
        assertNull(status.updatedAt)
        assertEquals("https://vpn.nufe.edu.cn/portal", status.officialUrl)
    }

    @Test
    fun smsChallengeIgnoresJsonNullError() {
        val reply = VpnClient.parseLoginReply(JSONObject("""
            {"need":"sms","flow_id":"flow-1","phone":"138****0000","error":null}
        """.trimIndent()))
        assertTrue(reply.needsSms)
        assertEquals("flow-1", reply.flowId)
        assertEquals("138****0000", reply.phone)
        assertNull(reply.notice)
    }
}
