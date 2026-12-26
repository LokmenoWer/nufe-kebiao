package wiki.nufe.kebiao.ui

import android.content.Context
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.WidgetListStyle
import wiki.nufe.kebiao.widget.WidgetVersion

class WidgetSectionTest {
    @get:Rule
    val compose = createComposeRule()

    @Test
    fun existingListDefaultsToCardsAndKeepsTheSelectedStyleWhenSwitchedOff() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val prefs = context.getSharedPreferences("kebiao", Context.MODE_PRIVATE)
        val oldList = prefs.all["widget_small_list"] as? Boolean
        val oldStyle = prefs.getString("widget_list_style", null)
        try {
            prefs.edit().putBoolean("widget_small_list", true).remove("widget_list_style").apply()
            compose.setContent { KebiaoTheme { WidgetSection() } }
            val toggle = compose.onNodeWithText("小号显示课程列表")
            val cards = compose.onNodeWithText("完整卡片")
            val scroll = compose.onNodeWithText("上下滚动")
            val compact = compose.onNodeWithText("紧凑单行")
            toggle.assertIsOn()
            cards.assertIsSelected()
            val version = WidgetVersion.flow.value
            scroll.performClick().assertIsSelected()
            compose.waitUntil(5000) { WidgetVersion.flow.value > version }
            cards.assertIsNotSelected()
            assertEquals(WidgetListStyle.SCROLL, Repository(context).widgetListStyle)
            compact.performClick().assertIsSelected()
            scroll.assertIsNotSelected()
            toggle.performClick().assertIsOff()
            compact.assertDoesNotExist()
            assertEquals(WidgetListStyle.COMPACT, Repository(context).widgetListStyle)
            toggle.performClick().assertIsOn()
            compact.assertIsSelected()
            cards.performClick().assertIsSelected()
            assertEquals(WidgetListStyle.CARDS, Repository(context).widgetListStyle)
        } finally {
            val edit = prefs.edit().putString("widget_list_style", oldStyle)
            if (oldList == null) edit.remove("widget_small_list") else edit.putBoolean("widget_small_list", oldList)
            edit.apply()
        }
    }
}
