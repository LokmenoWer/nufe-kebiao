package wiki.nufe.kebiao.ui

import androidx.activity.compose.BackHandler
import android.view.HapticFeedbackConstants
import android.widget.Toast
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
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
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.compose.ui.zIndex
import kotlin.math.abs
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.CancellationException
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
internal fun CourseSelectionScreen(
    onNeedHosting: () -> Unit,
    onOpenVpnSettings: () -> Unit = {},
    onCreatingChange: (Boolean) -> Unit = {},
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val hosted = Hosting.state(context).hosted
    val initialOverview = remember(hosted) {
        if (hosted) CourseSelectionClient.cachedOverview else {
            CourseSelectionClient.clearCache()
            null
        }
    }
    var turns by remember { mutableStateOf(initialOverview?.turns.orEmpty()) }
    var plans by remember { mutableStateOf(initialOverview?.plans.orEmpty()) }
    var hasLoaded by remember { mutableStateOf(initialOverview != null) }
    var selectedTurn by remember { mutableStateOf<SelectionTurn?>(null) }
    var catalog by remember { mutableStateOf<SelectionCatalog?>(null) }
    var mode by remember { mutableStateOf("single") }
    var chosen by remember { mutableStateOf<List<Int>>(emptyList()) }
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
    var detailLesson by remember { mutableStateOf<SelectionLesson?>(null) }
    var vpn by remember { mutableStateOf(if (hosted) CourseSelectionClient.cachedVpn else null) }
    // 「新建计划」是主页上的二级页面：进入时隐藏底部导航，系统返回键回到计划列表。
    var creating by remember { mutableStateOf(false) }
    var editingPlan by remember { mutableStateOf<SelectionPlan?>(null) }
    var lessonPage by remember { mutableIntStateOf(0) }
    var pageDir by remember { mutableIntStateOf(1) }

    fun clearSelection() {
        selectedTurn = null
        catalog = null
        chosen = emptyList()
        query = ""
        lessonPage = 0
        detailLesson = null
        editingPlan = null
    }

    fun closeCreator() {
        creating = false
        clearSelection()
    }

    fun handleBack() {
        if (selectedTurn != null && editingPlan == null) clearSelection() else closeCreator()
    }

    BackHandler(enabled = creating) { handleBack() }
    LaunchedEffect(creating) { onCreatingChange(creating) }
    DisposableEffect(Unit) { onDispose { onCreatingChange(false) } }

    LaunchedEffect(hosted, refreshPulse) {
        if (hosted) {
            val fresh = withContext(Dispatchers.IO) { runCatching { VpnClient.status(context) }.getOrNull() }
            if (fresh != null) {
                vpn = fresh
                CourseSelectionClient.cachedVpn = fresh
            }
        }
    }

    fun toast(text: String) = Toast.makeText(context, text, Toast.LENGTH_SHORT).show()

    suspend fun loadPlans() {
        runCatching {
            val fresh = withContext(Dispatchers.IO) { CourseSelectionClient.plans(context) }
            plans = fresh
            CourseSelectionClient.cachedOverview = CourseSelectionClient.Overview(turns, fresh)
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
            hasLoaded = true
            CourseSelectionClient.cachedOverview = result
            if (selectedTurn != null && result.turns.none { it.id == selectedTurn?.id }) {
                selectedTurn = null
                catalog = null
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            error = e.message ?: "读取选课批次失败"
        } finally {
            loading = false
        }
    }

    fun select(turn: SelectionTurn, initialChoices: List<Int>? = null) {
        if (selectedTurn?.id == turn.id && initialChoices == null) {
            clearSelection()
            return
        }
        selectedTurn = turn
        catalog = null
        error = null
        lessonPage = 0
        val existing = plans.firstOrNull { it.turnId == turn.id && it.status in setOf("scheduled", "failed", "running", "monitoring") }
        chosen = initialChoices ?: existing?.lessons?.map { it.id }.orEmpty()
        mode = existing?.mode ?: if (turn.limitCount > 1) "multiple" else "single"
        scope.launch {
            loading = true
            try {
                catalog = withContext(Dispatchers.IO) { CourseSelectionClient.lessons(context, turn) }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                error = e.message ?: "读取教学班失败"
            } finally {
                loading = false
            }
        }
    }

    fun moveChoiceTo(fromIndex: Int, toIndex: Int) {
        if (fromIndex !in chosen.indices || toIndex !in chosen.indices || fromIndex == toIndex) return
        chosen = chosen.toMutableList().apply {
            val item = removeAt(fromIndex)
            add(toIndex, item)
        }
    }

    fun editPlan(plan: SelectionPlan) {
        val match = turns.firstOrNull { it.id == plan.turnId }
        if (match == null) {
            toast("当前选课批次已关闭或不可编辑")
            return
        }
        editingPlan = plan
        creating = true
        select(match, initialChoices = plan.lessons.map { it.id })
        mode = plan.mode
    }

    fun save() {
        val turn = selectedTurn ?: return
        if (chosen.isEmpty() || saving) return
        saving = true
        scope.launch {
            try {
                val plan = withContext(Dispatchers.IO) { CourseSelectionClient.save(context, turn, chosen, mode) }
                plans = plans.filterNot { it.id == plan.id || it.turnId == plan.turnId } + plan
                CourseSelectionClient.cachedOverview = CourseSelectionClient.Overview(turns, plans)
                toast("抢课计划已启用，服务器会到点自动执行")
                closeCreator()
            } catch (e: Exception) {
                if (e is CancellationException) throw e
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

    Box(Modifier.fillMaxSize()) {
        AnimatedContent(
            targetState = creating,
            modifier = Modifier.fillMaxSize(),
            transitionSpec = {
                (slideInHorizontally(tween(360, easing = QuadraticEaseInOut)) { if (targetState) it / 5 else -it / 5 } +
                    fadeIn(tween(180))) togetherWith
                    (slideOutHorizontally(tween(300, easing = QuadraticEaseInOut)) { if (targetState) -it / 5 else it / 5 } +
                        fadeOut(tween(160)))
            },
            label = "selection-page",
        ) { inCreator ->
            val showSkeleton = hosted && !hasLoaded && error == null
            val emptyState = if (inCreator) {
                hosted && hasLoaded && turns.isEmpty() && error == null
            } else {
                hosted && hasLoaded && activePlans.isEmpty() && error == null
            }
            Column(
                Modifier
                    .fillMaxSize()
                    .safeDrawingPadding()
                    .then(if (emptyState) Modifier else Modifier.verticalScroll(rememberScrollState()))
                    .padding(horizontal = 24.dp, vertical = 24.dp),
            ) {
                if (inCreator) {
                    Row(
                        modifier = Modifier.clickable { handleBack() }.padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.ic_chevron_right),
                            contentDescription = "返回",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp).graphicsLayer { rotationZ = 180f },
                        )
                        Spacer(Modifier.width(4.dp))
                        Text("返回", fontSize = 15.sp, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Medium)
                    }
                    Spacer(Modifier.height(8.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            if (editingPlan != null) "修改计划" else "新建计划",
                            fontSize = 34.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = (-0.5).sp,
                            color = MaterialTheme.colorScheme.onBackground,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = { refreshPulse++ }, enabled = !loading) { Text(if (loading) "刷新中…" else "刷新") }
                    }
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                "抢课",
                                fontSize = 34.sp,
                                fontWeight = FontWeight.Bold,
                                letterSpacing = (-0.5).sp,
                                color = MaterialTheme.colorScheme.onBackground,
                            )
                            Spacer(Modifier.height(4.dp))
                            Text("预设志愿，服务器到点直发选课请求。", fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (hosted) {
                            TextButton(onClick = { refreshPulse++ }, enabled = !loading) { Text(if (loading) "刷新中…" else "刷新") }
                        }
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
                            Text("前往“我的 → 设置 → 互助与同步”")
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
                if (showSkeleton) {
                    SelectionSkeleton()
                    Spacer(Modifier.height(110.dp))
                    return@Column
                }
                if (!inCreator) {
                    activePlans.forEach { plan ->
                        SelectionPlanCard(
                            plan = plan,
                            onClick = { editPlan(plan) },
                            onRun = { confirmRun = plan },
                            onCancel = { confirmCancel = plan },
                        )
                        Spacer(Modifier.height(12.dp))
                    }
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
                        Text(if (inCreator) "暂无可选批次" else "还没有抢课计划", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(6.dp))
                        Text(
                            if (inCreator) "学校暂未开放或当前没有对你可见的选课批次。\n开放后点击下方按钮或右上角“刷新”即可设置志愿。"
                            else "点击右下角“+新建计划”，选择批次并设置志愿。",
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(Modifier.height(18.dp))
                        if (inCreator) {
                            Button(
                                onClick = { refreshPulse++ },
                                enabled = !loading,
                                shape = RoundedCornerShape(16.dp),
                            ) { Text(if (loading) "刷新中…" else "立即刷新") }
                        }
                    }
                    return@Column
                }
                if (!inCreator) {
                    Spacer(Modifier.height(110.dp))
                    return@Column
                }
                AnimatedContent(
                    targetState = selectedTurn?.id,
                    transitionSpec = {
                        (slideInVertically(tween(360, easing = QuadraticEaseInOut)) { if (targetState != null) it / 4 else -it / 4 } +
                            fadeIn(tween(180))) togetherWith
                            (slideOutVertically(tween(280, easing = QuadraticEaseInOut)) { if (targetState != null) -it / 4 else it / 4 } +
                                fadeOut(tween(140)))
                    },
                    label = "turn-picker",
                ) { activeTurnId ->
                    val visibleTurns = activeTurnId?.let { id -> turns.filter { it.id == id } } ?: turns
                    Column {
                        visibleTurns.forEach { turn ->
                            val active = activeTurnId == turn.id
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
                                    Text(
                                        turn.name,
                                        fontSize = 16.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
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
                    }
                }
                if (loading) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                        CircularProgressIndicator()
                    }
                    Spacer(Modifier.height(12.dp))
                }
                AnimatedVisibility(
                    visible = catalog != null,
                    enter = fadeIn(tween(340, easing = QuadraticEaseInOut)),
                    exit = fadeOut(tween(220, easing = QuadraticEaseInOut)),
                ) {
                    catalog?.let { data ->
                        Column {
                            Spacer(Modifier.height(4.dp))
                            SectionCard {
                                val existing = plans.firstOrNull { it.turnId == data.turn.id && it.status in setOf("running", "monitoring", "success") }
                                Text("设置志愿顺序", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                                Spacer(Modifier.height(10.dp))
                                SelectionModeSwitch(mode = mode, enabled = existing == null, onModeChange = { mode = it })
                                Spacer(Modifier.height(8.dp))
                                Hint(if (mode == "multiple") {
                                    "本批次限选 ${data.turn.limitCount} 门 · 按序提交抢课，最多十项，长按调整。"
                                } else {
                                    "按序提交抢课，最多十项，长按调整。"
                                })
                                Spacer(Modifier.height(12.dp))
                                PriorityChoicesList(
                                    chosen = chosen,
                                    editable = existing == null,
                                    resolveLesson = { id ->
                                        data.lessons.firstOrNull { it.id == id }
                                            ?: plans.flatMap { it.lessons }.firstOrNull { it.id == id }
                                    },
                                    onInspect = { detailLesson = it },
                                    onMoveTo = ::moveChoiceTo,
                                    onRemove = { id -> chosen = chosen.filterNot { it == id } },
                                )
                                Button(
                                    onClick = ::save,
                                    enabled = chosen.isNotEmpty() && !saving && existing == null,
                                    modifier = Modifier.fillMaxWidth().height(48.dp),
                                    shape = RoundedCornerShape(16.dp),
                                ) {
                                    Text(
                                        when {
                                            saving -> "正在验证并保存…"
                                            existing != null -> "计划正在执行或已完成，不可修改"
                                            editingPlan != null -> "重新提交抢课计划"
                                            else -> "保存并启用抢课"
                                        },
                                    )
                                }
                            }
                            Spacer(Modifier.height(14.dp))
                            OutlinedTextField(
                                value = query,
                                onValueChange = {
                                    query = it
                                    lessonPage = 0
                                },
                                modifier = Modifier.fillMaxWidth(),
                                singleLine = true,
                                label = { Text("搜索课程、教师、上课时间") },
                                shape = RoundedCornerShape(16.dp),
                            )
                            Spacer(Modifier.height(10.dp))
                            val filtered = data.lessons.filter { lesson ->
                                query.isBlank() || listOf(lesson.name, lesson.courseName, lesson.code, lesson.time, lesson.teachers.joinToString(" "))
                                    .joinToString(" ").contains(query.trim(), ignoreCase = true)
                            }
                            if (filtered.isEmpty()) {
                                Hint("没有匹配的教学班")
                            } else {
                                val pageSize = 10
                                val totalPages = ((filtered.size + pageSize - 1) / pageSize).coerceAtLeast(1)
                                val currentPage = lessonPage.coerceIn(0, totalPages - 1)
                                if (filtered.size > pageSize) {
                                    LessonPagerBar(
                                        currentPage = currentPage,
                                        totalPages = totalPages,
                                        totalItems = filtered.size,
                                        onSelect = { next ->
                                            pageDir = if (next > currentPage) 1 else -1
                                            lessonPage = next
                                        },
                                    )
                                    Spacer(Modifier.height(6.dp))
                                }
                                AnimatedContent(
                                    targetState = currentPage,
                                    transitionSpec = {
                                        (slideInHorizontally(
                                            animationSpec = tween(360, easing = QuadraticEaseInOut),
                                            initialOffsetX = { it * pageDir },
                                        ) + fadeIn(tween(160))) togetherWith
                                            (slideOutHorizontally(
                                                animationSpec = tween(300, easing = QuadraticEaseInOut),
                                                targetOffsetX = { -it * pageDir },
                                            ) + fadeOut(tween(140)))
                                    },
                                    label = "lesson-page",
                                ) { targetPage ->
                                    val pageItems = filtered.drop(targetPage * pageSize).take(pageSize)
                                    Column {
                                        pageItems.forEach { lesson ->
                                            SelectionLessonRow(
                                                lesson = lesson,
                                                rank = chosen.indexOf(lesson.id).let { if (it < 0) null else it + 1 },
                                                canAdd = chosen.size < 10,
                                                onClick = { detailLesson = lesson },
                                                onAdd = { if (!chosen.contains(lesson.id) && chosen.size < 10) chosen = chosen + lesson.id },
                                            )
                                            Spacer(Modifier.height(8.dp))
                                        }
                                    }
                                }
                            }
                            if (data.truncated) Hint("课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。")
                        }
                    }
                }
                Spacer(Modifier.height(36.dp))
            }
        }
        AnimatedVisibility(
            visible = hosted && !creating,
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .navigationBarsPadding()
                .padding(end = 24.dp, bottom = 92.dp),
            enter = fadeIn(tween(260)) + scaleIn(tween(320, easing = QuadraticEaseInOut), initialScale = 0.92f),
            exit = fadeOut(tween(180)) + scaleOut(tween(220, easing = QuadraticEaseInOut), targetScale = 0.92f),
        ) {
            Button(
                onClick = {
                    creating = true
                    if (!loading) refreshPulse++
                },
                modifier = Modifier.height(48.dp),
                shape = RoundedCornerShape(16.dp),
            ) { Text("+ 新建计划", fontSize = 14.sp, fontWeight = FontWeight.Medium) }
        }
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
                            CourseSelectionClient.cachedOverview = CourseSelectionClient.Overview(turns, plans)
                            toast("已开始提交选课请求")
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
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
                            CourseSelectionClient.cachedOverview = CourseSelectionClient.Overview(turns, plans)
                            if (selectedTurn?.id == plan.turnId) chosen = emptyList()
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            toast(e.message ?: "取消失败")
                        }
                    }
                }) { Text("取消计划") }
            },
            dismissButton = { TextButton(onClick = { confirmCancel = null }) { Text("保留") } },
        )
    }
    detailLesson?.let { lesson ->
        val rank = chosen.indexOf(lesson.id).let { if (it < 0) null else it + 1 }
        SelectionLessonDetailDialog(lesson = lesson, rank = rank, onDismiss = { detailLesson = null })
    }
}

@Composable
private fun PriorityChoicesList(
    chosen: List<Int>,
    editable: Boolean = true,
    resolveLesson: (Int) -> SelectionLesson?,
    onInspect: (SelectionLesson) -> Unit,
    onMoveTo: (Int, Int) -> Unit,
    onRemove: (Int) -> Unit,
) {
    val view = LocalView.current
    val density = LocalDensity.current
    val gapPx = with(density) { 8.dp.toPx() }
    val popupGapPx = with(density) { 6.dp.roundToPx() }
    val edgeMarginPx = with(density) { 16.dp.roundToPx() }
    val currentChosen by rememberUpdatedState(chosen)
    val currentOnInspect by rememberUpdatedState(onInspect)
    val currentOnMoveTo by rememberUpdatedState(onMoveTo)
    val currentOnRemove by rememberUpdatedState(onRemove)
    var draggingId by remember { mutableStateOf<Int?>(null) }
    var dragOffsetY by remember { mutableFloatStateOf(0f) }
    var menuId by remember { mutableStateOf<Int?>(null) }
    var menuAlignRight by remember { mutableStateOf(false) }
    var confirmDeleteId by remember { mutableStateOf<Int?>(null) }
    val itemHeights = remember { mutableMapOf<Int, Float>() }

    Column {
        chosen.forEachIndexed { index, id ->
            val lesson = resolveLesson(id) ?: return@forEachIndexed
            key(id) {
                val isDragging = draggingId == id
                val scale by animateFloatAsState(
                    targetValue = if (isDragging) 1.04f else 1f,
                    animationSpec = spring(dampingRatio = 0.65f, stiffness = 420f),
                    label = "choice-scale",
                )
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 8.dp)
                        .zIndex(if (isDragging) 1f else 0f)
                        .onSizeChanged { itemHeights[id] = it.height.toFloat() }
                        .pointerInput(id) {
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                val downPos = down.position
                                val touchSlop = viewConfiguration.touchSlop
                                val longPress = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull { it.id == down.id } ?: return@withTimeoutOrNull false
                                        if (!change.pressed) return@withTimeoutOrNull true
                                        if ((change.position - downPos).getDistance() > touchSlop) return@withTimeoutOrNull false
                                    }
                                    @Suppress("UNREACHABLE_CODE")
                                    false
                                }
                                when (longPress) {
                                    true -> {
                                        down.consume()
                                        currentOnInspect(lesson)
                                    }
                                    false -> Unit
                                    null -> if (editable) {
                                        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                                        menuAlignRight = downPos.x >= size.width / 2f
                                        menuId = id
                                        var accY = 0f
                                        var isNowDragging = false
                                        while (true) {
                                            val event = awaitPointerEvent()
                                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                            if (!change.pressed) {
                                                draggingId = null
                                                dragOffsetY = 0f
                                                break
                                            }
                                            val dy = change.positionChange().y
                                            if (!isNowDragging) {
                                                accY += dy
                                                if (abs(accY) > touchSlop) {
                                                    isNowDragging = true
                                                    menuId = null
                                                    draggingId = id
                                                    dragOffsetY = accY
                                                    change.consume()
                                                }
                                            } else {
                                                change.consume()
                                                dragOffsetY += dy
                                                val list = currentChosen
                                                val currentIdx = list.indexOf(id)
                                                val step = (itemHeights[id] ?: 120f) + gapPx
                                                val threshold = step * 0.55f
                                                if (currentIdx > 0 && dragOffsetY < -threshold) {
                                                    currentOnMoveTo(currentIdx, currentIdx - 1)
                                                    dragOffsetY += step
                                                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                                } else if (currentIdx in 0 until list.lastIndex && dragOffsetY > threshold) {
                                                    currentOnMoveTo(currentIdx, currentIdx + 1)
                                                    dragOffsetY -= step
                                                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                                }
                                            }
                                        }
                                    } else Unit
                                }
                            }
                        },
                ) {
                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .graphicsLayer {
                                translationY = if (isDragging) dragOffsetY else 0f
                                scaleX = scale
                                scaleY = scale
                            },
                        shape = RoundedCornerShape(14.dp),
                        color = if (isDragging) MaterialTheme.colorScheme.surface else MaterialTheme.colorScheme.background,
                        shadowElevation = if (isDragging) 8.dp else 0.dp,
                        border = if (isDragging) {
                            androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.7f))
                        } else null,
                    ) {
                        Row(
                            Modifier.padding(horizontal = 10.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Surface(
                                color = MaterialTheme.colorScheme.primary.copy(alpha = 0.12f),
                                contentColor = MaterialTheme.colorScheme.primary,
                                shape = RoundedCornerShape(50),
                            ) {
                                Text(
                                    "${index + 1}",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                                )
                            }
                            Spacer(Modifier.width(10.dp))
                            Column(Modifier.weight(1f)) {
                                Text(
                                    lesson.name,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    lesson.time,
                                    fontSize = 10.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }

                    if (menuId == id) {
                        val positionProvider = remember(menuAlignRight, popupGapPx, edgeMarginPx) {
                            object : PopupPositionProvider {
                                override fun calculatePosition(
                                    anchorBounds: IntRect,
                                    windowSize: IntSize,
                                    layoutDirection: LayoutDirection,
                                    popupContentSize: IntSize,
                                ): IntOffset {
                                    val rawX = if (menuAlignRight) {
                                        anchorBounds.right - popupContentSize.width
                                    } else {
                                        anchorBounds.left
                                    }
                                    val maxX = (windowSize.width - popupContentSize.width - edgeMarginPx).coerceAtLeast(edgeMarginPx)
                                    val x = rawX.coerceIn(edgeMarginPx, maxX)
                                    val y = (anchorBounds.top - popupContentSize.height - popupGapPx).coerceAtLeast(edgeMarginPx)
                                    return IntOffset(x, y)
                                }
                            }
                        }
                        Popup(
                            popupPositionProvider = positionProvider,
                            onDismissRequest = { menuId = null },
                            properties = PopupProperties(focusable = true),
                        ) {
                            Surface(
                                modifier = Modifier.width(132.dp),
                                shape = RoundedCornerShape(16.dp),
                                color = MaterialTheme.colorScheme.surface,
                                shadowElevation = 12.dp,
                                border = androidx.compose.foundation.BorderStroke(
                                    1.dp,
                                    MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
                                ),
                            ) {
                                Column {
                                    val canPinTop = index > 0
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .alpha(if (canPinTop) 1f else 0.45f)
                                            .clickable(enabled = canPinTop) {
                                                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                                menuId = null
                                                currentOnMoveTo(index, 0)
                                            }
                                            .padding(horizontal = 16.dp, vertical = 12.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text("置顶", fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                    }
                                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.55f))
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clickable {
                                                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                                menuId = null
                                                confirmDeleteId = id
                                            }
                                            .padding(horizontal = 16.dp, vertical = 12.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text(
                                            "删除",
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Medium,
                                            color = MaterialTheme.colorScheme.error,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    confirmDeleteId?.let { targetId ->
        val lesson = resolveLesson(targetId)
        AlertDialog(
            onDismissRequest = { confirmDeleteId = null },
            title = { Text("确认删除") },
            text = { Text("确认将“${lesson?.name ?: "该志愿"}”从志愿列表中移除吗？") },
            confirmButton = {
                TextButton(onClick = {
                    confirmDeleteId = null
                    currentOnRemove(targetId)
                }) { Text("删除", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmDeleteId = null }) { Text("取消") } },
        )
    }
}

@Composable
private fun LessonPagerBar(
    currentPage: Int,
    totalPages: Int,
    totalItems: Int,
    onSelect: (Int) -> Unit,
) {
    val windowStart = (currentPage - 2).coerceIn(0, (totalPages - 5).coerceAtLeast(0))
    val windowEnd = (windowStart + 4).coerceAtMost(totalPages - 1)
    Column(
        modifier = Modifier.fillMaxWidth().padding(top = 2.dp, bottom = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = { onSelect(currentPage - 1) }, enabled = currentPage > 0) {
                Text("上一页", fontSize = 12.sp)
            }
            for (page in windowStart..windowEnd) {
                val active = page == currentPage
                Surface(
                    modifier = Modifier.padding(horizontal = 3.dp).clickable(enabled = !active) { onSelect(page) },
                    shape = RoundedCornerShape(10.dp),
                    color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surface,
                    border = androidx.compose.foundation.BorderStroke(
                        1.dp,
                        if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
                    ),
                ) {
                    Text(
                        "${page + 1}",
                        fontSize = 12.sp,
                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (active) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
            }
            TextButton(onClick = { onSelect(currentPage + 1) }, enabled = currentPage < totalPages - 1) {
                Text("下一页", fontSize = 12.sp)
            }
        }
        Spacer(Modifier.height(2.dp))
        Text(
            "第 ${currentPage + 1} / $totalPages 页 · 共 $totalItems 项",
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun SelectionSkeleton() {
    val transition = rememberInfiniteTransition(label = "selection-skeleton")
    val pulse by transition.animateFloat(
        initialValue = 0.35f,
        targetValue = 0.75f,
        animationSpec = infiniteRepeatable(tween(900), RepeatMode.Reverse),
        label = "skeleton-pulse",
    )
    val barColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f * pulse)
    repeat(2) { idx ->
        SectionCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f).height(18.dp).background(barColor, RoundedCornerShape(8.dp)))
                Spacer(Modifier.width(16.dp))
                Box(Modifier.width(64.dp).height(20.dp).background(barColor, RoundedCornerShape(50)))
            }
            Spacer(Modifier.height(10.dp))
            Box(Modifier.fillMaxWidth(0.55f).height(12.dp).background(barColor, RoundedCornerShape(8.dp)))
            Spacer(Modifier.height(12.dp))
            Box(Modifier.fillMaxWidth(0.85f).height(13.dp).background(barColor, RoundedCornerShape(8.dp)))
            Spacer(Modifier.height(6.dp))
            Box(Modifier.fillMaxWidth(0.7f).height(13.dp).background(barColor, RoundedCornerShape(8.dp)))
        }
        if (idx == 0) Spacer(Modifier.height(12.dp))
    }
    Spacer(Modifier.height(18.dp))
    Text(
        "加载中…",
        fontSize = 13.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth(),
    )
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
private fun SelectionPlanCard(
    plan: SelectionPlan,
    onClick: () -> Unit,
    onRun: () -> Unit,
    onCancel: () -> Unit,
) {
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
    SectionCard(
        modifier = Modifier
            .clip(RoundedCornerShape(26.dp))
            .clickable(onClick = onClick),
    ) {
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
private fun SelectionLessonRow(
    lesson: SelectionLesson,
    rank: Int?,
    canAdd: Boolean,
    onClick: () -> Unit,
    onAdd: () -> Unit,
) {
    Surface(
        modifier = Modifier.clickable(onClick = onClick),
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

@Composable
private fun SelectionLessonDetailDialog(lesson: SelectionLesson, rank: Int?, onDismiss: () -> Unit) {
    PopupCard(onDismissRequest = onDismiss) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier
                    .size(10.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.primary),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                lesson.name,
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
            )
            when {
                lesson.selected -> {
                    Spacer(Modifier.width(6.dp))
                    Tag("教务已选", SuccessGreen)
                }
                rank != null -> {
                    Spacer(Modifier.width(6.dp))
                    Tag("第 $rank 志愿", MaterialTheme.colorScheme.primary)
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        if (lesson.code.isNotEmpty()) SelectionDetailLine("编号", lesson.code)
        if (lesson.courseName.isNotEmpty() && lesson.courseName != lesson.name) {
            SelectionDetailLine("课程", lesson.courseName)
        }
        SelectionDetailLine("时间", lesson.time.ifEmpty { "时间待定" })
        SelectionDetailLine("教师", lesson.teachers.joinToString("、").ifEmpty { "教师待定" })
        if (lesson.campus.isNotEmpty()) SelectionDetailLine("校区", lesson.campus)
        SelectionDetailLine("容量", lesson.limitCount?.toString() ?: "不限")
        Spacer(Modifier.height(10.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(
                onClick = onDismiss,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.primary),
            ) { Text("知道了") }
        }
    }
}

@Composable
private fun SelectionDetailLine(label: String, value: String) {
    Row(modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
        Text(
            label,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(56.dp),
        )
        Text(
            value,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.weight(1f),
        )
    }
}
