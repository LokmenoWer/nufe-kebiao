package wiki.nufe.kebiao.ui

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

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
        compose.onNodeWithText("成绩").performClick()
        assertEquals(AcademicModule.Grades, selected)
    }
}
