package wiki.nufe.kebiao.ui

import androidx.activity.compose.BackHandler
import android.content.Context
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
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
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
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.CourseSelectionClient
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.SelectionCatalog
import wiki.nufe.kebiao.data.SelectionCatalogCache
import wiki.nufe.kebiao.data.SelectionTab
import wiki.nufe.kebiao.data.SelectionLesson
import wiki.nufe.kebiao.data.SelectionPlan
import wiki.nufe.kebiao.data.SelectionTurn
import wiki.nufe.kebiao.data.VpnClient
import wiki.nufe.kebiao.data.cleanTurnTitle
import wiki.nufe.kebiao.data.extractSelectionFilters
import wiki.nufe.kebiao.data.formatCompactTurnTime
import wiki.nufe.kebiao.data.matchesQuickFilter
import wiki.nufe.kebiao.data.validSelectionChoices

private const val RACE_CONFIRMATION = "按志愿顺序发起请求，不等上一门出结果。确认选中任意一门后停止提交。\n\n如果批次允许多选，已提交的其他志愿也可能选中，系统不会自动退课。"

internal class SelectionScreenQueries(
    val hosted: (Context) -> Boolean = { Hosting.state(it).hosted },
    val cachedOverview: () -> CourseSelectionClient.Overview? = { CourseSelectionClient.cachedOverviewAny },
    val overview: (Context, Long) -> CourseSelectionClient.Overview = CourseSelectionClient::overview,
    val cachedLessons: (Context, Long, SelectionTurn, Boolean, String?) -> SelectionCatalogCache.Entry? = CourseSelectionClient::loadDiskCatalog,
    val lessons: (Context, Long, SelectionTurn, Boolean, String?) -> SelectionCatalog = CourseSelectionClient::lessons,
    val vpnStatus: (Context) -> VpnClient.Status? = VpnClient::status,
)

private val defaultSelectionQueries = SelectionScreenQueries()

@Composable
internal fun CourseSelectionScreen(
    onNeedHosting: () -> Unit,
    onOpenVpnSettings: () -> Unit = {},
    onBack: (() -> Unit)? = null,
    backLabel: String = "返回",
    initialTurnId: Int? = null,
    onInitialTurnConsumed: () -> Unit = {},
    onCreatingChange: (Boolean) -> Unit = {},
    queries: SelectionScreenQueries = defaultSelectionQueries,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val hosted = queries.hosted(context)
    val repo = remember { Repository(context) }
    val epoch = remember { repo.accountEpoch }
    val initialOverview = remember {
        queries.cachedOverview()?.takeIf { it.hosted == hosted }
    }
    // 缓存只用于首帧显示目标批次。网页端可能已修改计划，编辑前必须重新读取总览。
    val initialMatchTurn = remember { initialOverview?.turns?.firstOrNull { it.id == initialTurnId } }
    var pendingTurnId by remember { mutableStateOf(initialTurnId) }
    var overviewReady by remember(hosted) { mutableStateOf(false) }
    var serverOverview by remember(hosted) { mutableStateOf(false) }
    val canPlan = hosted && serverOverview
    var nowSec by remember { mutableStateOf(System.currentTimeMillis() / 1000.0) }
    var turns by remember { mutableStateOf(initialOverview?.turns.orEmpty()) }
    var plans by remember { mutableStateOf(initialOverview?.plans.orEmpty()) }
    var hasLoaded by remember { mutableStateOf(initialOverview != null) }
    var selectedTurn by remember { mutableStateOf(initialMatchTurn) }
    var catalog by remember { mutableStateOf<SelectionCatalog?>(null) }
    var availableTabs by remember { mutableStateOf<List<SelectionTab>>(emptyList()) }
    var activeScope by remember { mutableStateOf<String?>(null) }
    var knownLessons by remember { mutableStateOf<Map<Int, SelectionLesson>>(emptyMap()) }
    var mode by remember { mutableStateOf("single") }
    var chosen by remember { mutableStateOf<List<Int>>(emptyList()) }
    var showPrioritySheet by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var selectedFilterKey by remember(selectedTurn?.id, activeScope) { mutableStateOf("all") }
    var showFilterMenu by remember { mutableStateOf(false) }
    var overviewLoading by remember { mutableStateOf(false) }
    var catalogJob by remember { mutableStateOf<Job?>(null) }
    var catalogLoading by remember { mutableStateOf(false) }
    var catalogConfirmed by remember { mutableStateOf(false) }
    val canEdit = canPlan && catalogConfirmed
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var refreshPulse by remember { mutableIntStateOf(0) }
    var confirmRaceSave by remember { mutableStateOf(false) }
    var confirmRun by remember { mutableStateOf<SelectionPlan?>(null) }
    var confirmCancel by remember { mutableStateOf<SelectionPlan?>(null) }
    var confirmRemoveLesson by remember { mutableStateOf<SelectionLesson?>(null) }
    var detailLesson by remember { mutableStateOf<SelectionLesson?>(null) }
    var vpn by remember(hosted) { mutableStateOf<VpnClient.Status?>(null) }
    // 「选课 / 计划编辑」是二级页面：进入时可通过返回回到批次与计划总览。
    var creating by remember { mutableStateOf(initialMatchTurn != null) }
    var editingPlan by remember { mutableStateOf<SelectionPlan?>(null) }
    var lessonPage by remember { mutableIntStateOf(0) }
    var pageDir by remember { mutableIntStateOf(1) }

    fun clearSelection() {
        catalogJob?.cancel()
        catalogLoading = false
        catalogConfirmed = false
        selectedTurn = null
        catalog = null
        availableTabs = emptyList()
        activeScope = null
        knownLessons = emptyMap()
        chosen = emptyList()
        showPrioritySheet = false
        confirmRaceSave = false
        query = ""
        lessonPage = 0
        detailLesson = null
        editingPlan = null
    }

    fun closeCreator() {
        pendingTurnId = null
        creating = false
        clearSelection()
    }

    fun handleBack() {
        if (creating) closeCreator() else onBack?.invoke()
    }

    BackHandler(enabled = creating) { handleBack() }
    LaunchedEffect(creating) { onCreatingChange(creating) }
    DisposableEffect(Unit) { onDispose { onCreatingChange(false) } }

    LaunchedEffect(hosted, refreshPulse) {
        if (hosted) {
            val fresh = withContext(Dispatchers.IO) { runCatching { queries.vpnStatus(context) }.getOrNull() }
            if (repo.accountEpoch == epoch && fresh != null) vpn = fresh
        }
    }

    fun toast(text: String) = Toast.makeText(context, text, Toast.LENGTH_SHORT).show()

    suspend fun setPlans(fresh: List<SelectionPlan>) {
        if (repo.accountEpoch != epoch) return
        plans = fresh
        withContext(Dispatchers.IO) { CourseSelectionClient.updatePlansAndPersist(context, repo, epoch, fresh) }
    }

    suspend fun loadPlans() {
        val fresh = withContext(Dispatchers.IO) {
            runCatching { CourseSelectionClient.plans(context, epoch) }.getOrNull()
        }
        if (fresh != null) setPlans(fresh)
    }

    suspend fun loadOverview() {
        if (overviewLoading) return
        overviewLoading = true
        serverOverview = false
        error = null
        try {
            val result = withContext(Dispatchers.IO) { queries.overview(context, epoch) }
            if (repo.accountEpoch != epoch) return
            turns = result.turns
            plans = result.plans
            serverOverview = result.hosted
            hasLoaded = true
            if (selectedTurn != null && result.turns.none { it.id == selectedTurn?.id && it.studentId == selectedTurn?.studentId }) {
                closeCreator()
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            if (pendingTurnId != null) closeCreator()
            error = selectionErrorMessage(e, "读取选课批次失败")
        } finally {
            overviewLoading = false
            overviewReady = true
        }
    }

    fun loadCatalog(turn: SelectionTurn, scopeKey: String? = null) {
        catalogJob?.cancel()
        catalogConfirmed = false
        catalogLoading = true
        error = null
        if (scopeKey != activeScope) {
            catalog = null
            activeScope = scopeKey
            lessonPage = 0
        }
        val fromServer = canPlan
        catalogJob = scope.launch {
            try {
                // 缓存只作预览。等对应批次、分类的新目录返回后，才能修改或提交志愿。
                if (catalog == null) {
                    val preview = withContext(Dispatchers.IO) {
                        queries.cachedLessons(context, epoch, turn, fromServer, scopeKey)
                    }
                    if (preview != null && repo.accountEpoch == epoch && selectedTurn == turn) {
                        catalog = preview.data
                        activeScope = preview.data.activeScope.ifBlank { scopeKey }
                        availableTabs = preview.data.tabs
                        // 本机浏览允许复用两分钟内的目录。托管编辑和手动刷新始终重新查询。
                        if (!fromServer && preview.isFresh()) {
                            catalogConfirmed = true
                            return@launch
                        }
                    }
                }
                val loaded = withContext(Dispatchers.IO) {
                    queries.lessons(context, epoch, turn, fromServer, scopeKey)
                }
                if (repo.accountEpoch == epoch && selectedTurn == turn) {
                    catalog = loaded
                    availableTabs = loaded.tabs
                    activeScope = loaded.activeScope.ifBlank { scopeKey }
                    knownLessons = knownLessons + loaded.lessons.associateBy { it.id }
                    catalogConfirmed = true
                    lessonPage = 0
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                error = selectionErrorMessage(e, "读取教学班失败")
            } finally {
                if (selectedTurn == turn && coroutineContext[Job]?.isActive == true) catalogLoading = false
            }
        }
    }

    fun select(turn: SelectionTurn) {
        if (saving || (hosted && (!overviewReady || overviewLoading))) return
        selectedTurn = turn
        catalog = null
        availableTabs = emptyList()
        activeScope = null
        error = null
        lessonPage = 0
        val existing = plans.firstOrNull {
            canPlan && it.turnId == turn.id && (it.studentId == null || it.studentId == turn.studentId) && it.status != "cancelled"
        }
        editingPlan = existing
        chosen = existing?.lessons?.map { it.id }.orEmpty()
        mode = existing?.mode ?: if (turn.limitCount > 1) "multiple" else "single"
        knownLessons = existing?.lessons?.associateBy { it.id }.orEmpty()
        creating = true
        loadCatalog(turn, scopeKey = null)
    }

    LaunchedEffect(initialTurnId) {
        if (initialTurnId != null) {
            pendingTurnId = initialTurnId
            onInitialTurnConsumed()
        }
    }

    LaunchedEffect(pendingTurnId, overviewReady, overviewLoading) {
        val targetId = pendingTurnId ?: return@LaunchedEffect
        if (!overviewReady || overviewLoading) return@LaunchedEffect
        pendingTurnId = null
        turns.firstOrNull { it.id == targetId }?.let { select(it) }
    }

    fun moveChoiceTo(fromIndex: Int, toIndex: Int) {
        if (fromIndex !in chosen.indices || toIndex !in chosen.indices || fromIndex == toIndex) return
        chosen = chosen.toMutableList().apply {
            val item = removeAt(fromIndex)
            add(toIndex, item)
        }
    }

    fun editPlan(plan: SelectionPlan) {
        val match = turns.firstOrNull { it.id == plan.turnId && (plan.studentId == null || plan.studentId == it.studentId) }
        if (match == null) {
            toast("当前选课批次已关闭或不可编辑")
            return
        }
        select(match)
    }

    fun save() {
        val turn = selectedTurn ?: return
        if (!validSelectionChoices(mode, chosen) || saving || !canEdit) return
        if (plans.any { it.turnId == turn.id && it.editBlockReason(turn) != null }) return
        val choices = chosen
        val saveMode = mode
        val now = System.currentTimeMillis() / 1000.0
        val inProgress = turn.startAt > 0.0 && now >= turn.startAt && (turn.endAt <= 0.0 || now <= turn.endAt)
        saving = true
        scope.launch {
            try {
                val saved = withContext(Dispatchers.IO) { CourseSelectionClient.save(context, epoch, turn, choices, saveMode) }
                setPlans(plans.filterNot { it.id == saved.id || it.turnId == saved.turnId } + saved)
                closeCreator()
                if (!inProgress) {
                    toast("抢课计划已启用，服务器会到点自动执行")
                    return@launch
                }
                // 保存和立即执行是两次独立请求，调度器也可能已经领取了计划。
                try {
                    val result = withContext(Dispatchers.IO) { CourseSelectionClient.run(context, epoch, saved) }
                    setPlans(plans.filterNot { it.id == result.id } + result)
                    toast("已提交选课请求")
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    toast("计划已保存，立即执行结果未确认，请查看计划状态")
                    loadPlans()
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                toast(selectionErrorMessage(e, "保存失败"))
            } finally {
                saving = false
            }
        }
    }

    LaunchedEffect(hosted, refreshPulse) {
        if (!hasLoaded && refreshPulse == 0) {
            val disk = withContext(Dispatchers.IO) { CourseSelectionClient.loadDiskOverview(context, epoch) }
            if (disk != null && repo.accountEpoch == epoch && disk.hosted == hosted) {
                turns = disk.turns
                plans = disk.plans
                hasLoaded = true
            }
        }
        loadOverview()
    }
    LaunchedEffect(canPlan, saving, overviewLoading) {
        while (true) {
            delay(3000)
            nowSec = System.currentTimeMillis() / 1000.0
            if (canPlan && !saving && !overviewLoading && plans.any { it.shouldPoll(nowSec) }) loadPlans()
        }
    }

    // 兼容网页端及旧版已保存的多门计划，避免打开后悄悄改写提交模式。
    val allowMultiple = (selectedTurn?.limitCount ?: 1) > 1 || editingPlan?.mode == "multiple"
    val activePlans = if (canPlan) plans.filterNot { it.status == "cancelled" } else emptyList()
    val editBlock = selectedTurn?.let { turn ->
        activePlans.firstOrNull { it.turnId == turn.id }?.editBlockReason(turn)
            ?: "已结束".takeIf { turn.endAt > 0.0 && nowSec > turn.endAt }
    }
    val isRefreshing = overviewLoading || catalogLoading || pendingTurnId != null
    var userRefreshing by remember { mutableStateOf(false) }
    LaunchedEffect(isRefreshing) { if (!isRefreshing) userRefreshing = false }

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
            val showSkeleton = !hasLoaded && error == null
            AppPullToRefreshBox(
                isRefreshing = userRefreshing && isRefreshing,
                onRefresh = {
                    if (!saving && !isRefreshing) {
                        userRefreshing = true
                        if (inCreator) {
                            val t = selectedTurn
                            if (t != null) loadCatalog(t, activeScope) else refreshPulse++
                        } else {
                            refreshPulse++
                        }
                    }
                },
                modifier = Modifier.fillMaxSize().safeDrawingPadding(),
            ) {
            Column(
                Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState())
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
                            if (editingPlan != null) "调整抢课志愿" else "选择课程",
                            fontSize = 30.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = (-0.5).sp,
                            color = MaterialTheme.colorScheme.onBackground,
                            modifier = Modifier.weight(1f),
                        )
                    }
                } else {
                    if (onBack != null) {
                        Row(
                            modifier = Modifier.clickable(onClick = onBack).padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                painter = painterResource(R.drawable.ic_chevron_right),
                                contentDescription = backLabel,
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(18.dp).graphicsLayer { rotationZ = 180f },
                            )
                            Spacer(Modifier.width(4.dp))
                            Text(backLabel, fontSize = 15.sp, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Medium)
                        }
                        Spacer(Modifier.height(6.dp))
                    }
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
                            Text(
                                if (turns.any { it.startAt > 0.0 && nowSec >= it.startAt && (it.endAt <= 0.0 || nowSec <= it.endAt) }) {
                                    "当前有批次正在选课，可直接提交或预设志愿。"
                                } else {
                                    "预设志愿，服务器到点直发选课请求。"
                                },
                                fontSize = 14.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
                AnimatedVisibility(
                    visible = isRefreshing,
                    enter = fadeIn(tween(140)),
                    exit = fadeOut(tween(180)),
                ) {
                    Column {
                        Spacer(Modifier.height(10.dp))
                        LinearProgressIndicator(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(2.dp)
                                .clip(RoundedCornerShape(50)),
                        )
                    }
                }
                Spacer(Modifier.height(18.dp))
                vpn?.takeUnless { it.active }?.let {
                    VpnShortcut(it, onOpenVpnSettings)
                    Spacer(Modifier.height(12.dp))
                }
                error?.let { errMsg ->
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(18.dp),
                        color = MaterialTheme.colorScheme.error.copy(alpha = 0.08f),
                        border = androidx.compose.foundation.BorderStroke(
                            1.dp,
                            MaterialTheme.colorScheme.error.copy(alpha = 0.28f),
                        ),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                errMsg,
                                color = MaterialTheme.colorScheme.error,
                                fontSize = 13.sp,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(onClick = {
                                val t = selectedTurn
                                if (inCreator && t != null) loadCatalog(t, activeScope) else refreshPulse++
                            }) { Text("重试", fontSize = 12.sp) }
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                }
                if (showSkeleton) {
                    SelectionHubSkeleton()
                    Spacer(Modifier.height(110.dp))
                    return@Column
                }
                if (!inCreator) {
                    // 1. 当前选课批次区（主页一眼可见是否有可选课程）
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "当前选课批次",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onBackground,
                            modifier = Modifier.weight(1f),
                        )
                        if (turns.isNotEmpty()) {
                            val anyOpenNow = turns.any { it.startAt > 0.0 && nowSec >= it.startAt && (it.endAt <= 0.0 || nowSec <= it.endAt) }
                            Tag("${turns.size} 个批次", if (anyOpenNow) SuccessGreen else MaterialTheme.colorScheme.primary)
                        }
                    }
                    if (turns.isEmpty()) {
                        SectionCard {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text("暂无开放的选课批次", fontSize = 15.sp, fontWeight = FontWeight.Medium)
                                    Spacer(Modifier.height(3.dp))
                                    Hint("学校暂未开放或当前没有对你可见的选课批次，开放后将在此直接显示。")
                                }
                                TextButton(onClick = { refreshPulse++ }, enabled = !overviewLoading && !saving) {
                                    Text("刷新", fontSize = 12.sp)
                                }
                            }
                        }
                    } else {
                        turns.forEach { turn ->
                            val existing = activePlans.firstOrNull { it.turnId == turn.id }
                            var showRules by remember(turn.id) { mutableStateOf(false) }
                            val inProgress = turn.startAt > 0.0 && nowSec >= turn.startAt && (turn.endAt <= 0.0 || nowSec <= turn.endAt)
                            val statusLabel = when {
                                turn.endAt > 0.0 && nowSec > turn.endAt -> "已结束"
                                inProgress -> "进行中"
                                else -> "即将开始"
                            }
                            val statusColor = when (statusLabel) {
                                "进行中" -> SuccessGreen
                                "已结束" -> MaterialTheme.colorScheme.onSurfaceVariant
                                else -> MaterialTheme.colorScheme.primary
                            }
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(22.dp))
                                    .clickable { select(turn) },
                                shape = RoundedCornerShape(22.dp),
                                color = MaterialTheme.colorScheme.surface,
                                border = androidx.compose.foundation.BorderStroke(
                                    1.dp,
                                    if (existing != null) SuccessGreen.copy(alpha = 0.55f)
                                    else MaterialTheme.colorScheme.outline.copy(alpha = 0.75f),
                                ),
                            ) {
                                Column(Modifier.padding(18.dp)) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Tag(statusLabel, statusColor)
                                        Spacer(Modifier.weight(1f))
                                        Text(
                                            when {
                                                existing != null -> "已设志愿"
                                                inProgress -> "立即选课"
                                                else -> "去选课"
                                            },
                                            fontSize = 12.sp,
                                            fontWeight = FontWeight.Medium,
                                            color = if (inProgress && existing == null) SuccessGreen else MaterialTheme.colorScheme.primary,
                                        )
                                        Icon(
                                            painter = painterResource(R.drawable.ic_chevron_right),
                                            contentDescription = null,
                                            tint = if (inProgress && existing == null) SuccessGreen else MaterialTheme.colorScheme.primary,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                    Spacer(Modifier.height(10.dp))
                                    Text(
                                        cleanTurnTitle(turn.name),
                                        fontSize = 16.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Spacer(Modifier.height(6.dp))
                                    Hint(
                                        "${formatCompactTurnTime(turn.startAt, turn.endAt, turn.startText, nowSec)} · ${turn.limitLabel}",
                                    )
                                    if (turn.rules.isNotEmpty()) {
                                        Spacer(Modifier.height(8.dp))
                                        Text(
                                            if (showRules) "收起规则 ▴" else "查看选课规则 ▾",
                                            fontSize = 12.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier
                                                .clip(RoundedCornerShape(8.dp))
                                                .clickable { showRules = !showRules }
                                                .padding(vertical = 2.dp),
                                        )
                                        if (showRules) {
                                            Spacer(Modifier.height(4.dp))
                                            Hint(turn.rules.joinToString("\n") { "• $it" })
                                        }
                                    }
                                }
                            }
                            Spacer(Modifier.height(10.dp))
                        }
                    }

                    Spacer(Modifier.height(16.dp))
                    // 2. 我的抢课计划区
                    Text(
                        "我的抢课计划",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onBackground,
                        modifier = Modifier.padding(bottom = 8.dp),
                    )
                    if (!hosted) {
                        SectionCard {
                            Text("开启服务器托管以启用自动代抢", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.height(6.dp))
                            Hint("当前已可直接查看选课批次与可选课程；如需预设志愿由服务器到点自动代抢，请先开启服务器托管。")
                            Spacer(Modifier.height(12.dp))
                            Button(
                                onClick = onNeedHosting,
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(14.dp),
                            ) { Text("前往“我的 → 设置 → 互助与同步”") }
                        }
                    } else if (!canPlan) {
                        SectionCard {
                            Hint(if (overviewLoading) "正在加载服务器计划…" else "暂未获取服务器计划，目前仅可本机浏览，请刷新后再编辑。")
                        }
                    } else if (activePlans.isEmpty()) {
                        SectionCard {
                            Hint(
                                if (turns.isNotEmpty()) "还没有已保存的计划，点击上方选课批次即可预设志愿。"
                                else "当前没有正在进行或待执行的抢课计划。",
                            )
                        }
                    } else {
                        activePlans.forEach { plan ->
                            SelectionPlanCard(
                                plan = plan,
                                now = nowSec,
                                enabled = !saving && !overviewLoading,
                                onClick = { editPlan(plan) },
                                onRun = { confirmRun = plan },
                                onCancel = { confirmCancel = plan },
                            )
                            Spacer(Modifier.height(12.dp))
                        }
                    }
                    Spacer(Modifier.height(110.dp))
                    return@Column
                }

                // 二级选课页（方案 A：批次摘要 + 分类 Tab + 搜索 + 教学班列表，底部悬浮志愿栏）
                val currentTurn = selectedTurn
                if (currentTurn == null) {
                    turns.forEach { turn ->
                        Surface(
                            modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).clickable { select(turn) },
                            shape = RoundedCornerShape(22.dp),
                            color = MaterialTheme.colorScheme.surface,
                            border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.75f)),
                        ) {
                            Column(Modifier.padding(18.dp)) {
                                Text(turn.name, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                                Spacer(Modifier.height(4.dp))
                                Hint(if (turn.startText.isNotEmpty()) turn.startText else selectionTime(turn.startAt))
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                    }
                    Spacer(Modifier.height(40.dp))
                    return@Column
                }

                // 批次摘要条
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(18.dp),
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.08f),
                    border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.25f)),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                cleanTurnTitle(currentTurn.name),
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Spacer(Modifier.height(2.dp))
                            Hint(
                                "${formatCompactTurnTime(currentTurn.startAt, currentTurn.endAt, currentTurn.startText, nowSec)} · ${currentTurn.limitLabel}",
                            )
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))

                if (pendingTurnId != null) {
                    LessonListSkeleton()
                    return@Column
                }
                if (canEdit && editBlock == null) {
                    SelectionModeSwitch(
                        mode = mode,
                        enabled = !saving,
                        allowMultiple = allowMultiple,
                        onModeChange = { mode = it },
                    )
                    Spacer(Modifier.height(6.dp))
                    Hint(
                        when (mode) {
                            "race" -> "选 2–10 个志愿，排在前面的优先提交，后面的不用等。确认选中后停止提交。"
                            "multiple" -> "按志愿顺序逐一尝试，选满本批次的名额后停止。"
                            else -> "从第一志愿开始，未选中再试下一门。选中一门后停止。"
                        },
                    )
                    Spacer(Modifier.height(12.dp))
                }

                // 课程分类 Tab（对接后端 scope/tabs）
                val showDefaultScope = activeScope == "default" ||
                    availableTabs.count { it.id in setOf("plan", "public", "retake") } > 1
                if (availableTabs.size > 1) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(bottom = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val renderedTabs = buildList {
                            if (showDefaultScope) add(SelectionTab("default", "默认"))
                            addAll(availableTabs)
                        }
                        val effectiveScope = activeScope?.takeIf { s -> renderedTabs.any { it.id == s } }
                            ?: renderedTabs.firstOrNull()?.id
                        renderedTabs.forEach { tabItem ->
                            val selected = effectiveScope == tabItem.id
                            Surface(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(50))
                                    .clickable(enabled = !catalogLoading && !selected) {
                                        loadCatalog(currentTurn, tabItem.id)
                                    },
                                shape = RoundedCornerShape(50),
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surface,
                                border = androidx.compose.foundation.BorderStroke(
                                    1.dp,
                                    if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
                                ),
                            ) {
                                Text(
                                    tabItem.label,
                                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 7.dp),
                                    fontSize = 13.sp,
                                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (selected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }

                val quickFilters = remember(catalog?.lessons) {
                    extractSelectionFilters(catalog?.lessons.orEmpty())
                }
                val effectiveFilterKey = selectedFilterKey.takeIf { k -> quickFilters.any { it.key == k } } ?: "all"
                val activeFilterLabel = quickFilters.firstOrNull { it.key == effectiveFilterKey }?.label ?: "全部"
                val filterActive = effectiveFilterKey != "all"
                val filterAccent = if (isSystemInDarkTheme()) Color(0xFF6C8CFF) else Color(0xFF4B63E0)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = query,
                        onValueChange = {
                            query = it
                            lessonPage = 0
                        },
                        modifier = Modifier.weight(1f),
                        singleLine = true,
                        label = { Text("搜索课程、教师、时间") },
                        shape = RoundedCornerShape(16.dp),
                    )
                    if (quickFilters.isNotEmpty()) {
                        Box {
                            Surface(
                                modifier = Modifier
                                    .height(54.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .clickable { showFilterMenu = true },
                                shape = RoundedCornerShape(16.dp),
                                color = if (filterActive) filterAccent.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surface,
                                border = androidx.compose.foundation.BorderStroke(
                                    1.dp,
                                    if (filterActive) filterAccent else MaterialTheme.colorScheme.outline.copy(alpha = 0.75f),
                                ),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        "$activeFilterLabel ▾",
                                        fontSize = 13.sp,
                                        fontWeight = if (filterActive) FontWeight.SemiBold else FontWeight.Medium,
                                        color = if (filterActive) filterAccent else MaterialTheme.colorScheme.onSurface,
                                    )
                                }
                            }
                            DropdownMenu(
                                expanded = showFilterMenu,
                                onDismissRequest = { showFilterMenu = false },
                            ) {
                                quickFilters.forEach { item ->
                                    val selected = item.key == effectiveFilterKey
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                item.label,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (selected) filterAccent else MaterialTheme.colorScheme.onSurface,
                                            )
                                        },
                                        onClick = {
                                            selectedFilterKey = item.key
                                            lessonPage = 0
                                            showFilterMenu = false
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))

                if (catalogLoading && catalog == null) {
                    LessonListSkeleton()
                } else {
                    val data = catalog
                    if (data != null) {
                        if (!catalogConfirmed) {
                            Hint(if (catalogLoading) "正在更新教学班，缓存仅供浏览" else "更新失败，缓存仅供浏览，请下拉刷新")
                            Spacer(Modifier.height(8.dp))
                        }
                        val filtered = remember(data.lessons, effectiveFilterKey, query) {
                            val term = query.trim()
                            data.lessons.filter { lesson ->
                                lesson.matchesQuickFilter(effectiveFilterKey) && (
                                    term.isEmpty() || listOf(lesson.name, lesson.courseName, lesson.code, lesson.time, lesson.teachers.joinToString(" "))
                                        .joinToString(" ").contains(term, ignoreCase = true)
                                )
                            }
                        }
                        if (filtered.isEmpty()) {
                            SectionCard {
                                Hint("没有匹配的教学班")
                            }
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
                                            rank = chosen.indexOf(lesson.id).let { if (!canEdit || it < 0) null else it + 1 },
                                            canAdd = canEdit && !saving && editBlock == null && chosen.size < 10,
                                            allowAdd = canEdit,
                                            onClick = { detailLesson = lesson },
                                            onAdd = {
                                                if (canEdit && !chosen.contains(lesson.id) && chosen.size < 10) {
                                                    chosen = chosen + lesson.id
                                                    knownLessons = knownLessons + (lesson.id to lesson)
                                                }
                                            },
                                            onRequestRemove = { if (canEdit && editBlock == null && !saving) confirmRemoveLesson = lesson },
                                        )
                                        Spacer(Modifier.height(8.dp))
                                    }
                                }
                            }
                        }
                        if (data.truncated) Hint("仅展示已加载的 ${data.lessons.size} 个教学班，搜索范围限于已加载课程。")
                    }
                }
                Spacer(Modifier.height(110.dp))
            }
            }
        }

        // 底部悬浮志愿栏（仅在二级选课页且已选定批次时展示）
        val activeTurn = selectedTurn
        AnimatedVisibility(
            visible = creating && activeTurn != null && pendingTurnId == null,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            enter = fadeIn(tween(220)) + slideInVertically(tween(260)) { it / 2 },
            exit = fadeOut(tween(160)),
        ) {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(22.dp),
                color = MaterialTheme.colorScheme.surface,
                shadowElevation = 10.dp,
                border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.7f)),
            ) {
                if (!canPlan) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text("当前为浏览模式", fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            Text(if (hosted) "服务器计划未加载，请返回刷新" else "开启托管后可保存志愿自动代抢", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Spacer(Modifier.width(10.dp))
                        if (!hosted) Button(onClick = onNeedHosting, shape = RoundedCornerShape(14.dp)) {
                            Text("开启托管", fontSize = 13.sp)
                        }
                    }
                } else Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(12.dp))
                            .clickable(enabled = canEdit && !saving && editBlock == null) { showPrioritySheet = true }
                            .padding(vertical = 4.dp, horizontal = 4.dp),
                    ) {
                        Text(
                            "已选 ${chosen.size} 门 · 调整志愿 ›",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            when (mode) {
                                "race" -> "并行抢一门"
                                "multiple" -> "按序抢多门（${activeTurn?.limitLabel.orEmpty()}）"
                                else -> if (activeTurn?.limitCountKnown == true && activeTurn.limitCount == 1) "按序抢一门 · 限选 1 门" else "按序抢一门"
                            },
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    val activeInProgress = activeTurn != null &&
                        activeTurn.startAt > 0.0 && nowSec >= activeTurn.startAt &&
                        (activeTurn.endAt <= 0.0 || nowSec <= activeTurn.endAt)
                    Button(
                        onClick = { if (mode == "race") confirmRaceSave = true else save() },
                        enabled = canEdit && validSelectionChoices(mode, chosen) && !saving && editBlock == null,
                        shape = RoundedCornerShape(14.dp),
                    ) {
                        Text(
                            when {
                                saving -> if (activeInProgress) "提交中…" else "保存中…"
                                editBlock != null -> editBlock
                                mode == "race" && chosen.size < 2 -> "至少选 2 个志愿"
                                activeInProgress -> "保存并立即选课"
                                editingPlan != null -> "重新提交"
                                else -> "保存并预约"
                            },
                            fontSize = 13.sp,
                        )
                    }
                }
            }
        }
    }

    if (showPrioritySheet && canEdit && selectedTurn != null) {
        val turn = selectedTurn!!
        PopupCard(onDismissRequest = { showPrioritySheet = false }) {
            Text("志愿顺序", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            SelectionModeSwitch(
                mode = mode,
                enabled = editBlock == null && !saving,
                allowMultiple = allowMultiple,
                onModeChange = { mode = it },
            )
            Spacer(Modifier.height(8.dp))
            Hint(
                when (mode) {
                    "race" -> "长按调整 2–10 个志愿的提交顺序。后面的课也可能先选中。"
                    "multiple" -> "本批次${turn.limitLabel} · 按序提交抢课，最多十项，长按调整。"
                    else -> "按序提交抢课，选中一门即停，最多十项，长按调整。"
                },
            )
            Spacer(Modifier.height(10.dp))
            if (chosen.isEmpty()) {
                Hint("还没有加入任何志愿，返回列表点击「+ 加入」即可。")
            } else {
                PriorityChoicesList(
                    modifier = Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()),
                    chosen = chosen,
                    editable = editBlock == null && !saving,
                    resolveLesson = { id ->
                        knownLessons[id]
                            ?: catalog?.lessons?.firstOrNull { it.id == id }
                            ?: plans.flatMap { it.lessons }.firstOrNull { it.id == id }
                    },
                    onInspect = { detailLesson = it },
                    onMoveTo = ::moveChoiceTo,
                    onRemove = { id -> chosen = chosen.filterNot { it == id } },
                )
            }
            Spacer(Modifier.height(10.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = { showPrioritySheet = false }) { Text("完成") }
            }
        }
    }

    if (confirmRaceSave) {
        AlertDialog(
            onDismissRequest = { confirmRaceSave = false },
            title = { Text("保存“并行抢一门”计划？") },
            text = { Text(RACE_CONFIRMATION) },
            confirmButton = {
                TextButton(
                    enabled = editBlock == null && canEdit && !saving,
                    onClick = {
                        confirmRaceSave = false
                        save()
                    },
                ) { Text("确认保存") }
            },
            dismissButton = { TextButton(onClick = { confirmRaceSave = false }) { Text("返回调整") } },
        )
    }
    confirmRun?.let { plan ->
        val checking = plan.isCheckingRaceResult
        AlertDialog(
            onDismissRequest = { confirmRun = null },
            title = { Text(if (checking) "继续核对选课结果？" else "立即提交选课请求？") },
            text = {
                Text(if (checking) {
                    "已有志愿选中，将核对已发出的其他请求，不再提交新志愿。"
                } else if (plan.autoDrop) {
                    "这个计划已开启自动退选。第一志愿出现空位时，服务器会先退掉已选的备选课，再尝试第一志愿。退选后可能两门都选不上。确认立即执行？"
                } else if (plan.mode == "race") {
                    RACE_CONFIRMATION
                } else if (plan.mode == "multiple") {
                    "将按 1–${plan.lessons.size} 志愿顺序尝试，达到本批次限选 ${plan.limitCount ?: plan.targetCount} 门即完成；已选中的志愿会保留。"
                } else {
                    "将从第一志愿“${plan.lessons.firstOrNull()?.displayTitle ?: "未设置"}”开始直接提交；未选中时按顺序尝试后续志愿。"
                })
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmRun = null
                    saving = true
                    scope.launch {
                        try {
                            val result = withContext(Dispatchers.IO) { CourseSelectionClient.run(context, epoch, plan) }
                            setPlans(plans.filterNot { it.id == result.id } + result)
                            toast(if (checking) "正在核对选课结果" else "已开始提交选课请求")
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            toast(selectionErrorMessage(e, "执行失败"))
                            loadPlans()
                        } finally {
                            saving = false
                        }
                    }
                }) { Text(if (checking) "继续核对" else "立即抢课") }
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
                    saving = true
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) { CourseSelectionClient.cancel(context, epoch, plan) }
                            setPlans(plans.filterNot { it.id == plan.id })
                            if (selectedTurn?.id == plan.turnId) chosen = emptyList()
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            toast(selectionErrorMessage(e, "取消失败"))
                            loadPlans()
                        } finally {
                            saving = false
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
    confirmRemoveLesson?.let { target ->
        AlertDialog(
            onDismissRequest = { confirmRemoveLesson = null },
            title = { Text("移除志愿") },
            text = { Text("确认将「${target.displayTitle}」从志愿列表中移除吗？") },
            confirmButton = {
                TextButton(onClick = {
                    chosen = chosen.filterNot { it == target.id }
                    confirmRemoveLesson = null
                }) { Text("移除", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { confirmRemoveLesson = null }) { Text("取消") }
            },
        )
    }
}

@Composable
private fun PriorityChoicesList(
    chosen: List<Int>,
    modifier: Modifier = Modifier,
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

    Column(modifier) {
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
                        val dark = isSystemInDarkTheme()
                        val onlineAccent = if (dark) Color(0xFF38BDF8) else Color(0xFF0EA5E9)
                        val rankColor = if (lesson.isOnlineCourse) onlineAccent else MaterialTheme.colorScheme.primary
                        val timeText = lesson.time.ifEmpty { if (lesson.isOnlineCourse) "网络授课" else "时间待定" }
                        val teacherText = lesson.teachers.joinToString("、")
                        Row(
                            Modifier.padding(horizontal = 10.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Surface(
                                color = rankColor.copy(alpha = 0.12f),
                                contentColor = rankColor,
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
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        lesson.displayTitle,
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f, fill = false),
                                    )
                                    Spacer(Modifier.width(6.dp))
                                    Tag(
                                        if (lesson.isOnlineCourse) "网课" else "线下",
                                        if (lesson.isOnlineCourse) onlineAccent else SuccessGreen,
                                    )
                                }
                                Text(
                                    if (teacherText.isNotEmpty()) "$teacherText · $timeText" else timeText,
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
            text = { Text("确认将“${lesson?.displayTitle ?: "该志愿"}”从志愿列表中移除吗？") },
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
private fun SelectionHubSkeleton() {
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
        }
        if (idx == 0) Spacer(Modifier.height(14.dp))
    }
}

@Composable
private fun LessonListSkeleton() {
    val transition = rememberInfiniteTransition(label = "lesson-skeleton")
    val pulse by transition.animateFloat(
        initialValue = 0.35f,
        targetValue = 0.75f,
        animationSpec = infiniteRepeatable(tween(900), RepeatMode.Reverse),
        label = "lesson-skeleton-pulse",
    )
    val barColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f * pulse)
    Text(
        "正在读取可选教学班…",
        fontSize = 12.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(bottom = 8.dp),
    )
    repeat(3) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(18.dp),
            color = MaterialTheme.colorScheme.surface,
            border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)),
        ) {
            Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Box(Modifier.fillMaxWidth(0.52f).height(15.dp).background(barColor, RoundedCornerShape(6.dp)))
                    Spacer(Modifier.height(8.dp))
                    Box(Modifier.fillMaxWidth(0.78f).height(11.dp).background(barColor, RoundedCornerShape(6.dp)))
                    Spacer(Modifier.height(6.dp))
                    Box(Modifier.fillMaxWidth(0.42f).height(11.dp).background(barColor, RoundedCornerShape(6.dp)))
                }
                Spacer(Modifier.width(12.dp))
                Box(Modifier.width(56.dp).height(28.dp).background(barColor, RoundedCornerShape(50)))
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

@Composable
private fun SelectionModeSwitch(
    mode: String,
    enabled: Boolean,
    allowMultiple: Boolean,
    onModeChange: (String) -> Unit,
) {
    val options = if (allowMultiple) {
        listOf("single" to "按序抢一门", "race" to "并行抢一门", "multiple" to "按序抢多门")
    } else {
        listOf("single" to "按序抢一门", "race" to "并行抢一门")
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        options.forEach { (value, label) ->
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
                    modifier = Modifier.fillMaxWidth().semantics { selected = active },
                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 8.dp),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    Text(
                        label,
                        fontSize = 13.sp,
                        textAlign = TextAlign.Center,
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

private val SelectionPlan.isCheckingRaceResult: Boolean
    get() = mode == "race" && (selectedLessonId != null || selectedLessonIds.isNotEmpty())

@Composable
private fun SelectionPlanCard(
    plan: SelectionPlan,
    now: Double,
    enabled: Boolean,
    onClick: () -> Unit,
    onRun: () -> Unit,
    onCancel: () -> Unit,
) {
    val inProgress = plan.startAt > 0.0 && plan.startAt <= now && (plan.endAt <= 0.0 || now <= plan.endAt)
    val canRun = enabled && plan.status in setOf("scheduled", "failed") && inProgress
    val selectedIds = plan.selectedLessonIds.toSet() + listOfNotNull(plan.selectedLessonId)
    val status = when {
        plan.mode == "race" && selectedIds.size > 1 -> "已选 ${selectedIds.size} 门 · 请核对"
        plan.mode == "race" && plan.pendingLessonIds.isNotEmpty() && plan.status in setOf("scheduled", "running") ->
            if (selectedIds.isEmpty()) "等待学校确认" else "已选中 · 核对中"
        plan.mode == "multiple" && selectedIds.isNotEmpty() && plan.status in setOf("scheduled", "running") ->
            "已选 ${selectedIds.size} / ${plan.limitCount ?: plan.targetCount} 门 · 继续"
        plan.status == "failed" && selectedIds.isNotEmpty() -> "部分选中"
        plan.status == "scheduled" && plan.nextAttemptAt != null -> "等待自动重试"
        plan.status == "scheduled" && inProgress -> "待提交"
        else -> selectionStatus(plan.status)
    }
    val statusColor = when {
        plan.status == "failed" || (plan.status == "scheduled" && inProgress) -> WarmOrange
        plan.status in setOf("success", "running", "monitoring") -> SuccessGreen
        else -> MaterialTheme.colorScheme.primary
    }
    SectionCard(
        modifier = Modifier
            .clip(RoundedCornerShape(26.dp))
            .clickable(enabled = enabled, onClick = onClick),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                cleanTurnTitle(plan.turnName),
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(8.dp))
            Tag(status, statusColor)
        }
        Spacer(Modifier.height(5.dp))
        Hint(
            if (inProgress) "选课进行中 · 第 ${plan.attempts} 次执行"
            else "${formatCompactTurnTime(plan.startAt, plan.endAt, "", now)} · 第 ${plan.attempts} 次执行",
        )
        if (plan.mode == "race") {
            Hint("并行抢一门")
        } else if (plan.autoDrop) {
            Text("已开启自动退选备选课", fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
        } else if (plan.monitorFirst) {
            Hint("已开启第一志愿监控")
        }
        plan.nextAttemptAt?.let {
            Spacer(Modifier.height(4.dp))
            val action = if (plan.isCheckingRaceResult) "继续核对" else "自动重试"
            Text("将于 ${selectionTime(it)} $action，无需保持 App 在线", color = MaterialTheme.colorScheme.primary, fontSize = 12.sp)
        }
        Spacer(Modifier.height(7.dp))
        plan.lessons.forEachIndexed { index, lesson ->
            val suffix = when (lesson.id) {
                in selectedIds -> "（已选中）"
                in plan.pendingLessonIds -> "（待确认）"
                else -> ""
            }
            val code = if (plan.mode == "race" && lesson.code.isNotBlank()) " · ${lesson.code}" else ""
            Text(
                "${index + 1}. ${lesson.displayTitle}$code$suffix",
                fontSize = 12.sp,
                color = if (lesson.id in selectedIds) SuccessGreen else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (plan.resultText.isNotEmpty()) {
            Spacer(Modifier.height(5.dp))
            Text(plan.resultText, color = SuccessGreen, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        }
        if (plan.mode == "race" && selectedIds.size > 1) {
            Spacer(Modifier.height(5.dp))
            Text("多个志愿已选中，请到教务系统核对。系统不会自动退课。", color = WarmOrange, fontSize = 12.sp)
        }
        if (plan.lastError.isNotEmpty()) {
            Spacer(Modifier.height(5.dp))
            Text(plan.lastError, color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
        }
        if (plan.status in setOf("scheduled", "failed", "monitoring")) {
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (plan.status in setOf("scheduled", "failed")) {
                    val action = when {
                        plan.isCheckingRaceResult -> "继续核对"
                        plan.status == "failed" -> "重试"
                        else -> "立即选课"
                    }
                    if (inProgress) {
                        Button(
                            onClick = onRun,
                            enabled = canRun,
                            shape = RoundedCornerShape(12.dp),
                        ) { Text(action, fontSize = 12.sp) }
                    } else {
                        TextButton(onClick = onRun, enabled = canRun) { Text(action) }
                    }
                    Spacer(Modifier.width(8.dp))
                }
                TextButton(onClick = onCancel, enabled = enabled && plan.pendingLessonIds.isEmpty()) { Text("取消计划") }
            }
        }
    }
}

@Composable
private fun SelectionLessonRow(
    lesson: SelectionLesson,
    rank: Int?,
    canAdd: Boolean,
    allowAdd: Boolean = true,
    onClick: () -> Unit,
    onAdd: () -> Unit,
    onRequestRemove: () -> Unit,
) {
    val dark = isSystemInDarkTheme()
    val indigoAccent = if (dark) Color(0xFF6C8CFF) else Color(0xFF4B63E0)
    val onlineAccent = if (dark) Color(0xFF38BDF8) else Color(0xFF0EA5E9)
    val full = lesson.selectedCount != null && lesson.limitCount != null && lesson.selectedCount >= lesson.limitCount
    val accentBarColor = when {
        lesson.isOnlineCourse -> if (full && !lesson.selected && rank == null) onlineAccent.copy(alpha = 0.45f) else onlineAccent
        full && !lesson.selected && rank == null -> MaterialTheme.colorScheme.outline.copy(alpha = 0.6f)
        else -> SuccessGreen
    }
    val selectedTint = if (lesson.isOnlineCourse) onlineAccent else SuccessGreen
    val teacherText = lesson.teachers.joinToString("、").ifEmpty { "教师待定" }
    val timeText = lesson.time.ifEmpty { if (lesson.isOnlineCourse) "网络授课" else "时间待定" }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (full && !lesson.selected && rank == null) 0.72f else 1f)
            .clip(RoundedCornerShape(18.dp))
            .clickable(onClick = onClick),
        shape = RoundedCornerShape(18.dp),
        color = when {
            rank != null -> indigoAccent.copy(alpha = 0.06f)
            lesson.selected -> selectedTint.copy(alpha = 0.06f)
            else -> MaterialTheme.colorScheme.surface
        },
        border = androidx.compose.foundation.BorderStroke(
            1.dp,
            when {
                rank != null -> indigoAccent.copy(alpha = 0.55f)
                lesson.selected -> selectedTint.copy(alpha = 0.45f)
                else -> MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)
            },
        ),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Min)
                .padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier
                    .width(3.5.dp)
                    .fillMaxHeight()
                    .clip(RoundedCornerShape(50))
                    .background(accentBarColor),
            )
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        lesson.displayTitle,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (lesson.isOnlineCourse) {
                        Spacer(Modifier.width(6.dp))
                        Tag("网课", onlineAccent)
                    }
                }
                if (lesson.displaySubtitle.isNotEmpty()) {
                    Text(lesson.displaySubtitle, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Spacer(Modifier.height(3.dp))
                Text(
                    "$teacherText · $timeText",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(5.dp))
                if (lesson.selectedCount != null && lesson.limitCount != null && lesson.limitCount > 0) {
                    val ratio = (lesson.selectedCount.toFloat() / lesson.limitCount.toFloat()).coerceIn(0f, 1f)
                    val barColor = if (full || ratio >= 0.85f) WarmOrange else SuccessGreen
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(
                            Modifier
                                .width(56.dp)
                                .height(4.dp)
                                .clip(RoundedCornerShape(50))
                                .background(MaterialTheme.colorScheme.outline.copy(alpha = 0.25f)),
                        ) {
                            Box(
                                Modifier
                                    .fillMaxWidth(ratio)
                                    .fillMaxHeight()
                                    .clip(RoundedCornerShape(50))
                                    .background(barColor),
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "已选 ${lesson.selectedCount}/${lesson.limitCount}${if (full) " · 已满" else ""}",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            color = barColor,
                        )
                    }
                } else if (lesson.limitCount != null) {
                    Text(
                        "容量 ${lesson.limitCount}",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        color = SuccessGreen,
                    )
                }
            }
            Spacer(Modifier.width(8.dp))
            when {
                lesson.selected -> Tag("已选", if (lesson.isOnlineCourse) onlineAccent else SuccessGreen)
                rank != null -> Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(50))
                        .clickable(onClick = onRequestRemove),
                ) {
                    Tag("第 $rank 志愿 ×", indigoAccent)
                }
                full -> Tag("已满", WarmOrange)
                !allowAdd -> Tag("可选", if (lesson.isOnlineCourse) onlineAccent else SuccessGreen)
                else -> Surface(
                    modifier = Modifier
                        .clip(RoundedCornerShape(50))
                        .alpha(if (canAdd) 1f else 0.45f)
                        .clickable(enabled = canAdd, onClick = onAdd),
                    shape = RoundedCornerShape(50),
                    color = indigoAccent.copy(alpha = 0.12f),
                ) {
                    Text(
                        "+ 加入",
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = indigoAccent,
                    )
                }
            }
        }
    }
}

private fun selectionErrorMessage(e: Exception, fallback: String): String = when (e) {
    is CourseSelectionClient.SelectionRejected -> e.message?.takeIf { it.isNotBlank() } ?: fallback
    is java.net.SocketTimeoutException,
    is java.net.ConnectException,
    -> "暂时无法连接学校教务系统，请检查校园网或本机 VPN 后重试"
    is java.net.UnknownHostException -> "无法解析服务器地址，请检查网络连接后重试"
    is java.io.IOException -> {
        val msg = e.message?.trim().orEmpty()
        if (msg.isBlank() ||
            msg.contains("failed to connect", ignoreCase = true) ||
            msg.contains("timeout", ignoreCase = true) ||
            msg.contains("unable to resolve", ignoreCase = true)
        ) {
            "网络连接失败，请检查校园网或本机 VPN 后重试"
        } else msg
    }
    else -> e.message?.takeIf { it.isNotBlank() } ?: fallback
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
                lesson.displayTitle,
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
        SelectionDetailLine(
            "容量",
            when {
                lesson.selectedCount != null && lesson.limitCount != null -> "已选 ${lesson.selectedCount} / ${lesson.limitCount}"
                lesson.limitCount != null -> lesson.limitCount.toString()
                else -> "不限"
            },
        )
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
