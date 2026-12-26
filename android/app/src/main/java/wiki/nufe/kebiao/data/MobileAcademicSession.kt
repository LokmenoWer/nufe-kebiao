package wiki.nufe.kebiao.data

import android.os.SystemClock
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** 仅驻留内存。UI 只观察到期时间，不接触令牌。 */
internal class MobileAcademicSession(private val now: () -> Long = SystemClock::elapsedRealtime) {
    private val deadline = MutableStateFlow<Long?>(null)
    val expiresAt = deadline.asStateFlow()
    private var studentCode: String? = null
    private var token: String? = null

    @Synchronized
    fun set(code: String, value: String) {
        studentCode = code
        token = value
        deadline.value = now() + 30 * 60_000L
    }

    @Synchronized
    fun hasToken(code: String): Boolean {
        expireIfNeeded()
        return studentCode == code && token != null
    }

    @Synchronized
    fun tokenFor(code: String): String {
        expireIfNeeded()
        if (studentCode != code) throw SchoolSessionExpired()
        return token ?: throw SchoolSessionExpired()
    }

    @Synchronized
    fun expireIfNeeded() {
        if (now() >= (deadline.value ?: return)) clear()
    }

    @Synchronized
    fun clear(expectedToken: String? = null) {
        if (expectedToken != null && token != expectedToken) return
        token = null
        studentCode = null
        deadline.value = null
    }

    companion object {
        val current = MobileAcademicSession()
    }
}
