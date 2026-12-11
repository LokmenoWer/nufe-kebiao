package wiki.nufe.kebiao.ui

import android.widget.Toast
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.CourseSelectionClient
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.SelectionCatalog
import wiki.nufe.kebiao.data.SelectionLesson
import wiki.nufe.kebiao.data.SelectionPlan
import wiki.nufe.kebiao.data.SelectionTurn
import wiki.nufe.kebiao.data.VpnClient

@Composable
internal fun CourseSelectionScreen(onNeedHosting: () -> Unit, onOpenVpnSettings: () -> Unit = {}) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val hosted = Hosting.state(context).hosted
    var turns by remember { mutableStateOf<List<SelectionTurn>>(emptyList()) }
    var plans by remember { mutableStateOf<List<SelectionPlan>>(emptyList()) }
    var selectedTurn by remember { mutableStateOf<SelectionTurn?>(null) }
    var catalog by remember { mutableStateOf<SelectionCatalog?>(null) }
    var chosen by remember { mutableStateOf<List<Int>>(emptyList()) }
    var mode by remember { mutableStateOf("single") }
    var swapOnDrag by remember { mutableStateOf(false) }
    var draggingId by remember(selectedTurn?.id) { mutableStateOf<Int?>(null) }
    var dragOffset by remember(selectedTurn?.id) { mutableFloatStateOf(0f) }
    val choiceHeights = remember(selectedTurn?.id) { mutableStateMapOf<Int, Float>() }
    var query by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var refreshPulse by remember { mutableIntStateOf(0) }
    var confirmRun by remember { mutableStateOf<SelectionPlan?>(null) }
    var confirmCancel by remember { mutableStateOf<SelectionPlan?>(null) }
    var vpn by remember { mutableStateOf<VpnClient.Status?>(null) }

    LaunchedEffect(hosted, refreshPulse) {
        if (hosted) vpn = withContext(Dispatchers.IO) { runCatching { VpnClient.status(context) }.getOrNull() }
    }

    fun toast(text: String) = Toast.makeText(context, text, Toast.LENGTH_SHORT).show()

    suspend fun loadPlans() {
        runCatching {
            val fresh = withContext(Dispatchers.IO) { CourseSelectionClient.plans(context) }
            plans = fresh
        }
    }

    suspend fun loadOverview() {
        if (loading) return
        loading = true
        error = null
        try {
            val result = withContext(Dispatchers.IO) { CourseSelectionClient.overview(context) }
            turns = result.turns
            plans = result.plans
            if (selectedTurn != null && result.turns.none { it.id == selectedTurn?.id }) {
                selectedTurn = null
                catalog = null
            }
        } catch (e: Exception) {
            error = e.message ?: "读取选课批次失败"
        } finally {
            loading = false
        }
    }

    fun select(turn: SelectionTurn) {
        selectedTurn = turn
        catalog = null
        error = null
        val existing = plans.firstOrNull { it.turnId == turn.id && it.status in setOf("scheduled", "failed", "running", "monitoring") }
        chosen = existing?.lessons?.map { it.id }.orEmpty()
        mode = existing?.mode ?: if (turn.limitCount > 1) "multiple" else "single"
        scope.launch {
            loading = true
            try {
                catalog = withContext(Dispatchers.IO) { CourseSelectionClient.lessons(context, turn) }
            } catch (e: Exception) {
                error = e.message ?: "读取教学班失败"
            } finally {
                loading = false
            }
        }
    }

    fun moveChoice(index: Int, delta: Int) {
        val target = index + delta
        if (target !in chosen.indices) return
        chosen = chosen.toMutableList().apply {
            val item = removeAt(index)
            add(target, item)
        }
    }

    fun save() {
        val turn = selectedTurn ?: return
        if (chosen.isEmpty() || saving) return
        saving = true
        scope.launch {
            try {
                val plan = withContext(Dispatchers.IO) { CourseSelectionClient.save(context, turn, chosen, mode) }
                plans = plans.filterNot { it.id == plan.id } + plan
                toast("抢课计划已启用，服务器会到点自动执行")
            } catch (e: Exception) {
                toast(e.message ?: "保存失败")
            } finally {
                saving = false
            }
        }
    }

    LaunchedEffect(hosted, refreshPulse) {
        if (hosted) loadOverview()
    }
    LaunchedEffect(hosted) {
        if (!hosted) return@LaunchedEffect
        while (true) {
            delay(3000)
            if (plans.any { it.status in setOf("running", "monitoring") || (it.status == "scheduled" && it.nextAttemptAt != null) }) loadPlans()
        }
    }

    val activePlans = plans.filterNot { it.status == "cancelled" }
    val emptyState = hosted && turns.isEmpty() && activePlans.isEmpty() && !loading && error == null

    Column(
        Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .then(if (emptyState) Modifier else Modifier.verticalScroll(rememberScrollState()))
            .padding(horizontal = 24.dp, vertical = 24.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("抢课", fontSize = 34.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.5).sp,
                    color = MaterialTheme.colorScheme.onBackground)
                Spacer(Modifier.height(4.dp))
                Text("预设志愿，服务器到点直发选课请求。", fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (hosted) {
                TextButton(onClick = { refreshPulse++ }, enabled = !loading) { Text("刷新") }
            }
        }
        Spacer(Modifier.height(20.dp))
        if (!hosted) {
            SectionCard {
                Text("需要开启服务器托管", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                Hint("抢课由服务器在后台执行，需要有效的学校登录态。课表本机优先的使用方式不受影响。")
                Spacer(Modifier.height(12.dp))
                Button(onClick = onNeedHosting, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(16.dp)) {
                    Text("前往“我的 → 互助与同步”")
                }
            }
            Spacer(Modifier.height(110.dp))
            return@Column
        }
        vpn?.takeUnless { it.active }?.let {
            VpnShortcut(it, onOpenVpnSettings)
            Spacer(Modifier.height(12.dp))
        }
        error?.let {
            Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
            Spacer(Modifier.height(12.dp))
        }
        activePlans.forEach { plan ->
            SelectionPlanCard(
                plan = plan,
                onRun = { confirmRun = plan },
                onCancel = { confirmCancel = plan },
            )
            Spacer(Modifier.height(12.dp))
        }
        if (emptyState) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(bottom = 96.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Surface(
                    modifier = Modifier.size(64.dp),
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.1f),
                ) {
                    Column(
                        Modifier.fillMaxSize(),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.ic_nav_flash),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(28.dp),
                        )
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text("暂无可选批次", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    "学校暂未开放或当前没有对你可见的选课批次。\n开放后点击下方按钮或右上角“刷新”即可设置志愿。",
                    fontSize = 13.sp,
                    lineHeight = 19.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
                Spacer(Modifier.height(18.dp))
                Button(
                    onClick = { refreshPulse++ },
                    shape = RoundedCornerShape(16.dp),
                ) { Text("立即刷新") }
            }
            return@Column
        }
        turns.forEach { turn ->
            val active = selectedTurn?.id == turn.id
            Surface(
                modifier = Modifier.fillMaxWidth().clickable { select(turn) },
                shape = RoundedCornerShape(22.dp),
                color = if (active) MaterialTheme.colorScheme.primary.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surface,
                border = androidx.compose.foundation.BorderStroke(
                    1.dp,
                    if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline.copy(alpha = 0.75f),
                ),
            ) {
                Column(Modifier.padding(18.dp)) {
                    Text(turn.name, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface)
                    Spacer(Modifier.height(5.dp))
                    Hint(if (turn.startText.isNotEmpty()) turn.startText else selectionTime(turn.startAt))
                    if (turn.rules.isNotEmpty()) {
                        Spacer(Modifier.height(3.dp))
                        Hint(turn.rules.joinToString("；"))
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
        }
        if (loading) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                CircularProgressIndicator()
            }
            Spacer(Modifier.height(12.dp))
        }
        catalog?.let { data ->
            Spacer(Modifier.height(8.dp))
            SectionCard {
                val existing = plans.firstOrNull { it.turnId == data.turn.id && it.status in setOf("running", "monitoring", "success") }
                Text("设置志愿顺序", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(12.dp))
                SelectionModeSwitch(mode = mode, enabled = existing == null, onModeChange = { mode = it })
                Spacer(Modifier.height(10.dp))
                Hint(if (mode == "multiple") {
                    "本批次最多选 ${data.turn.limitCount} 门，可排 1–10 个志愿。按顺序尝试，未选中就看下一项，达到限选门数即完成。"
                } else {
                    "按志愿顺序尝试，抢到 1 门即完成；未选中才尝试下一项。"
                })
                Spacer(Modifier.height(12.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("已排 ${chosen.size} / 10 个志愿", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f))
                    TextButton(onClick = { swapOnDrag = !swapOnDrag }) {
                        Text(if (swapOnDrag) "拖动：互换" else "拖动：插入", fontSize = 12.sp)
                    }
                }
                Spacer(Modifier.height(8.dp))
                if (chosen.isEmpty()) Hint("从下方课程列表加入志愿")
                chosen.forEachIndexed { index, id ->
                    val lesson = data.lessons.firstOrNull { it.id == id }
                        ?: plans.flatMap { it.lessons }.firstOrNull { it.id == id }
                    if (lesson != null) {
                        val dragging = draggingId == id
                        Surface(
                            modifier = Modifier
                                .fillMaxWidth()
                                .onSizeChanged { choiceHeights[id] = it.height.toFloat() }
                                .zIndex(if (dragging) 1f else 0f)
                                .graphicsLayer { translationY = if (dragging) dragOffset else 0f },
                            shape = RoundedCornerShape(14.dp),
                            color = if (dragging) MaterialTheme.colorScheme.primary.copy(alpha = 0.08f) else MaterialTheme.colorScheme.surface,
                            border = androidx.compose.foundation.BorderStroke(
                                1.dp,
                                if (dragging) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline.copy(alpha = 0.5f),
                            ),
                            shadowElevation = if (dragging) 8.dp else 0.dp,
                        ) {
                            Row(Modifier.padding(horizontal = 8.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    "↕",
                                    fontSize = 18.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier
                                        .semantics { contentDescription = "拖拽调整志愿顺序" }
                                        .pointerInput(id, existing == null) {
                                            if (existing != null) return@pointerInput
                                            val spacing = 6.dp.toPx()
                                            detectDragGestures(
                                                onDragStart = {
                                                    draggingId = id
                                                    dragOffset = 0f
                                                },
                                                onDragEnd = {
                                                    val from = chosen.indexOf(id)
                                                    var target = from
                                                    var remaining = dragOffset
                                                    while (from >= 0) {
                                                        val direction = if (remaining > 0) 1 else -1
                                                        val next = target + direction
                                                        val neighbor = chosen.getOrNull(next) ?: break
                                                        val distance = (choiceHeights[neighbor] ?: break) + spacing
                                                        if (kotlin.math.abs(remaining) < distance / 2) break
                                                        remaining -= direction * distance
                                                        target = next
                                                    }
                                                    if (from >= 0 && target != from) {
                                                        chosen = chosen.toMutableList().apply {
                                                            if (swapOnDrag) {
                                                                val source = this[from]
                                                                this[from] = this[target]
                                                                this[target] = source
                                                            } else {
                                                                removeAt(from)
                                                                add(target, id)
                                                            }
                                                        }
                                                    }
                                                    draggingId = null
                                                    dragOffset = 0f
                                                },
                                                onDragCancel = {
                                                    draggingId = null
                                                    dragOffset = 0f
                                                },
                                            ) { change, amount ->
                                                change.consume()
                                                dragOffset += amount.y
                                            }
                                        }
                                        .padding(horizontal = 4.dp, vertical = 12.dp),
                                )
                                Surface(
                                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.12f),
                                    contentColor = MaterialTheme.colorScheme.primary,
                                    shape = RoundedCornerShape(50),
                                ) {
                                    Text("${index + 1}", fontSize = 12.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp))
                                }
                                Spacer(Modifier.width(8.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(lesson.name, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(
                                        lesson.teachers.joinToString("、").ifEmpty { "教师待定" },
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = MaterialTheme.colorScheme.onSurface,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        listOf(lesson.code, lesson.courseName, lesson.time, lesson.campus).filter { it.isNotEmpty() }.joinToString(" · "),
                                        fontSize = 10.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                                TextButton(onClick = { moveChoice(index, -1) }, enabled = index > 0) { Text("↑") }
                                TextButton(onClick = { moveChoice(index, 1) }, enabled = index < chosen.lastIndex) { Text("↓") }
                                TextButton(onClick = { chosen = chosen.filterNot { it == id } }) { Text("移除") }
                            }
                        }
                        Spacer(Modifier.height(6.dp))
                    }
                }
                Button(
                    onClick = ::save,
                    enabled = chosen.isNotEmpty() && !saving && existing == null,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                    shape = RoundedCornerShape(16.dp),
                ) { Text(if (saving) "正在验证并保存…" else "保存并启用抢课") }
            }
            Spacer(Modifier.height(14.dp))
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                label = { Text("搜索课程、教师、上课时间") },
                shape = RoundedCornerShape(16.dp),
            )
            Spacer(Modifier.height(12.dp))
            val filtered = data.lessons.filter { lesson ->
                query.isBlank() || listOf(lesson.name, lesson.courseName, lesson.code, lesson.time, lesson.teachers.joinToString(" "))
                    .joinToString(" ").contains(query.trim(), ignoreCase = true)
            }
            if (filtered.isEmpty()) Hint("没有匹配的教学班")
            filtered.forEach { lesson ->
                SelectionLessonRow(
                    lesson = lesson,
                    rank = chosen.indexOf(lesson.id).let { if (it < 0) null else it + 1 },
                    canAdd = chosen.size < 10,
                    onAdd = { if (!chosen.contains(lesson.id) && chosen.size < 10) chosen = chosen + lesson.id },
                )
                Spacer(Modifier.height(8.dp))
            }
            if (data.truncated) Hint("课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。")
        }
        Spacer(Modifier.height(110.dp))
    }

    confirmRun?.let { plan ->
        AlertDialog(
            onDismissRequest = { confirmRun = null },
            title = { Text("立即提交选课请求？") },
            text = {
                Text(if (plan.mode == "multiple") {
                    "将按 1–${plan.lessons.size} 志愿顺序尝试，达到本批次限选 ${plan.limitCount ?: plan.targetCount} 门即完成；已选中的志愿会保留。"
                } else {
                    "将从第一志愿“${plan.lessons.firstOrNull()?.name ?: "未设置"}”开始直接提交；未选中时按顺序尝试后续志愿。"
                })
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmRun = null
                    scope.launch {
                        try {
                            val result = withContext(Dispatchers.IO) { CourseSelectionClient.run(context, plan) }
                            plans = plans.filterNot { it.id == result.id } + result
                            toast("已开始提交选课请求")
                        } catch (e: Exception) {
                            toast(e.message ?: "执行失败")
                        }
                    }
                }) { Text("立即抢课") }
            },
            dismissButton = { TextButton(onClick = { confirmRun = null }) { Text("取消") } },
        )
    }
    confirmCancel?.let { plan ->
        AlertDialog(
            onDismissRequest = { confirmCancel = null },
            title = { Text("取消这个抢课计划？") },
            text = { Text(plan.turnName) },
            confirmButton = {
                TextButton(onClick = {
                    confirmCancel = null
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) { CourseSelectionClient.cancel(context, plan) }
                            plans = plans.filterNot { it.id == plan.id }
                            if (selectedTurn?.id == plan.turnId) chosen = emptyList()
                        } catch (e: Exception) {
                            toast(e.message ?: "取消失败")
                        }
                    }
                }) { Text("取消计划") }
            },
            dismissButton = { TextButton(onClick = { confirmCancel = null }) { Text("保留") } },
        )
    }
}

@Composable
private fun SelectionModeSwitch(mode: String, enabled: Boolean, onModeChange: (String) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("single" to "单门", "multiple" to "多门志愿").forEach { (value, label) ->
            val active = mode == value
            Surface(
                modifier = Modifier.weight(1f),
                shape = RoundedCornerShape(14.dp),
                color = if (active) MaterialTheme.colorScheme.primary.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surface,
                border = androidx.compose.foundation.BorderStroke(
                    1.dp,
                    if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
                ),
            ) {
                TextButton(
                    onClick = { onModeChange(value) },
                    enabled = enabled,
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    Text(
                        label,
                        color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                    )
                }
            }
        }
    }
}

@Composable
private fun VpnShortcut(vpn: VpnClient.Status, onOpen: () -> Unit) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surface,
        border = androidx.compose.foundation.BorderStroke(
            1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
        ),
    ) {
        Row(
            Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    when {
                        vpn.enabled -> "学校 VPN 已启用"
                        vpn.loggedIn -> "学校 VPN 已登录 · 当前直连"
                        else -> "学校 VPN 未登录"
                    },
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                )
                Text(
                    when {
                        vpn.enabled -> "刷新与抢课都经 VPN 隧道访问教务系统。"
                        vpn.loggedIn -> "内网选课时请到设置里启用 VPN 通道。"
                        else -> "学校限制内网访问时，请先登录学校 VPN。"
                    },
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            TextButton(onClick = onOpen) { Text("设置", fontSize = 12.sp) }
        }
    }
}

@Composable
private fun SelectionPlanCard(plan: SelectionPlan, onRun: () -> Unit, onCancel: () -> Unit) {
    val now = System.currentTimeMillis() / 1000.0
    val canRun = plan.status in setOf("scheduled", "failed") && plan.startAt <= now && now <= plan.endAt
    val selectedIds = plan.selectedLessonIds.toSet() + listOfNotNull(plan.selectedLessonId)
    val status = when {
        plan.mode == "multiple" && selectedIds.isNotEmpty() && plan.status in setOf("scheduled", "running") ->
            "已选 ${selectedIds.size} / ${plan.limitCount ?: plan.targetCount} 门 · 继续"
        plan.status == "failed" && selectedIds.isNotEmpty() -> "部分选中"
        plan.status == "scheduled" && plan.nextAttemptAt != null -> "等待自动重试"
        else -> selectionStatus(plan.status)
    }
    SectionCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(plan.turnName, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            Tag(
                status,
                if (plan.status == "failed") WarmOrange else MaterialTheme.colorScheme.primary,
            )
        }
        Spacer(Modifier.height(5.dp))
        Hint("${selectionTime(plan.startAt)} 开始 · 第 ${plan.attempts} 次执行")
        plan.nextAttemptAt?.let {
            Spacer(Modifier.height(4.dp))
            Text("将于 ${selectionTime(it)} 自动重试，无需保持 App 在线", color = MaterialTheme.colorScheme.primary, fontSize = 12.sp)
        }
        Spacer(Modifier.height(7.dp))
        plan.lessons.forEachIndexed { index, lesson ->
            Text(
                "${index + 1}. ${lesson.name}" + if (lesson.id in selectedIds) "（已选中）" else "",
                fontSize = 12.sp,
                color = if (lesson.id in selectedIds) SuccessGreen else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (plan.resultText.isNotEmpty()) {
            Spacer(Modifier.height(5.dp))
            Text(plan.resultText, color = SuccessGreen, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        }
        if (plan.lastError.isNotEmpty()) {
            Spacer(Modifier.height(5.dp))
            Text(plan.lastError, color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
        }
        if (plan.status in setOf("scheduled", "failed", "monitoring")) {
            Spacer(Modifier.height(8.dp))
            Row {
                if (plan.status in setOf("scheduled", "failed")) {
                    TextButton(onClick = onRun, enabled = canRun) { Text(if (plan.status == "failed") "重试" else "立即抢课") }
                    Spacer(Modifier.width(8.dp))
                }
                TextButton(onClick = onCancel) { Text("取消计划") }
            }
        }
    }
}

@Composable
private fun SelectionLessonRow(lesson: SelectionLesson, rank: Int?, canAdd: Boolean, onAdd: () -> Unit) {
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surface,
        border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)),
    ) {
        Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(lesson.name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Text("${lesson.code} · ${lesson.courseName}", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(3.dp))
                Text(
                    "${lesson.teachers.joinToString("、").ifEmpty { "教师待定" }} · ${lesson.time.ifEmpty { "时间待定" }}",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    lesson.campus + (lesson.limitCount?.let { " · 容量 $it" } ?: ""),
                    fontSize = 10.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.width(8.dp))
            TextButton(onClick = onAdd, enabled = !lesson.selected && rank == null && canAdd) {
                Text(when {
                    lesson.selected -> "教务已选"
                    rank != null -> "第 $rank 志愿"
                    else -> "加入志愿"
                }, fontSize = 12.sp)
            }
        }
    }
}

private fun selectionStatus(status: String) = when (status) {
    "scheduled" -> "待到点执行"
    "running" -> "正在抢课"
    "monitoring" -> "监控第一志愿"
    "success" -> "选课成功"
    "failed" -> "执行失败"
    "cancelled" -> "已取消"
    else -> status
}

private fun selectionTime(timestamp: Double): String =
    SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA).format(Date((timestamp * 1000).toLong()))
