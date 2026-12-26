package wiki.nufe.kebiao.ui

import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.CourseSelectionClient.Overview
import wiki.nufe.kebiao.data.SelectionCatalog
import wiki.nufe.kebiao.data.SelectionCatalogCache
import wiki.nufe.kebiao.data.SelectionLesson
import wiki.nufe.kebiao.data.SelectionPlan
import wiki.nufe.kebiao.data.SelectionTurn

class CourseSelectionScreenTest {
    @get:Rule val compose = createComposeRule()

    private val turn = SelectionTurn(7, 41, "测试批次", 0.0, 0.0, "", emptyList(), 1)
    private val lessons = listOf(
        SelectionLesson.parse(JSONObject("""{"id":1,"name":"篮球","teachers":["王老师"],"time":"星期一"}""")),
        SelectionLesson.parse(JSONObject("""{"id":2,"name":"逻辑学","teachers":["通识网络课11"]}""")),
    )
    private val plan = SelectionPlan.parse(JSONObject("""{"id":8,"turn_id":7,"student_id":41,"status":"scheduled"}"""))
        .copy(lessons = lessons)
    private val cached = Overview(listOf(turn), listOf(plan))
    private val release = CountDownLatch(1)
    private val catalogs = AtomicInteger()
    private var consumed = 0

    @After fun unblock() { release.countDown() }

    private fun open(preview: SelectionCatalog? = null, failCatalog: Boolean = false, refresh: () -> Overview) {
        val target = mutableStateOf<Int?>(turn.id)
        val queries = SelectionScreenQueries(
            hosted = { true },
            cachedOverview = { cached },
            overview = { _, _ ->
                check(release.await(15, TimeUnit.SECONDS))
                refresh()
            },
            cachedLessons = { _, _, _, _, _ -> preview?.let { SelectionCatalogCache.Entry(it, System.currentTimeMillis()) } },
            lessons = { _, _, current, _, _ ->
                catalogs.incrementAndGet()
                if (failCatalog) throw IOException("目录请求失败")
                SelectionCatalog(current, lessons, lessons.size, false)
            },
            vpnStatus = { null },
        )
        compose.setContent {
            KebiaoTheme {
                CourseSelectionScreen(
                    onNeedHosting = {},
                    initialTurnId = target.value,
                    onInitialTurnConsumed = { consumed++; target.value = null },
                    queries = queries,
                )
            }
        }
    }

    private fun awaitText(text: String) {
        compose.waitUntil(5000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
    }

    @Test fun cachedTurnOpensOnceAndUsesRefreshedRacePlan() {
        open { cached.copy(plans = listOf(plan.copy(mode = "race"))) }
        compose.onNodeWithText("测试批次").assertExists()
        compose.onNodeWithText("当前选课批次").assertDoesNotExist()
        compose.onNodeWithText("重新提交").assertDoesNotExist()
        release.countDown()
        awaitText("全部 ▾")
        compose.runOnIdle { assertEquals(1, consumed) }
        assertEquals(1, catalogs.get())
        compose.onNode(hasText("并行抢一门") and isSelected()).assertExists()
        compose.onNodeWithText("按序抢多门").assertDoesNotExist()
        compose.onNodeWithText("重新提交").performClick()
        compose.onNodeWithText("保存“并行抢一门”计划？").assertExists()
        compose.onNodeWithText("返回调整").performClick()
        compose.onNodeWithText("全部 ▾").performClick()
        compose.onNodeWithText("星期一").performClick()
        compose.onNodeWithText("篮球").assertExists()
        compose.onNodeWithText("逻辑学").assertDoesNotExist()
    }

    @Test fun webMonitoringPlanSupersedesCachedChoices() {
        open { cached.copy(plans = listOf(plan.copy(monitorFirst = true))) }
        release.countDown()
        awaitText("请在网页端修改监控计划")
        compose.onNodeWithText("请在网页端修改监控计划").assertIsNotEnabled()
        compose.onNodeWithText("重新提交").assertDoesNotExist()
    }

    @Test fun backingOutDuringRefreshDoesNotReopenTurn() {
        open { cached }
        compose.onNodeWithText("返回").performClick()
        release.countDown()
        awaitText("已设志愿")
        compose.onNodeWithText("当前选课批次").assertExists()
        compose.runOnIdle { assertEquals(1, consumed) }
        assertEquals(0, catalogs.get())
    }

    @Test fun deletedPlanStartsWithEmptyChoicesAndRequiresTwoForRace() {
        open { cached.copy(plans = emptyList()) }
        release.countDown()
        awaitText("全部 ▾")
        compose.onNodeWithText("已选 0 门 · 调整志愿 ›").assertExists()
        compose.onNodeWithText("按序抢多门").assertDoesNotExist()
        compose.onNodeWithText("并行抢一门").performClick()
        compose.onNodeWithText("至少选 2 个志愿").assertIsNotEnabled()
    }

    @Test fun legacyMultiplePlanIsNotSilentlyChangedToSingle() {
        open { cached.copy(plans = listOf(plan.copy(mode = "multiple"))) }
        release.countDown()
        awaitText("全部 ▾")
        compose.onNode(hasText("按序抢多门") and isSelected()).assertExists()
    }

    @Test fun localFallbackOnlyAllowsBrowsing() {
        open { cached.copy(hosted = false, plans = emptyList()) }
        release.countDown()
        awaitText("全部 ▾")
        compose.onNodeWithText("当前为浏览模式").assertExists()
        compose.onNodeWithText("+ 加入").assertDoesNotExist()
        compose.onNodeWithText("重新提交").assertDoesNotExist()
    }

    @Test fun localBrowseReusesRecentDirectoryWithoutGivingEditingAccess() {
        val preview = SelectionCatalog(turn, lessons, lessons.size, false)
        open(preview) { cached.copy(hosted = false, plans = emptyList()) }
        release.countDown()
        awaitText("篮球")
        compose.onNodeWithText("当前为浏览模式").assertExists()
        compose.onNodeWithText("+ 加入").assertDoesNotExist()
        assertEquals(0, catalogs.get())
    }

    @Test fun failedCatalogRefreshLeavesVisiblePreviewReadOnly() {
        val preview = SelectionCatalog(turn, lessons, lessons.size, false)
        open(preview, failCatalog = true) { cached }
        release.countDown()
        awaitText("更新失败，缓存仅供浏览，请下拉刷新")
        compose.onNodeWithText("篮球").assertExists()
        compose.onNodeWithText("重新提交").assertIsNotEnabled()
        compose.onNodeWithText("已选 2 门 · 调整志愿 ›").assertIsNotEnabled()
        compose.onNodeWithText("+ 加入").assertDoesNotExist()
        compose.onNodeWithText("第 1 志愿 ×").assertDoesNotExist()
        assertEquals(1, catalogs.get())
    }

    @Test fun failedRefreshDoesNotEnableCachedPlan() {
        open { throw IOException("总览读取失败") }
        release.countDown()
        awaitText("总览读取失败")
        compose.onNodeWithText("重新提交").assertDoesNotExist()
        compose.onNodeWithText("取消计划").assertDoesNotExist()
        assertEquals(0, catalogs.get())
    }
}
