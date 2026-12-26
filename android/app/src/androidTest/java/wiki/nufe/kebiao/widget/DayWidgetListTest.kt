package wiki.nufe.kebiao.widget

import android.appwidget.AppWidgetHostView
import android.content.Context
import android.graphics.Rect
import android.view.View
import android.widget.ListView
import android.widget.TextView
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.core.view.allViews
import androidx.glance.GlanceTheme
import androidx.glance.appwidget.ExperimentalGlanceRemoteViewsApi
import androidx.glance.appwidget.GlanceRemoteViews
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import wiki.nufe.kebiao.data.Cancelled
import wiki.nufe.kebiao.data.Exam
import wiki.nufe.kebiao.data.Now
import wiki.nufe.kebiao.data.Payload
import wiki.nufe.kebiao.data.Snapshot
import wiki.nufe.kebiao.data.WidgetListStyle
import wiki.nufe.kebiao.data.lessonMs

@RunWith(AndroidJUnit4::class)
class DayWidgetListTest {
    private val weekend = Payload.parse("""
        {
          "today": {"date":"2026-12-26","weekday":6,"week":16},
          "tomorrow": {"date":"2026-12-27","weekday":7,"week":16},
          "upcoming": {"date":"2026-12-28","weekday":1,"week":17,"lessons":[
            {"name":"概率论","start":"08:20","end":"09:45","room":"Z2-101","color":"#9c36b5"},
            {"name":"大学英语","start":"10:00","end":"11:35","room":"Z2-102","color":"#2f9e44"},
            {"name":"宏观经济学","start":"13:30","end":"14:55","room":"Z2-103","color":"#1971c2"},
            {"name":"线性代数","start":"15:10","end":"16:35","room":"Z2-104","color":"#e8590c"},
            {"name":"体育","start":"16:45","end":"17:30","room":"体育馆","color":"#c2255c"},
            {"name":"会计学","start":"18:30","end":"20:50","room":"Z2-106","color":"#0c8599"}
          ]}
        }
    """.trimIndent())
    private val monday = weekend.upcoming!!
    private val names = monday.lessons.map { it.name }
    private val exam = Exam("高数", "2026-12-27T09:00", "2026-12-27T11:00", "09:00–11:00", "", "Z2-103", "考试")
    private val cancelled = Cancelled("统计学", "08:20", "09:45", "Z2-103", "#495057")

    private fun preview(count: Int) = weekend.copy(upcoming = monday.copy(lessons = monday.lessons.take(count)))

    private fun View.visibleTexts() = allViews.filterIsInstance<TextView>().filter {
        val rect = Rect()
        it.getLocalVisibleRect(rect) && rect.height() == it.height
    }.map { it.text.toString() }.toList()

    @OptIn(ExperimentalGlanceRemoteViewsApi::class)
    private fun render(
        payload: Payload,
        style: WidgetListStyle? = WidgetListStyle.CARDS,
        width: Int = 140,
        height: Int = 140,
        time: String = "12:00",
        checkView: (View) -> Unit = {},
    ): List<String> = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val now = Now(lessonMs(payload.today!!.date, time))
        val data = WidgetData(Snapshot(payload, now.ms, false), hasTimetable = true, needsLogin = false, smallListStyle = style)
        val result = GlanceRemoteViews().compose(context, DpSize(width.dp, height.dp)) {
            GlanceTheme(colors = WidgetColors) { DayContent(context, data, now) }
        }
        withContext(Dispatchers.Main) {
            val view = result.remoteViews.apply(context, AppWidgetHostView(context))
            fun px(dp: Int) = (dp * context.resources.displayMetrics.density).roundToInt()
            fun exact(dp: Int) = View.MeasureSpec.makeMeasureSpec(px(dp), View.MeasureSpec.EXACTLY)
            view.measure(exact(width), exact(height))
            view.layout(0, 0, px(width), px(height))
            val texts = view.visibleTexts()
            checkView(view)
            texts
        }
    }

    @Test
    fun cardsKeepTheFirstTwoClassesEvenWhenMoreAreScheduled() {
        for (n in 1..6) {
            val texts = render(preview(n))
            assertEquals(texts.toString(), names.take(minOf(n, 2)), texts.filter { it in names })
            assertTrue(texts.toString(), "周一 12/28" in texts && "共 $n 门" in texts)
            assertFalse("明天" in texts)
            if (n > 2) {
                val taller = render(preview(n), height = 160)
                assertTrue(taller.toString(), "还有 ${n - 2} 节 · 到 ${monday.lessons[n - 1].end}" in taller)
            }
        }
    }

    @Test
    fun tallWidgetsCanShowEveryClassIncludingTheSixthRoom() {
        for (width in listOf(140, 340)) {
            val today = weekend.copy(today = monday, tomorrow = null, upcoming = null)
            val texts = render(today, width = width, height = 320, time = "07:00")
            assertEquals(texts.toString(), names, texts.filter { it in names })
            assertTrue(texts.toString(), "18:30–20:50 · Z2-106" in texts)
            assertFalse(texts.any { "节 · 到" in it })
        }
    }

    @Test
    fun narrowCardsKeepTheDateAndRoomAndNeverClipTheLastCourse() {
        val texts = render(weekend, width = 110, height = 110)
        assertTrue(texts.toString(), "12/28" in texts && "共 6 门" in texts)
        assertTrue(texts.toString(), "08:20 · Z2-101" in texts)
        for ((height, expected) in listOf(133 to 1, 134 to 2, 178 to 3, 222 to 4, 266 to 5, 310 to 6)) {
            val rendered = render(weekend, height = height)
            assertEquals("$height dp: $rendered", names.take(expected), rendered.filter { it in names })
            val last = monday.lessons[expected - 1]
            assertTrue("$height dp: $rendered", "${last.start}–${last.end} · ${last.room}" in rendered)
        }
    }

    @Test
    fun compactListsKeepTimeAndNameInOrder() {
        for (n in 1..6) {
            val texts = render(preview(n), WidgetListStyle.COMPACT)
            assertEquals(texts.toString(), names.take(n), texts.filter { it in names })
            assertEquals(texts.toString(), monday.lessons.take(n).map { it.start }, texts.filter { ":" in it })
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 32)
    fun scrollingCanReachLastClassAndKeepsDateInPlace() {
        for (n in 3..6) {
            val texts = render(preview(n), WidgetListStyle.SCROLL) { view ->
                val list = view.allViews.filterIsInstance<ListView>().single()
                assertEquals(n, list.count)
                assertTrue(list.canScrollList(1))
                assertTrue("概率论" in list.visibleTexts())
                repeat(n) { list.scrollListBy(list.height) }
                assertEquals(n - 1, list.lastVisiblePosition)
                assertTrue(list.visibleTexts().toString(), names[n - 1] in list.visibleTexts())
                assertTrue(list.visibleTexts().any { it.startsWith(monday.lessons[n - 1].start) })
                assertFalse(list.canScrollList(1))
                assertTrue("周一 12/28" in view.visibleTexts())
            }
            assertTrue(texts.toString(), "$n 门 ↕" in texts)
        }
    }

    @Test
    fun noCoursesAndShortListsDoNotSuggestScrolling() {
        for (style in WidgetListStyle.entries) {
            val empty = render(preview(0), style)
            assertTrue(empty.toString(), "周末无课" in empty)
            assertFalse(empty.any { it in names })
            for (n in 1..2) {
                val texts = render(preview(n), style)
                assertEquals(names.take(n), texts.filter { it in names })
                assertFalse(texts.any { "↕" in it })
            }
        }
    }

    @Test
    fun sundayListStillShowsTomorrowAndMondayDropsPastClasses() {
        val sunday = weekend.copy(today = weekend.tomorrow, tomorrow = monday)
        val texts = render(sunday)
        assertTrue(texts.toString(), "明天" in texts && "还有 6 门" in texts)
        val today = render(weekend.copy(today = monday, tomorrow = null, upcoming = null), WidgetListStyle.COMPACT)
        assertTrue(today.toString(), "今天" in today && "还有 4 门" in today)
        assertEquals(names.drop(2), today.filter { it in names })
    }

    @Test
    fun finishedWeekdayShowsNextClassDateAndKeepsSpaceForNotices() {
        val friday = weekend.today!!.copy(date = "2026-12-25", weekday = 5, lessons = monday.lessons.take(1))
        val payload = weekend.copy(today = friday, tomorrow = weekend.today, nextExam = exam,
            upcoming = monday.copy(cancelled = listOf(cancelled)))
        val texts = render(payload, height = 170)
        assertTrue(texts.toString(), "周一 12/28" in texts && "考试 · 高数" in texts)
        assertTrue(texts.toString(), "停课：统计学 08:20" in texts)
        assertEquals(names.take(2), texts.filter { it in names })
    }

    @Test
    fun listDoesNotHideTodaysCancellation() {
        val today = weekend.today!!.copy(cancelled = listOf(cancelled))
        val texts = render(weekend.copy(today = today))
        assertTrue(texts.toString(), "今天" in texts && "今日停课" in texts)
    }

    @Test
    fun saturdayFocusKeepsOnlyFirstClassAndTotal() {
        val texts = render(preview(2), style = null)
        assertTrue(texts.toString(), "概率论" in texts && "共 2 门课" in texts)
        assertFalse("大学英语" in texts)
    }
}
