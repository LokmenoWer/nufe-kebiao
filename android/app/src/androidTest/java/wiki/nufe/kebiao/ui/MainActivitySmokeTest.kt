package wiki.nufe.kebiao.ui

import android.content.Context
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import wiki.nufe.kebiao.BuildConfig
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.SchoolCookieJar

@RunWith(AndroidJUnit4::class)
class MainActivitySmokeTest {
    @get:Rule
    val compose = createEmptyComposeRule()

    private lateinit var scenario: ActivityScenario<MainActivity>

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = Repository(context)
        repo.clearLocalData()
        context.getSharedPreferences("permission_intro", Context.MODE_PRIVATE)
            .edit().putBoolean("seen", true).commit()
        context.getSharedPreferences("kebiao", Context.MODE_PRIVATE)
            .edit().putBoolean("feature_intro_seen", true).commit()

        fun fixture(name: String): String = InstrumentationRegistry.getInstrumentation().context.assets
            .open("timetable/$name").bufferedReader(Charsets.UTF_8).use { it.readText() }

        // 合成课表只用于进入主界面；空 CookieJar 使所有需要学校登录的功能保持锁定。
        runBlocking {
            repo.importPageData(
                fixture("course.html"), fixture("print-data.json"), fixture("detail.json"),
                SchoolCookieJar(), "nufe-kebiao-emulator-test",
            )
        }
        scenario = ActivityScenario.launch(MainActivity::class.java)
        compose.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::scenario.isInitialized) scenario.close()
        Repository(ApplicationProvider.getApplicationContext<Context>()).clearLocalData()
    }

    // performScrollTo 只滚到屏幕边缘，窄屏上按钮仍可能被悬浮底栏遮住。
    private fun scrollMine() {
        compose.waitForIdle()
        compose.onNode(hasScrollAction()).performTouchInput { swipeUp() }
        compose.waitForIdle()
    }

    @Test
    fun mainTabsSettingsBackAboutPrivacyAndFeedback() {
        compose.onNodeWithText("学业").assertIsDisplayed().performClick()
        compose.onNodeWithText("登录学校账号后可读取考试、成绩和更多教务数据。").assertIsDisplayed()

        compose.onNodeWithText("抢课").assertDoesNotExist()
        compose.onNodeWithText("我的").performClick()
        scrollMine()
        compose.onNodeWithText("设置").performScrollTo().assertIsDisplayed().performClick()
        compose.onNodeWithText("首页显示").assertIsDisplayed()
        compose.onNodeWithText("今日节奏表盘").assertIsDisplayed()
        compose.onNodeWithText("课表").assertDoesNotExist()
        compose.onNodeWithText("默认进入功能").performClick()
        compose.onNodeWithText("抢课").assertIsDisplayed().performClick()
        compose.onNodeWithText("抢课").assertIsDisplayed()
        compose.onNodeWithText("默认进入功能").performClick()
        compose.onNodeWithText("总览（默认）").performClick()

        scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        scrollMine()
        compose.onNodeWithText("提交反馈").performScrollTo().assertIsDisplayed()

        compose.onNodeWithText("关于 nufe课表").performScrollTo().performClick()
        compose.onNodeWithText("当前版本").assertExists()
        compose.onNodeWithText(BuildConfig.VERSION_NAME).assertExists()
        compose.onNodeWithText("隐私与数据说明").performScrollTo().performClick()
        compose.onNodeWithText("知道了").performClick()

        scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        scrollMine()
        compose.onNodeWithText("提交反馈").performScrollTo().performClick()
        compose.onNodeWithText("遇到问题或有建议，可以先导出诊断日志，再选择反馈方式。").assertIsDisplayed()
        compose.onNodeWithText("取消").performClick()
        compose.onNodeWithText("关于 nufe课表").performScrollTo().assertIsDisplayed()
    }
}
