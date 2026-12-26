package wiki.nufe.kebiao.ui

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.Classroom
import wiki.nufe.kebiao.data.ClassroomLesson
import wiki.nufe.kebiao.data.ClassroomPage
import wiki.nufe.kebiao.data.ClassroomTimetable

class ClassroomDialogTest {
    @get:Rule val compose = createComposeRule()

    @Test fun classroomSearchIsExplicitAndWeekSwitchDoesNotReload() {
        val searches = mutableListOf<String>()
        val loads = mutableListOf<Int>()
        compose.setContent {
            KebiaoTheme {
                ClassroomDialog(
                    search = { name, page ->
                        searches += "$name:$page"
                        ClassroomPage(listOf(Classroom(31, "Z4-10$page", "仙林校区 · 德业楼 · 78 座")), page == 1)
                    },
                    load = { room ->
                        loads += room.id
                        ClassroomTimetable("2026-2027-1", 2, 3, listOf(
                            ClassroomLesson("数学", "甲老师", 2, 2, 1, 2),
                            ClassroomLesson("英语", "乙老师", 3, 3, 3, 4),
                        ))
                    },
                    onDismiss = {},
                )
            }
        }
        compose.onNode(hasSetTextAction()).performTextReplacement("  Z4 ")
        compose.runOnIdle { assertEquals(emptyList<String>(), searches) }
        compose.onNodeWithText("搜索").performClick()
        compose.onNodeWithText("Z4-101").assertIsDisplayed().performClick()
        compose.onNodeWithText("第 2 周").assertIsDisplayed()
        compose.onNodeWithText("数学").assertIsDisplayed()
        compose.onNodeWithText("下一周").performClick()
        compose.onNodeWithText("英语").assertIsDisplayed()
        compose.onNodeWithText("数学").assertDoesNotExist()
        compose.onNodeWithText("上一周").performClick()
        compose.onNodeWithText("数学").assertIsDisplayed()
        compose.onNodeWithText("返回列表").performClick()
        compose.onNodeWithText("Z4-101").assertIsDisplayed()
        compose.onNodeWithText("下一页").performClick()
        compose.onNodeWithText("Z4-102").assertIsDisplayed()
        compose.runOnIdle {
            assertEquals(listOf("Z4:1", "Z4:2"), searches)
            assertEquals(listOf(31), loads)
        }
    }
}
