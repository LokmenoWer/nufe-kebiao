package wiki.nufe.kebiao.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeDown
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class PullRefreshTest {
    @get:Rule val compose = createComposeRule()

    @Test fun shortPageSupportsGestureAndAccessibilityWithoutLosingContent() {
        var requests = 0
        val busy = mutableStateOf(false)
        compose.setContent {
            KebiaoTheme {
                AppPullToRefreshBox(
                    isRefreshing = busy.value,
                    onRefresh = { busy.value = true; requests++ },
                    modifier = Modifier.fillMaxSize().testTag("refresh"),
                ) {
                    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) { Text("原内容") }
                }
            }
        }
        val node = compose.onNodeWithTag("refresh")
        node.performTouchInput { swipeDown() }
        compose.runOnIdle { assertEquals(1, requests) }
        compose.onNodeWithText("原内容").assertExists()
        compose.runOnIdle { busy.value = false }
        val action = node.fetchSemanticsNode().config[SemanticsActions.CustomActions].single { it.label == "刷新" }
        compose.runOnIdle { assertTrue(action.action()) }
        compose.runOnIdle { assertEquals(2, requests) }
        compose.onNodeWithText("原内容").assertExists()
    }
}
