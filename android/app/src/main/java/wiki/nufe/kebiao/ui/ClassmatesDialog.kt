package wiki.nufe.kebiao.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import wiki.nufe.kebiao.data.Classmate
import wiki.nufe.kebiao.data.SchoolPageException
import wiki.nufe.kebiao.data.SchoolSessionExpired

internal const val CLASSMATES_HELP = "也可前往「今日校园 →（新）本科生教务 → 课表 → 课程 → 同学」查看。"

@Composable
internal fun ClassmatesDialog(
    course: String,
    load: suspend () -> List<Classmate>,
    onBack: () -> Unit,
    onDismiss: () -> Unit,
) {
    // 不用 rememberSaveable，也不写入学业缓存，离开名单后即丢弃。
    var attempt by remember { mutableIntStateOf(0) }
    var roster by remember(attempt) { mutableStateOf<List<Classmate>?>(null) }
    var error by remember(attempt) { mutableStateOf<String?>(null) }
    var query by remember { mutableStateOf("") }
    LaunchedEffect(attempt) {
        try {
            roster = load()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (expired: SchoolSessionExpired) {
            error = expired.message
        } catch (invalid: SchoolPageException) {
            error = invalid.message
        } catch (_: Exception) {
            error = "暂时无法读取名单，请稍后重试。"
        }
    }
    PopupCard(onDismissRequest = onBack) {
        val rows = roster
        val term = query.trim()
        val matches = remember(rows, term) {
            if (term.isEmpty()) rows.orEmpty() else rows.orEmpty().filter {
                it.name.contains(term, ignoreCase = true) || it.studentCode?.contains(term, ignoreCase = true) == true ||
                    it.adminclass?.contains(term, ignoreCase = true) == true
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("同班同学", fontSize = 18.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(course, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            if (!rows.isNullOrEmpty()) Hint(if (term.isEmpty()) "共 ${rows.size} 人" else "${matches.size} / ${rows.size} 人")
        }
        Spacer(Modifier.height(12.dp))
        when {
            error != null -> Text(error.orEmpty(), fontSize = 14.sp, color = MaterialTheme.colorScheme.error)
            rows == null -> Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Hint("正在读取教务名单…")
            }
            rows.isEmpty() -> Hint("教务系统暂未提供这门课的同学名单。")
            else -> {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    label = { Text("搜索姓名、学号或行政班") },
                    shape = RoundedCornerShape(14.dp),
                )
                Spacer(Modifier.height(10.dp))
                if (rows.any { it.studentCode == null }) {
                    Hint("未提供学号时，序号按教务名单原始顺序显示。")
                    Spacer(Modifier.height(6.dp))
                }
                if (matches.isEmpty()) Hint("没有找到匹配的同学。")
                key(term) {
                    LazyColumn(Modifier.weight(1f, fill = false)) {
                        items(matches, key = { it.position }) { student ->
                            HorizontalDivider()
                            Row(
                                Modifier.fillMaxWidth().padding(vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(student.name, fontSize = 15.sp)
                                    student.adminclass?.let { Hint(it) }
                                }
                                Text(
                                    student.studentCode?.let { "学号 $it" } ?: "序号 ${student.position}",
                                    modifier = Modifier.weight(1.4f),
                                    fontSize = 13.sp,
                                    textAlign = TextAlign.End,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
        }
        if (error != null || rows?.isEmpty() == true) {
            Spacer(Modifier.height(6.dp))
            Hint(CLASSMATES_HELP)
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp)) {
            TextButton(onClick = onBack) { Text("返回课程") }
            Spacer(Modifier.weight(1f))
            if (error != null) TextButton(onClick = { attempt++ }) { Text("重试") }
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    }
}
