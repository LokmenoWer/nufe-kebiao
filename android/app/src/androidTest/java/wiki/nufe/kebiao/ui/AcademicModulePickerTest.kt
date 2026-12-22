package wiki.nufe.kebiao.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicEntry

class AcademicModulePickerTest {
    @get:Rule
    val compose = createComposeRule()

    @Test
    fun everyFunctionIsReachableFromThePicker() {
        var selected = AcademicModule.Exams
        compose.setContent {
            KebiaoTheme {
                AcademicModulePicker(selected = selected, onSelect = { selected = it })
            }
        }

        compose.onNodeWithText("选择功能").performClick()
        compose.onNodeWithText("学籍").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("抢课").performScrollTo().assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(AcademicModule.CourseSelection, selected) }
        compose.onNodeWithText("选择功能").performClick()
        compose.onNodeWithText("成绩").performScrollTo().assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(AcademicModule.Grades, selected) }
    }

    @Test
    fun onlyClassListCardsAreClickable() {
        var clicked = false
        compose.setContent {
            KebiaoTheme {
                Column {
                    AcademicCard(AcademicEntry("行政班", id = 42), clickable = true, onClick = { clicked = true })
                    AcademicCard(AcademicEntry("课程详情", id = 7), clickable = false, onClick = { clicked = true })
                }
            }
        }
        compose.onNodeWithText("行政班").assertHasClickAction().performClick()
        assertEquals(true, clicked)
        compose.onNodeWithText("课程详情").assertHasNoClickAction().assertIsDisplayed()
    }
}
