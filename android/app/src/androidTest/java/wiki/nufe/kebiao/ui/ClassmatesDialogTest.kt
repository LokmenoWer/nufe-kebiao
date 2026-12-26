package wiki.nufe.kebiao.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextReplacement
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicClient
import wiki.nufe.kebiao.data.Classmate
import wiki.nufe.kebiao.data.Day
import wiki.nufe.kebiao.data.Lesson
import wiki.nufe.kebiao.data.MobileAcademicSession
import wiki.nufe.kebiao.data.Slot
import wiki.nufe.kebiao.data.State
import wiki.nufe.kebiao.data.AcademicTodo
import wiki.nufe.kebiao.data.SchoolSessionExpired
import wiki.nufe.kebiao.data.SemesterCalendar
import wiki.nufe.kebiao.data.SemesterCourse
import java.time.LocalDate
import java.io.IOException

class ClassmatesDialogTest {
    @get:Rule
    val compose = createComposeRule()

    private fun course(vararg ids: Int?): SelectedCourse {
        val lessons = ids.map { id ->
            Lesson("测试课程", "08:20", "09:45", "A101", "1–2", "甲老师", "#4b63e0",
                changed = false, was = null, lessonId = id)
        }
        return SelectedCourse(
            Day("2026-09-07", 1, 1, lessons, emptyList()),
            lessons.map { Slot(it, State.LATER) },
        )
    }

    @Composable
    private fun CourseWithRoster(detail: SelectedCourse, loadClassmates: (suspend (Int) -> List<Classmate>)?) {
        CourseDetailDialog(detail, onDismiss = {}, showClassmates = if (loadClassmates == null) null else { name, id, back ->
            ClassmatesDialog(name, { loadClassmates(id) }, back, {})
        })
    }

    @Test fun expiredSessionPreservesTheCourseAndCanRetryWithoutAPasswordDialog() {
        var attempts = 0
        compose.setContent {
            KebiaoTheme {
                ClassmatesDialog("测试课", load = {
                    if (++attempts == 1) throw SchoolSessionExpired()
                    listOf(Classmate("示例甲", "00123", 1))
                }, onBack = {}, onDismiss = {})
            }
        }
        compose.onNodeWithText("学校登录已失效", substring = true).assertIsDisplayed()
        compose.onNode(hasSetTextAction()).assertDoesNotExist()
        compose.onNodeWithText("重试").performClick()
        compose.onNodeWithText("学号 00123").assertIsDisplayed()
        compose.runOnIdle { assertEquals(2, attempts) }
    }

    @Test fun clearingAcademicDataDropsMobileAuthorization() {
        val mobile = MobileAcademicSession.current
        try {
            mobile.set("00123", "test-token")
            AcademicClient.clearCache()
            assertNull(mobile.expiresAt.value)
        } finally {
            mobile.clear()
        }
    }

    @Test fun semesterOverviewShowsUnscheduledClassesAndLoadsOneRosterOnlyOnDemand() {
        val requested = mutableListOf<Int>()
        var jumped = 0
        compose.setContent {
            KebiaoTheme {
                SemesterDialog(
                    "示例学期",
                    loadCourses = { listOf(SemesterCourse(302, "社会实践", "P.01", 2, "必修", 1.0, emptyList(), true, emptyList())) },
                    loadCalendar = { SemesterCalendar(LocalDate.parse("2026-09-07"), LocalDate.parse("2027-01-17"), 19, false, emptyList()) },
                    loadTodos = { listOf(AcademicTodo("总结性评教", 2)) },
                    loadClassmates = { id ->
                        requested.add(id)
                        listOf(Classmate("测试乙", null, 3))
                    },
                    onWeek = { jumped = it }, onDismiss = {},
                )
            }
        }
        compose.onNodeWithText("社会实践").performClick()
        compose.onNodeWithText("排课尚未发布。").assertIsDisplayed()
        compose.runOnIdle { assertEquals(emptyList<Int>(), requested) }
        compose.onNodeWithText("查看同班同学").performClick()
        compose.onNodeWithText("序号 3").assertIsDisplayed()
        compose.onNodeWithText("返回课程").performClick()
        compose.onNodeWithText("待办").performClick()
        compose.onNodeWithText("总结性评教 · 2 项").assertIsDisplayed()
        compose.onNodeWithText("校历").performClick()
        compose.onNodeWithText("学校暂未发布本学期校历事项。").assertIsDisplayed()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("第 19 周", substring = true))
        compose.onNodeWithText("第 19 周", substring = true).performClick()
        compose.runOnIdle {
            assertEquals(19, jumped)
            assertEquals(listOf(302), requested)
        }
    }

    @Test fun overlappingClassesLoadOnlyTheSelectedRosterAndSearchKeepsOriginalPositions() {
        val requested = mutableListOf<Int>()
        val detail = course(101, 102, null)
        compose.setContent {
            KebiaoTheme {
                CourseWithRoster(detail) { id ->
                    requested += id
                    if (id == 101) emptyList() else listOf(
                        Classmate("测试甲", "00123", 1),
                        Classmate("测试乙", null, 2, "金融2401"),
                    )
                }
            }
        }
        compose.runOnIdle { assertEquals(emptyList<Int>(), requested) }
        val actions = compose.onAllNodesWithText("查看同班同学")
        assertEquals(2, actions.fetchSemanticsNodes().size)
        actions[1].performScrollTo().performClick()
        compose.onNodeWithText("学号 00123").assertIsDisplayed()
        compose.onNodeWithText("金融2401").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextReplacement("金融")
        compose.onNodeWithText("序号 2").assertIsDisplayed()
        compose.onNodeWithText("测试甲").assertDoesNotExist()
        compose.onNode(hasSetTextAction()).performTextReplacement("乙")
        compose.onNodeWithText("测试甲").assertDoesNotExist()
        compose.onNodeWithText("序号 2").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextReplacement("001")
        compose.onNodeWithText("序号 2").assertDoesNotExist()
        compose.onNodeWithText("测试甲").assertIsDisplayed()
        compose.onNodeWithText("返回课程").performClick()
        actions[0].performScrollTo().performClick()
        compose.onNodeWithText("教务系统暂未提供这门课的同学名单。").assertIsDisplayed()
        compose.onNodeWithText("今日校园", substring = true).assertIsDisplayed()
        compose.onNodeWithText("测试甲").assertDoesNotExist()
        compose.runOnIdle { assertEquals(listOf(102, 101), requested) }
    }

    @Test fun failureCanBeRetriedWithoutShowingSchoolResponse() {
        var attempts = 0
        val detail = course(101)
        compose.setContent {
            KebiaoTheme {
                CourseWithRoster(detail) {
                    if (++attempts == 1) throw IOException("private")
                    listOf(Classmate("测试甲", null, 1))
                }
            }
        }
        compose.onNodeWithText("查看同班同学").performClick()
        compose.onNodeWithText("private", substring = true).assertDoesNotExist()
        compose.onNodeWithText("重试").performClick()
        compose.onNodeWithText("序号 1").assertIsDisplayed()
        compose.runOnIdle { assertEquals(2, attempts) }
    }

    @Test fun losingLoginWhileLoadingDiscardsTheResponseAndHidesTheAction() {
        val detail = course(101)
        val loggedIn = mutableStateOf(true)
        val response = CompletableDeferred<List<Classmate>>()
        compose.setContent {
            KebiaoTheme {
                CourseWithRoster(
                    detail,
                    loadClassmates = if (loggedIn.value) { _ -> response.await() } else null,
                )
            }
        }
        compose.onNodeWithText("查看同班同学").performClick()
        compose.onNodeWithText("正在读取教务名单…").assertIsDisplayed()
        compose.runOnIdle { loggedIn.value = false }
        compose.onNodeWithText("查看同班同学").assertDoesNotExist()
        compose.runOnIdle {
            response.complete(listOf(Classmate("测试甲", "00123", 1)))
            loggedIn.value = true
        }
        compose.onNodeWithText("查看同班同学").assertIsDisplayed()
        compose.onNodeWithText("测试甲").assertDoesNotExist()
    }
}
