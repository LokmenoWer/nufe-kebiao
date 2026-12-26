package wiki.nufe.kebiao.ui

import android.os.SystemClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import kotlinx.coroutines.delay
import wiki.nufe.kebiao.data.MobileAcademicSession

@Composable
internal fun ObserveMobileAcademicSession(needsLogin: Boolean) {
    val session = MobileAcademicSession.current
    val deadline by session.expiresAt.collectAsState()
    LaunchedEffect(needsLogin, deadline) {
        if (needsLogin) {
            session.clear()
        } else {
            val end = deadline ?: return@LaunchedEffect
            delay((end - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
            session.expireIfNeeded()
        }
    }
}
