package wiki.nufe.kebiao.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import wiki.nufe.kebiao.data.Classroom
import wiki.nufe.kebiao.data.ClassroomTimetable
import wiki.nufe.kebiao.data.ClassroomPage
import wiki.nufe.kebiao.data.SchoolPageException
import wiki.nufe.kebiao.data.SchoolSessionExpired
import wiki.nufe.kebiao.data.WEEKDAY

/** 搜索与空闲教室的查询条件互相独立，选中教室后才读取整学期课表。 */
@Composable
internal fun ClassroomDialog(
    search: suspend (String, Int) -> ClassroomPage,
    load: suspend (Classroom) -> ClassroomTimetable,
    onDismiss: () -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var rooms by remember { mutableStateOf<ClassroomPage?>(null) }
    var page by remember { mutableIntStateOf(1) }
    var selected by remember { mutableStateOf<Classroom?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    val room = selected
    var timetable by remember(room) { mutableStateOf<ClassroomTimetable?>(null) }
    var error by remember(room, attempt) { mutableStateOf<String?>(null) }
    var loading by remember(room, attempt) { mutableStateOf(room != null || (attempt > 0 && rooms == null)) }
    LaunchedEffect(room, attempt) {
        if (!loading) return@LaunchedEffect
        try {
            if (room == null) rooms = search(query.trim(), page) else timetable = load(room)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (expired: SchoolSessionExpired) {
            error = expired.message
        } catch (invalid: SchoolPageException) {
            error = invalid.message
        } catch (_: Exception) {
            error = "暂时无法读取教室信息，请稍后重试。"
        } finally {
            loading = false
        }
    }
    PopupCard(onDismissRequest = { if (room == null) onDismiss() else selected = null }) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(room?.name ?: "教室课表", fontSize = 18.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        }
        if (room != null) {
            if (room.description.isNotBlank()) Hint(room.description)
            timetable?.let { ClassroomWeek(it) }
        } else {
            val focus = LocalFocusManager.current
            fun submit(target: Int = 1) {
                if (query.isBlank() || loading) return
                focus.clearFocus()
                rooms = null
                page = target
                attempt++
            }
            Row(
                Modifier.fillMaxWidth().padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = query, onValueChange = { query = it; rooms = null; error = null },
                    modifier = Modifier.weight(1f), enabled = !loading, singleLine = true,
                    label = { Text("教室名，如 Z4-101") },
                    shape = RoundedCornerShape(14.dp),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { submit() }),
                )
                Button(onClick = { submit() }, enabled = !loading && query.isNotBlank()) { Text("搜索") }
            }
            rooms?.let { results ->
                if (results.rooms.isEmpty()) Hint("没有找到匹配的教室。")
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    items(results.rooms, key = { it.id }) { item ->
                        HorizontalDivider()
                        Column(Modifier.fillMaxWidth().clickable { selected = item }.padding(vertical = 12.dp)) {
                            Text(item.name, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                            if (item.description.isNotBlank()) Hint(item.description)
                        }
                    }
                }
                if (page > 1 || results.hasMore) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically) {
                        TextButton(onClick = { submit(page - 1) }, enabled = page > 1) { Text("上一页") }
                        Hint("第 $page 页")
                        TextButton(onClick = { submit(page + 1) }, enabled = results.hasMore) { Text("下一页") }
                    }
                }
            }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth().padding(vertical = 16.dp))
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 14.sp) }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp)) {
            if (room != null) TextButton(onClick = { selected = null }) { Text("返回列表") }
            Spacer(Modifier.weight(1f))
            if (error != null) TextButton(onClick = { attempt++ }) { Text("重试") }
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    }
}

@Composable
private fun ColumnScope.ClassroomWeek(table: ClassroomTimetable) {
    var week by remember(table) { mutableIntStateOf(table.currentWeek) }
    val lessons = table.lessons.filter { week == it.week }
    Spacer(Modifier.height(10.dp))
    if (table.semester.isNotBlank()) Hint(table.semester)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
        TextButton(onClick = { week-- }, enabled = week > 1) { Text("上一周") }
        Text("第 $week 周", fontWeight = FontWeight.SemiBold)
        TextButton(onClick = { week++ }, enabled = week < table.lastWeek) { Text("下一周") }
    }
    if (lessons.isEmpty()) Hint("本周暂无排课记录，实际空闲情况请以教务系统为准。")
    key(week) {
        LazyColumn(Modifier.weight(1f, fill = false)) {
            items(lessons) { lesson ->
                HorizontalDivider()
                Column(Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
                    Hint("周${WEEKDAY[lesson.weekday]} · ${lesson.time}")
                    Text(lesson.name, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    if (lesson.teacher.isNotBlank()) Hint(lesson.teacher)
                }
            }
        }
    }
}
