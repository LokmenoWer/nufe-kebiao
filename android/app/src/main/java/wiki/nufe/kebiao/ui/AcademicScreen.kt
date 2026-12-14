package wiki.nufe.kebiao.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.Repository
import java.time.LocalDate

private enum class AcademicModule(val label: String) {
    Exams("考试"), Grades("成绩"), Notices("通知"), Rooms("空教室"), Lessons("开课"),
    Program("毕业进度"), OtherExams("等级考试"), Textbooks("教材"), Classes("班级课表"), Profile("学籍"),
}

@Composable
internal fun AcademicScreen(repo: Repository, needsLogin: Boolean, onLogin: () -> Unit) {
    var module by remember { mutableStateOf(AcademicModule.Exams) }
    var examHistory by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<AcademicResult?>(null) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var query by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(LocalDate.now().toString()) }
    var units by remember { mutableStateOf("1,2") }
    var campus by remember { mutableIntStateOf(2) }
    var grade by remember { mutableStateOf((LocalDate.now().year - 2).toString()) }
    var classId by remember { mutableStateOf<Int?>(null) }
    val scope = rememberCoroutineScope()

    suspend fun request(targetClass: Int?): AcademicResult = withContext(Dispatchers.IO) {
        val client = repo.academicClient()
        when (module) {
            AcademicModule.Exams -> client.exams()
            AcademicModule.Grades -> client.grades()
            AcademicModule.Notices -> client.notices()
            AcademicModule.Rooms -> client.freeRooms(date, units.split(',', '，').mapNotNull { it.trim().toIntOrNull() }, campus)
            AcademicModule.Lessons -> client.lessons(query.trim())
            AcademicModule.Program -> client.program()
            AcademicModule.OtherExams -> client.otherExams()
            AcademicModule.Textbooks -> client.textbooks()
            AcademicModule.Classes -> targetClass?.let(client::adminclass) ?: client.adminclasses(grade.trim())
            AcademicModule.Profile -> client.profile()
        }
    }

    fun reload(targetClass: Int? = classId) {
        if (loading || needsLogin) return
        scope.launch {
            loading = true
            error = null
            try { result = request(targetClass) } catch (e: Exception) { error = e.message ?: "读取教务数据失败" }
            finally { loading = false }
        }
    }

    LaunchedEffect(module) {
        classId = null
        examHistory = false
        result = null
        error = null
        reload()
    }

    if (needsLogin) {
        Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally) {
            Text("学习助手", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(10.dp))
            Text("登录学校账号后可读取考试、成绩和更多教务数据。")
            Spacer(Modifier.height(16.dp))
            Button(onClick = onLogin) { Text("登录学校账号") }
        }
        return
    }

    Column(Modifier.fillMaxSize().padding(start = 16.dp, end = 16.dp, top = 16.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("学习助手", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                Text("考试 · 成绩 · 通知 · 学业进度", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            OutlinedButton(onClick = { reload() }, enabled = !loading) { Text("刷新") }
        }
        Spacer(Modifier.height(12.dp))
        LazyRow(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            items(AcademicModule.entries) { item ->
                if (item == module) Button(onClick = {}) { Text(item.label) }
                else OutlinedButton(onClick = { module = item }) { Text(item.label) }
            }
        }
        Spacer(Modifier.height(10.dp))
        when (module) {
            AcademicModule.Rooms -> {
                Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    OutlinedTextField(date, { date = it }, Modifier.weight(1f), label = { Text("日期") })
                    OutlinedTextField(units, { units = it }, Modifier.weight(1f), label = { Text("节次，如1,2") })
                }
                Row(Modifier.padding(vertical = 7.dp), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    OutlinedButton(onClick = { campus = 2; reload() }) { Text(if (campus == 2) "仙林 ✓" else "仙林") }
                    OutlinedButton(onClick = { campus = 3; reload() }) { Text(if (campus == 3) "福建路 ✓" else "福建路") }
                    Button(onClick = { reload() }) { Text("查询") }
                }
            }
            AcademicModule.Lessons -> Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                OutlinedTextField(query, { query = it }, Modifier.weight(1f), label = { Text("课程 / 代码 / 教师") })
                Button(onClick = { reload() }) { Text("搜索") }
            }
            AcademicModule.Classes -> Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                OutlinedTextField(grade, { grade = it }, Modifier.weight(1f), label = { Text("年级，如2024") }, enabled = classId == null)
                Button(onClick = { if (classId == null) reload() else { classId = null; reload(null) } }) { Text(if (classId == null) "搜索" else "班级列表") }
            }
            else -> Unit
        }
        result?.let { Text(it.summary, Modifier.padding(vertical = 8.dp), color = MaterialTheme.colorScheme.primary,
            style = MaterialTheme.typography.titleSmall) }
        if (module == AcademicModule.Exams && result != null) {
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (examHistory) OutlinedButton(onClick = { examHistory = false }, Modifier.weight(1f)) { Text("未结束") }
                else Button(onClick = {}, Modifier.weight(1f)) { Text("未结束") }
                if (examHistory) Button(onClick = {}, Modifier.weight(1f)) { Text("全部历史") }
                else OutlinedButton(onClick = { examHistory = true }, Modifier.weight(1f)) { Text("全部历史") }
            }
        }
        if (loading) {
            Column(Modifier.fillMaxWidth().padding(40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator()
                Spacer(Modifier.height(10.dp))
                Text("正在读取教务数据…")
            }
        } else if (error != null) {
            Card(Modifier.fillMaxWidth(), shape = RoundedCornerShape(14.dp)) {
                Column(Modifier.padding(16.dp)) {
                    Text(error ?: "", color = MaterialTheme.colorScheme.error)
                    Spacer(Modifier.height(8.dp))
                    Button(onClick = { reload() }) { Text("重试") }
                }
            }
        } else {
            val data = result
            val shown = when {
                data == null -> emptyList()
                module == AcademicModule.Exams && !examHistory -> data.items.filterNot { it.finished }
                module == AcademicModule.Exams -> data.items.asReversed()
                else -> data.items
            }
            val grouped = module == AcademicModule.Exams && examHistory && data?.groups?.isNotEmpty() == true
            LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (grouped) {
                    data.groups.forEach { group ->
                        item {
                            Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                                    Text(group.title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.SemiBold)
                                    Text("${group.items.size} 场考试", color = MaterialTheme.colorScheme.primary,
                                        style = MaterialTheme.typography.labelLarge)
                                }
                                Text(group.subtitle, Modifier.padding(top = 3.dp),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    style = MaterialTheme.typography.bodySmall)
                            }
                        }
                        items(group.items.asReversed()) { item -> AcademicCard(item, clickable = false, onClick = {}) }
                    }
                } else {
                    items(shown) { item ->
                        AcademicCard(item, module == AcademicModule.Classes, onClick = {
                            if (module == AcademicModule.Classes && item.id != null) {
                                classId = item.id
                                result = null
                                reload(item.id)
                            }
                        })
                    }
                }
                if (shown.isEmpty()) item {
                    Text(if (module == AcademicModule.Exams && !examHistory) "暂无未结束的考试" else "暂无数据",
                        Modifier.padding(24.dp))
                }
                item { Spacer(Modifier.height(100.dp)) }
            }
        }
    }
}

@Composable
private fun AcademicCard(item: AcademicEntry, clickable: Boolean, onClick: () -> Unit) {
    Card(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(14.dp), onClick = if (clickable) onClick else ({})) {
        Column(Modifier.padding(15.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                Text(item.title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold)
                if (item.badge.isNotBlank()) Text(item.badge, color = MaterialTheme.colorScheme.primary,
                    style = MaterialTheme.typography.labelLarge)
            }
            if (item.subtitle.isNotBlank()) Text(item.subtitle, Modifier.padding(top = 5.dp),
                color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            if (item.detail.isNotBlank()) Text(item.detail, Modifier.padding(top = 5.dp),
                color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
    }
}
