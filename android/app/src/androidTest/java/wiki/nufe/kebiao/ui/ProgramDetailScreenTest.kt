package wiki.nufe.kebiao.ui

import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicGroup
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.ProgramSummary

class ProgramDetailScreenTest {
    @get:Rule val compose = createComposeRule()

    @Test fun duplicateTitlesHaveIndependentExpansion() {
        val first = AcademicEntry("课程甲", "同名 · A", badge = "在修")
        val second = AcademicEntry("课程乙", "同名 · B", badge = "在修")
        val groups = listOf(first, second).map { AcademicGroup("同名", "", listOf(it), isCurrent = true) }
        val result = AcademicResult(listOf(first, second), groups = groups)
        compose.setContent { KebiaoTheme { ProgramDetailContent(result) {} } }
        compose.onAllNodesWithText("同名").assertCountEquals(2)
        compose.onNodeWithText("课程甲").assertExists()
        compose.onNodeWithText("课程乙").assertExists()
        compose.onAllNodesWithText("同名")[0].performClick()
        compose.onNodeWithText("课程甲").assertDoesNotExist()
        compose.onNodeWithText("课程乙").assertExists()
    }

    @Test fun unknownRequirementShowsAbsoluteCreditsOnly() {
        val summary = ProgramSummary(20.0, 0.0, 0.0, 5, 0, 0, 0)
        val result = AcademicResult(emptyList(), programSummary = summary)
        compose.setContent { KebiaoTheme { ProgramDetailContent(result) {} } }
        compose.onNodeWithText("教务暂未提供毕业要求学分").assertExists()
        compose.onNodeWithText("100%").assertDoesNotExist()
        compose.onNodeWithText("已修满毕业学分要求").assertDoesNotExist()
    }

    @Test fun inferredTargetIsAlwaysLabeledAndSearchOpensTheNestedModule() {
        val summary = ProgramSummary(4.0, 1.0, 0.0, 1, 1, 0, 0, estimatedRequiredCredits = 8.0)
        val entry = AcademicEntry("测试检索课程", "通识 · 方向 · GE01", badge = "在修")
        val group = AcademicGroup("通识", "", listOf(entry), isCurrent = true)
        val result = AcademicResult(listOf(entry), groups = listOf(group), programSummary = summary)
        compose.setContent { KebiaoTheme { ProgramDetailContent(result) {} } }
        compose.onNodeWithText("估算进度").assertExists()
        compose.onNodeWithText("50%").assertExists()
        compose.onNodeWithText("测试检索课程").assertDoesNotExist()
        compose.onNode(androidx.compose.ui.test.hasSetTextAction()).performTextInput("检索")
        compose.onNodeWithText("测试检索课程").assertExists()
    }
}
