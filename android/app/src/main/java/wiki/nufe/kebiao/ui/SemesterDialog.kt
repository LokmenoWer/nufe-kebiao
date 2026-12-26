package wiki.nufe.kebiao.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.CancellationException
import wiki.nufe.kebiao.data.AcademicTodo
import wiki.nufe.kebiao.data.Classmate
import wiki.nufe.kebiao.data.SchoolPageException
import wiki.nufe.kebiao.data.SchoolSessionExpired
import wiki.nufe.kebiao.data.SemesterCalendar
import wiki.nufe.kebiao.data.SemesterCourse

@Composable
internal fun SemesterDialog(
    semester: String,
    loadCourses: suspend () -> List<SemesterCourse>,
    loadCalendar: suspend () -> SemesterCalendar,
    loadTodos: suspend () -> List<AcademicTodo>,
    loadClassmates: suspend (Int) -> List<Classmate>,
    onWeek: (Int) -> Unit,
    onDismiss: () -> Unit,
) {
    var tab by remember { mutableIntStateOf(0) }
    var courses by remember { mutableStateOf<List<SemesterCourse>?>(null) }
    var calendar by remember { mutableStateOf<SemesterCalendar?>(null) }
    var todos by remember { mutableStateOf<List<AcademicTodo>?>(null) }
    var selection by remember { mutableStateOf<SemesterCourse?>(null) }
    var classmates by remember { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    var error by remember(tab, attempt) { mutableStateOf<String?>(null) }
    val course = selection
    if (classmates && course != null) {
        ClassmatesDialog(course.name, { loadClassmates(course.lessonId) }, { classmates = false }, onDismiss)
        return
    }
    LaunchedEffect(tab, attempt) {
        try {
            when (tab) {
                0 -> if (courses == null) courses = loadCourses()
                1 -> if (calendar == null) calendar = loadCalendar()
                2 -> if (todos == null) todos = loadTodos()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (expired: SchoolSessionExpired) {
            error = expired.message
        } catch (invalid: SchoolPageException) {
            error = invalid.message
        } catch (_: Exception) {
            error = "暂时无法读取教务数据，请稍后重试。"
        }
    }
    PopupCard(onDismissRequest = { if (course != null) selection = null else onDismiss() }) {
        Text("学期总览", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        if (tab != 2 && semester.isNotBlank()) Hint(semester)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            listOf("学期课程", "校历", "待办").forEachIndexed { index, label ->
                TextButton(onClick = { tab = index; selection = null }) {
                    Text(label, color = if (tab == index) MaterialTheme.colorScheme.primary
                        else MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = if (tab == index) FontWeight.Bold else FontWeight.Normal)
                }
            }
        }
        when {
            error != null -> {
                Text(error.orEmpty(), fontSize = 14.sp, color = MaterialTheme.colorScheme.error)
                Hint("也可在今日校园「（新）本科生教务」中查看。")
            }
            course != null -> {
                Text(course.name, fontWeight = FontWeight.SemiBold)
                Hint(listOfNotNull(course.code, course.courseType, course.credits?.let { "${it.toString().removeSuffix(".0")} 学分" },
                    course.teachers.joinToString("、"), course.count?.let { "$it 人" }).filter(String::isNotBlank).joinToString(" · "))
                TextButton(onClick = { classmates = true }) { Text("查看同班同学") }
                if (course.meetings.isEmpty()) {
                    Hint(if (course.unpublished) "排课尚未发布。" else "学校暂未提供上课安排。")
                } else {
                    LazyColumn(Modifier.weight(1f, fill = false)) {
                        items(course.meetings) { meeting ->
                            HorizontalDivider()
                            Column(Modifier.padding(vertical = 10.dp)) {
                                Text("${meeting.date}  " + listOf(meeting.start, meeting.end)
                                    .filter(String::isNotBlank).joinToString("–"), fontSize = 14.sp)
                                meeting.original?.let { Hint("原定 $it") }
                                Hint(listOf(meeting.room, meeting.teacher).filter(String::isNotBlank).joinToString(" · "))
                            }
                        }
                    }
                }
            }
            tab == 0 && courses != null -> SemesterCourseList(courses.orEmpty()) { selection = it }
            tab == 1 && calendar != null -> SemesterCalendarList(checkNotNull(calendar), onWeek)
            tab == 2 && todos != null -> {
                Hint("当前账号的教务待办，不按学期筛选。")
                if (todos.isNullOrEmpty()) Text("暂无待办事项。", fontSize = 14.sp)
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    items(todos.orEmpty()) { row ->
                        Text("${row.name} · ${row.count} 项", fontSize = 15.sp, modifier = Modifier.padding(vertical = 10.dp))
                    }
                }
                Hint("如需办理，请打开今日校园 → （新）本科生教务 → 待办。")
            }
            else -> LinearProgressIndicator(Modifier.fillMaxWidth().padding(vertical = 12.dp))
        }
        Row(Modifier.fillMaxWidth()) {
            if (course != null) TextButton(onClick = { selection = null }) { Text("全部课程") }
            Spacer(Modifier.weight(1f))
            if (error != null) TextButton(onClick = { attempt++ }) { Text("重试") }
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    }
}

@Composable
private fun ColumnScope.SemesterCourseList(courses: List<SemesterCourse>, select: (SemesterCourse) -> Unit) {
    if (courses.isEmpty()) {
        Hint("该学期暂无课程。")
        return
    }
    val pending = courses.count { it.unpublished }
    Hint("共 ${courses.size} 门课程" + if (pending > 0) " · $pending 门排课未发布" else "")
    LazyColumn(Modifier.weight(1f, fill = false)) {
        items(courses, key = { it.lessonId }) { course ->
            HorizontalDivider()
            Row(Modifier.fillMaxWidth().clickable { select(course) }.padding(vertical = 11.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(course.name, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Hint(listOf(course.code, course.teachers.joinToString("、")).filter(String::isNotBlank).joinToString(" · "))
                }
                Hint(when {
                    course.unpublished -> "排课未发布"
                    course.meetings.isEmpty() -> "暂无安排"
                    else -> "${course.meetings.size} 次课"
                })
            }
        }
    }
}

@Composable
private fun ColumnScope.SemesterCalendarList(calendar: SemesterCalendar, onWeek: (Int) -> Unit) {
    val formatter = DateTimeFormatter.ofPattern("M/d")
    val today = LocalDate.now(ZoneId.of("Asia/Shanghai"))
    val offset = if (calendar.sundayFirst) calendar.start.dayOfWeek.value % 7 else calendar.start.dayOfWeek.value - 1
    val anchor = calendar.start.minusDays(offset.toLong())
    Hint("${calendar.start} 至 ${calendar.end} · 共 ${calendar.weeks} 周")
    LazyColumn(Modifier.weight(1f, fill = false)) {
        if (calendar.events.isEmpty()) item { Hint("学校暂未发布本学期校历事项。") }
        items(calendar.events) { event ->
            Text(event.name, fontWeight = FontWeight.Medium)
            Hint(if (event.start == event.end) event.start.toString() else "${event.start} 至 ${event.end}")
        }
        items(calendar.weeks) { i ->
            val start = anchor.plusWeeks(i.toLong())
            val first = maxOf(start, calendar.start)
            val last = minOf(start.plusDays(6), calendar.end)
            val current = today in first..last
            HorizontalDivider()
            Row(Modifier.fillMaxWidth().clickable { onWeek(i + 1) }.padding(vertical = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween) {
                Text("第 ${i + 1} 周" + if (current) " · 本周" else "", fontSize = 14.sp,
                    color = if (current) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface)
                Hint("${first.format(formatter)} – ${last.format(formatter)}")
            }
        }
    }
}
