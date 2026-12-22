package wiki.nufe.kebiao.ui

import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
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
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.AcademicClient
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicHubCache
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.CourseSelectionClient
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.ProgramSummary
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.SelectionPlan
import wiki.nufe.kebiao.data.SelectionTurn
import wiki.nufe.kebiao.data.cleanTurnTitle
import wiki.nufe.kebiao.data.formatCompactTurnTime
import wiki.nufe.kebiao.data.TimetableParser
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.widget.parseColor

internal enum class RoomQuickPreset(val label: String) {
    Now("现在"), Next("下节"), Evening("今晚"),
}

internal data class RoomQueryPreset(
    val date: String,
    val units: String,
    val unitsList: List<Int>,
    val label: String,
)

private val HUB_ZONE: ZoneId = ZoneId.of("Asia/Shanghai")
private val HUB_SLOTS = listOf(
    listOf(1, 2) to LocalTime.of(10, 0),
    listOf(3, 4) to LocalTime.of(11, 55),
    listOf(5, 6) to LocalTime.of(14, 40),
    listOf(7, 8) to LocalTime.of(16, 35),
    listOf(10, 11) to LocalTime.of(21, 5),
)

internal fun resolveRoomPreset(
    preset: RoomQuickPreset,
    now: ZonedDateTime = ZonedDateTime.now(HUB_ZONE),
): RoomQueryPreset {
    val shanghai = now.withZoneSameInstant(HUB_ZONE)
    val today = shanghai.toLocalDate()
    val time = shanghai.toLocalTime()
    val activeIdx = HUB_SLOTS.indexOfFirst { (_, end) -> time.isBefore(end) }
    val (targetDate, targetUnits) = when (preset) {
        RoomQuickPreset.Now -> if (activeIdx >= 0) today to HUB_SLOTS[activeIdx].first else today.plusDays(1) to listOf(1, 2)
        RoomQuickPreset.Next -> when {
            activeIdx < 0 -> today.plusDays(1) to listOf(3, 4)
            activeIdx + 1 < HUB_SLOTS.size -> today to HUB_SLOTS[activeIdx + 1].first
            else -> today.plusDays(1) to listOf(1, 2)
        }
        RoomQuickPreset.Evening -> if (time.isBefore(LocalTime.of(21, 5))) today to listOf(10, 11) else today.plusDays(1) to listOf(10, 11)
    }
    val dayPrefix = if (targetDate == today) "" else "明日 "
    return RoomQueryPreset(
        date = targetDate.toString(),
        units = targetUnits.joinToString(","),
        unitsList = targetUnits,
        label = "${dayPrefix}第 ${targetUnits.joinToString("–")} 节",
    )
}

internal data class BuildingRoomCount(val building: String, val count: Int)

internal fun aggregateRoomsByBuilding(items: List<AcademicEntry>): List<BuildingRoomCount> {
    val counts = linkedMapOf<String, Int>()
    items.forEach { entry ->
        val parts = entry.subtitle.split('·').map { it.trim() }.filter { it.isNotEmpty() && !it.endsWith("层") }
        val building = when {
            parts.size >= 2 -> parts[1]
            parts.size == 1 -> parts[0]
            else -> "其他"
        }
        counts[building] = (counts[building] ?: 0) + 1
    }
    return counts.entries
        .map { BuildingRoomCount(it.key, it.value) }
        .sortedWith(compareByDescending<BuildingRoomCount> { it.count }.thenBy { it.building })
}

internal fun gradeBarFraction(entry: AcademicEntry): Float {
    val gp = entry.grade?.gradePoint
    if (gp != null && gp > 0.0) return (gp / 5.0).toFloat().coerceIn(0.18f, 1f)
    val numeric = (entry.grade?.grade?.ifBlank { null } ?: entry.badge).toDoubleOrNull()
    if (numeric != null) return ((numeric - 40.0) / 60.0).toFloat().coerceIn(0.18f, 1f)
    return when (entry.grade?.grade?.trim() ?: entry.badge.trim()) {
        "优秀", "优", "A+", "A" -> 0.96f
        "良好", "良", "B+", "B" -> 0.82f
        "中等", "中", "C+", "C" -> 0.68f
        "及格", "合格", "D" -> 0.52f
        else -> 0.35f
    }
}

internal enum class HubPriorityCard { Selection, Exams, RecentGrades, FreeRooms }

internal const val TTL_ROOMS_MS = 5 * 60_000L

internal fun recentCurrentSemesterGrades(gradesResult: AcademicResult?): List<AcademicEntry> {
    val res = gradesResult ?: return emptyList()
    if (res.currentSemesterId != null && res.selectedSemesterId != res.currentSemesterId) {
        return emptyList()
    }
    return res.items.filter { it.grade?.published != false && it.badge != "未发布" }
}

internal fun resolveHubCardOrder(
    upcomingExams: List<AcademicEntry>,
    recentGrades: List<AcademicEntry>,
    hasSelectionActivity: Boolean = false,
): List<HubPriorityCard> = buildList {
    if (hasSelectionActivity) add(HubPriorityCard.Selection)
    if (upcomingExams.isNotEmpty()) add(HubPriorityCard.Exams)
    if (recentGrades.isNotEmpty()) add(HubPriorityCard.RecentGrades)
    add(HubPriorityCard.FreeRooms)
}

@Composable
internal fun AcademicHubOverview(
    repo: Repository,
    onOpenModule: (AcademicModule) -> Unit,
    onOpenSelectionTurn: (Int?) -> Unit = { onOpenModule(AcademicModule.CourseSelection) },
    onOpenRoomsWithPreset: (campus: Int, date: String, units: String) -> Unit,
    onClickExam: (AcademicEntry, Color) -> Unit,
    onClickGrade: (AcademicEntry, Color) -> Unit,
) {
    val context = LocalContext.current
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    fun haptic() {
        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
    }

    val epoch = remember { repo.accountEpoch }
    val hosted = Hosting.state(context).hosted
    var selectionOverview by remember(hosted) {
        mutableStateOf(CourseSelectionClient.cachedOverviewAny?.takeIf { it.hosted == hosted })
    }
    var selectionLoading by remember { mutableStateOf(false) }
    var selectionRefreshNonce by remember { mutableIntStateOf(0) }
    val initialSnap = remember { AcademicHubCache.peek() }
    var hub by remember { mutableStateOf(initialSnap ?: AcademicHubCache.Snapshot()) }
    var refreshing by remember { mutableStateOf(false) }
    var roomsRefreshNonce by remember { mutableIntStateOf(0) }
    var lastRoomsRefreshNonce by remember { mutableIntStateOf(0) }
    var roomCampus by remember { mutableIntStateOf(2) }
    var roomPreset by remember { mutableStateOf(RoomQuickPreset.Now) }
    val resolvedPreset = remember(roomPreset, roomsRefreshNonce) { resolveRoomPreset(roomPreset) }
    val roomCacheKey = "rooms:$roomCampus:${resolvedPreset.date}:${resolvedPreset.units}"
    var roomsResult by remember(roomCacheKey) { mutableStateOf(AcademicClient.cachedResult(roomCacheKey)) }
    var roomsLoading by remember { mutableStateOf(false) }

    suspend fun refreshHub(force: Boolean) {
        if (force) {
            roomsRefreshNonce++
            selectionRefreshNonce++
        }
        try {
            val loadedDisk = AcademicHubCache.peek()
                ?: withContext(Dispatchers.IO) { AcademicHubCache.load(context) }
            if (repo.accountEpoch != epoch) return
            hub = loadedDisk
            val nowMs = System.currentTimeMillis()
            val needProgram = force || loadedDisk.program?.isFresh(AcademicHubCache.TTL_PROGRAM_MS, nowMs) != true
            val needExams = force || loadedDisk.exams?.isFresh(AcademicHubCache.TTL_EXAMS_MS, nowMs) != true
            val needGrades = force || loadedDisk.grades?.isFresh(AcademicHubCache.TTL_GRADES_MS, nowMs) != true
            val needNotices = force || loadedDisk.notices?.isFresh(AcademicHubCache.TTL_NOTICES_MS, nowMs) != true
            if (!needProgram && !needExams && !needGrades && !needNotices) return

            refreshing = true
            withContext(Dispatchers.IO) {
                coroutineScope {
                    val examsJob = if (needExams) async {
                        runCatching { repo.academicClient().exams() }.getOrNull()
                    } else null
                    val programJob = if (needProgram) async {
                        runCatching { repo.academicClient().program() }.getOrNull()
                    } else null
                    val gradesJob = if (needGrades) async {
                        runCatching { repo.academicClient().latestGrades() }.getOrNull()
                    } else null
                    val noticesJob = if (needNotices) async {
                        runCatching { repo.academicClient().notices() }.getOrNull()
                    } else null

                    val newExams = examsJob?.await()
                    val newProgram = programJob?.await()
                    val newGrades = gradesJob?.await()
                    val newNotices = noticesJob?.await()
                    val ts = System.currentTimeMillis()
                    if (newExams != null || newProgram != null || newGrades != null || newNotices != null) {
                        val accepted = repo.ifAccountCurrent(epoch) {
                            AcademicHubCache.update(context) { cur ->
                                cur.copy(
                                    exams = newExams?.let { AcademicHubCache.Section(it, ts) } ?: cur.exams,
                                    program = newProgram?.let { AcademicHubCache.Section(it, ts) } ?: cur.program,
                                    grades = newGrades?.let { AcademicHubCache.Section(it, ts) } ?: cur.grades,
                                    notices = newNotices?.let { AcademicHubCache.Section(it, ts) } ?: cur.notices,
                                )
                            }
                            if (newExams != null) ExamReminders.reschedule(context)
                        }
                        if (accepted) withContext(Dispatchers.Main) {
                            if (repo.accountEpoch == epoch) AcademicHubCache.peek()?.let { hub = it }
                        }
                    }
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } finally {
            refreshing = false
        }
    }

    LaunchedEffect(Unit) {
        AcademicHubCache.version.collect {
            if (repo.accountEpoch == epoch) AcademicHubCache.peek()?.let { hub = it }
        }
    }
    LaunchedEffect(Unit) {
        refreshHub(force = false)
    }

    LaunchedEffect(hosted) {
        CourseSelectionClient.version.collect {
            val latest = CourseSelectionClient.cachedOverviewAny?.takeIf { it.hosted == hosted } ?: return@collect
            if (repo.accountEpoch == epoch) selectionOverview = latest
        }
    }
    LaunchedEffect(hosted, selectionRefreshNonce) {
        if (selectionRefreshNonce == 0 && selectionOverview == null) {
            val disk = withContext(Dispatchers.IO) { CourseSelectionClient.loadDiskOverview(context, epoch) }
            if (disk != null && repo.accountEpoch == epoch && disk.hosted == hosted) selectionOverview = disk
        }
        val shouldFetch = selectionRefreshNonce > 0 || selectionOverview == null || !CourseSelectionClient.isOverviewFresh()
        if (!shouldFetch) return@LaunchedEffect
        selectionLoading = true
        try {
            val fetched = withContext(Dispatchers.IO) {
                runCatching { CourseSelectionClient.overview(context, epoch) }.getOrNull()
            }
            if (fetched != null && repo.accountEpoch == epoch) {
                selectionOverview = fetched
            }
        } finally {
            selectionLoading = false
        }
    }

    val upcomingExams = remember(hub.exams) {
        hub.exams?.result?.items.orEmpty()
            .filterNot { it.finished }
            .sortedBy { it.exam?.startAt ?: it.subtitle }
    }
    val recentGrades = remember(hub.grades) {
        recentCurrentSemesterGrades(hub.grades?.result)
    }
    // 页面停留期间也要在批次开始和结束时更新操作提示。
    val nowSec by produceState(System.currentTimeMillis() / 1000.0, selectionOverview) {
        value = System.currentTimeMillis() / 1000.0
        val overview = selectionOverview ?: return@produceState
        val boundaries = overview.turns.flatMap { listOf(it.startAt, it.endAt) } +
            overview.plans.flatMap { listOf(it.startAt, it.endAt) }
        for (time in boundaries.distinct().sorted()) {
            if (time < value) continue
            delay((time * 1000).toLong() + 1 - System.currentTimeMillis())
            value = System.currentTimeMillis() / 1000.0
        }
    }
    val activeSelectionPlans = remember(selectionOverview) {
        selectionOverview?.plans.orEmpty().filterNot { it.status == "cancelled" }
    }
    val openSelectionTurns = remember(selectionOverview, nowSec) {
        selectionOverview?.turns.orEmpty().filter { it.endAt == 0.0 || it.endAt >= nowSec }
    }
    val hasSelectionActivity = openSelectionTurns.isNotEmpty() || activeSelectionPlans.isNotEmpty()
    val priorityCards = remember(hasSelectionActivity, upcomingExams, recentGrades) {
        resolveHubCardOrder(
            upcomingExams = upcomingExams,
            recentGrades = recentGrades,
            hasSelectionActivity = hasSelectionActivity,
        )
    }

    LaunchedEffect(roomCampus, roomPreset, roomsRefreshNonce) {
        val key = "rooms:$roomCampus:${resolvedPreset.date}:${resolvedPreset.units}"
        val cached = AcademicClient.cachedResult(key)
        roomsResult = cached
        val forced = roomsRefreshNonce != lastRoomsRefreshNonce
        if (!forced && cached != null && AcademicClient.isCacheFresh(key, TTL_ROOMS_MS)) {
            roomsLoading = false
            return@LaunchedEffect
        }
        lastRoomsRefreshNonce = roomsRefreshNonce
        roomsLoading = cached == null
        try {
            val loaded = withContext(Dispatchers.IO) {
                repo.academicClient().freeRooms(resolvedPreset.date, resolvedPreset.unitsList, roomCampus)
            }
            if (repo.ifAccountCurrent(epoch) { AcademicClient.putCachedResult(key, loaded) }) {
                roomsResult = loaded
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
        } finally {
            roomsLoading = false
        }
    }

    val currentSemesterTitle = remember(hub.exams, hub.grades) {
        hub.exams?.result?.groups?.firstOrNull { it.isCurrent }?.title
            ?: hub.grades?.result?.let { g ->
                g.semesters.firstOrNull { it.id == g.currentSemesterId }?.name
            }
            ?: "学业总览"
    }
    val examColors = remember(upcomingExams) {
        TimetableParser.courseColors(upcomingExams.map { it.title })
    }
    val recentGradeColors = remember(recentGrades) {
        TimetableParser.courseColors(recentGrades.map { it.title })
    }

    val anyRefreshing = refreshing || selectionLoading
    var userRefreshing by remember { mutableStateOf(false) }
    LaunchedEffect(anyRefreshing) { if (!anyRefreshing) userRefreshing = false }

    AppPullToRefreshBox(
        isRefreshing = userRefreshing && anyRefreshing,
        onRefresh = {
            if (!anyRefreshing) {
                userRefreshing = true
                scope.launch { refreshHub(force = true) }
            }
        },
        modifier = Modifier.fillMaxSize().safeDrawingPadding(),
    ) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp, vertical = 24.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "学业Hub",
                fontSize = 34.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = (-0.5).sp,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
        }
        Spacer(Modifier.height(4.dp))
        Text(
            currentSemesterTitle,
            fontSize = 15.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        AnimatedVisibility(
            visible = refreshing || selectionLoading,
            enter = fadeIn(tween(150)),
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

        // 1. Hero 可视化卡：毕业学分环形仪表盘
        ProgramRingCard(
            summary = hub.program?.result?.programSummary,
            loading = refreshing && hub.program == null,
            onClick = {
                haptic()
                onOpenModule(AcademicModule.Program)
            },
        )
        Spacer(Modifier.height(14.dp))

        // 2. 并列优先级卡片区（优先级：选课 > 考试 > 近期成绩 > 空教室；无选课时完全隐藏不占位）
        AnimatedVisibility(
            visible = HubPriorityCard.Selection in priorityCards,
            enter = fadeIn(tween(200)) + expandVertically(tween(240)),
            exit = fadeOut(tween(150)) + shrinkVertically(tween(200)),
        ) {
            Column {
                SelectionHeroCard(
                    plans = activeSelectionPlans,
                    openTurns = openSelectionTurns,
                    nowSec = nowSec,
                    onClickAll = {
                        haptic()
                        onOpenSelectionTurn(null)
                    },
                    onClickTurn = { turnId ->
                        haptic()
                        onOpenSelectionTurn(turnId)
                    },
                )
                Spacer(Modifier.height(14.dp))
            }
        }

        AnimatedVisibility(
            visible = HubPriorityCard.Exams in priorityCards,
            enter = fadeIn(tween(200)) + expandVertically(tween(240)),
            exit = fadeOut(tween(150)) + shrinkVertically(tween(200)),
        ) {
            Column {
                ExamTimelineCard(
                    exams = upcomingExams,
                    colorFor = { name -> parseColor(examColors[name] ?: "#4b63e0") },
                    onClickAll = {
                        haptic()
                        onOpenModule(AcademicModule.Exams)
                    },
                    onClickExam = { exam ->
                        haptic()
                        onClickExam(exam, parseColor(examColors[exam.title] ?: "#4b63e0"))
                    },
                )
                Spacer(Modifier.height(14.dp))
            }
        }

        AnimatedVisibility(
            visible = HubPriorityCard.RecentGrades in priorityCards,
            enter = fadeIn(tween(200)) + expandVertically(tween(240)),
            exit = fadeOut(tween(150)) + shrinkVertically(tween(200)),
        ) {
            Column {
                RecentGradesCard(
                    grades = recentGrades,
                    weightedGpa = hub.grades?.result?.weightedGpa,
                    colorFor = { name -> parseColor(recentGradeColors[name] ?: "#4b63e0") },
                    onClickAll = {
                        haptic()
                        onOpenModule(AcademicModule.Grades)
                    },
                    onClickGrade = { grade ->
                        haptic()
                        onClickGrade(grade, parseColor(recentGradeColors[grade.title] ?: "#4b63e0"))
                    },
                )
                Spacer(Modifier.height(14.dp))
            }
        }

        FreeRoomsBarCard(
            campus = roomCampus,
            preset = roomPreset,
            resolvedPreset = resolvedPreset,
            result = roomsResult,
            loading = roomsLoading,
            onCampusChange = { next ->
                haptic()
                roomCampus = next
            },
            onPresetChange = { next ->
                haptic()
                roomPreset = next
            },
            onOpenRooms = {
                haptic()
                onOpenRoomsWithPreset(roomCampus, resolvedPreset.date, resolvedPreset.units)
            },
        )
        Spacer(Modifier.height(14.dp))

        // 3. Bento 双列数据可视化卡：成绩绩点柱状图 + 教务通知
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            GpaMiniChartCard(
                result = hub.grades?.result,
                loading = refreshing && hub.grades == null,
                modifier = Modifier.weight(1f),
                onClick = {
                    haptic()
                    onOpenModule(AcademicModule.Grades)
                },
            )
            NoticeMiniCard(
                result = hub.notices?.result,
                loading = refreshing && hub.notices == null,
                modifier = Modifier.weight(1f),
                onClick = {
                    haptic()
                    onOpenModule(AcademicModule.Notices)
                },
            )
        }
        Spacer(Modifier.height(14.dp))

        // 4. 其余学业工具（2 列紧凑宫格，顺序固定不跳动）
        val secondaryModules = remember {
            listOf(
                AcademicModule.CourseSelection,
                AcademicModule.Exams,
                AcademicModule.Lessons,
                AcademicModule.Classes,
                AcademicModule.OtherExams,
                AcademicModule.Textbooks,
                AcademicModule.Profile,
            )
        }
        val toolColors = remember(secondaryModules) {
            TimetableParser.courseColors(secondaryModules.map { it.label })
        }
        SectionCard {
            Text(
                "更多学业工具",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(12.dp))
            secondaryModules.chunked(2).forEachIndexed { rowIdx, pair ->
                if (rowIdx > 0) Spacer(Modifier.height(10.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    pair.forEach { mod ->
                        val accent = parseColor(toolColors[mod.label] ?: "#4b63e0")
                        val sub = when (mod) {
                            AcademicModule.CourseSelection -> when {
                                selectionLoading && selectionOverview == null -> "正在查询批次…"
                                openSelectionTurns.isNotEmpty() -> "${openSelectionTurns.size} 个批次开放"
                                else -> "查看选课与代抢"
                            }
                            AcademicModule.Exams -> "待考 ${upcomingExams.size} 场"
                            AcademicModule.Rooms -> "自习教室查询"
                            AcademicModule.Lessons -> "全校课程检索"
                            AcademicModule.Classes -> "行政班课表"
                            AcademicModule.OtherExams -> "四六级等记录"
                            AcademicModule.Textbooks -> "本学期教材"
                            AcademicModule.Profile -> "个人学籍档案"
                            else -> ""
                        }
                        HubToolTile(
                            title = mod.label,
                            subtitle = sub,
                            accent = accent,
                            modifier = Modifier.weight(1f),
                            onClick = {
                                haptic()
                                onOpenModule(mod)
                            },
                        )
                    }
                    if (pair.size == 1) Spacer(Modifier.weight(1f))
                }
            }
        }

        Spacer(Modifier.height(110.dp))
    }
    }
}

@Composable
private fun ProgramRingCard(
    summary: ProgramSummary?,
    loading: Boolean,
    onClick: () -> Unit,
) {
    val progressAnim = remember { Animatable(0f) }
    LaunchedEffect(summary) {
        progressAnim.snapTo(0f)
        progressAnim.animateTo(1f, tween(650, easing = FastOutSlowInEasing))
    }
    val required = summary?.requiredCredits?.takeIf { it > 0.0 } ?: 0.0
    val totalCourses = summary?.let { it.passedCount + it.takingCount + it.failedCount + it.unrepairedCount } ?: 0
    val earnedAndTaking = summary?.let { it.passedCredits + it.inProgressCredits } ?: 0.0
    val passedRatio = when {
        summary == null -> 0f
        required > 0.0 -> (summary.passedCredits / required).toFloat().coerceIn(0f, 1f)
        totalCourses > 0 -> (summary.passedCount.toFloat() / totalCourses.toFloat()).coerceIn(0f, 1f)
        earnedAndTaking > 0.0 -> (summary.passedCredits / earnedAndTaking).toFloat().coerceIn(0f, 1f)
        else -> 0f
    }
    val takingRatio = when {
        summary == null -> 0f
        required > 0.0 -> (summary.inProgressCredits / required).toFloat().coerceIn(0f, (1f - passedRatio).coerceAtLeast(0f))
        totalCourses > 0 -> (summary.takingCount.toFloat() / totalCourses.toFloat()).coerceIn(0f, (1f - passedRatio).coerceAtLeast(0f))
        earnedAndTaking > 0.0 -> (summary.inProgressCredits / earnedAndTaking).toFloat().coerceIn(0f, (1f - passedRatio).coerceAtLeast(0f))
        else -> 0f
    }
    val pct = (passedRatio * 100f).toInt()
    val trackColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.45f)
    val passedColor = SuccessGreen
    val takingColor = Color(0xFF4B63E0)

    SectionCard(modifier = Modifier.clip(RoundedCornerShape(26.dp)).clickable(onClick = onClick)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "毕业进度",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            Text("详情", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.width(2.dp))
            Icon(
                painter = painterResource(R.drawable.ic_chevron_right),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(15.dp),
            )
        }
        Spacer(Modifier.height(14.dp))
        if (loading) {
            HubSkeletonBlock(height = 96.dp)
        } else if (summary == null) {
            Text(
                "点击查看培养方案与学分完成进度",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier.size(104.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Canvas(Modifier.fillMaxSize().padding(6.dp)) {
                        val stroke = Stroke(width = 10.dp.toPx(), cap = StrokeCap.Round)
                        val arcSize = Size(size.width, size.height)
                        drawArc(
                            color = trackColor,
                            startAngle = -90f,
                            sweepAngle = 360f,
                            useCenter = false,
                            style = stroke,
                            size = arcSize,
                        )
                        val pSweep = passedRatio * 360f * progressAnim.value
                        val tSweep = takingRatio * 360f * progressAnim.value
                        if (tSweep > 0.5f) {
                            drawArc(
                                color = takingColor,
                                startAngle = -90f + pSweep,
                                sweepAngle = tSweep,
                                useCenter = false,
                                style = stroke,
                                size = arcSize,
                            )
                        }
                        if (pSweep > 0.5f) {
                            drawArc(
                                color = passedColor,
                                startAngle = -90f,
                                sweepAngle = pSweep,
                                useCenter = false,
                                style = stroke,
                                size = arcSize,
                            )
                        }
                    }
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            if (required > 0.0) "$pct%" else formatCredit(summary.passedCredits),
                            fontSize = 22.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            "已修学分",
                            fontSize = 10.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                Spacer(Modifier.width(18.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    ProgramMetricRow(
                        dot = passedColor,
                        label = "已修学分",
                        value = if (required > 0.0) "${formatCredit(summary.passedCredits)} / ${formatCredit(required)}"
                        else formatCredit(summary.passedCredits),
                    )
                    ProgramMetricRow(
                        dot = takingColor,
                        label = "本学期在修",
                        value = "${formatCredit(summary.inProgressCredits)} 学分",
                    )
                    Text(
                        buildString {
                            append("已通过 ${summary.passedCount} 门 · 在修 ${summary.takingCount} 门")
                            if (summary.unrepairedCount > 0) append(" · 未修 ${summary.unrepairedCount}")
                            if (summary.failedCount > 0) append(" · 未过 ${summary.failedCount}")
                        },
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
private fun ProgramMetricRow(dot: Color, label: String, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(dot))
        Spacer(Modifier.width(8.dp))
        Text(label, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        Text(value, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface)
    }
}

@Composable
private fun ExamTimelineCard(
    exams: List<AcademicEntry>,
    colorFor: (String) -> Color,
    onClickAll: () -> Unit,
    onClickExam: (AcademicEntry) -> Unit,
) {
    val now = remember(exams) { OffsetDateTime.now(HUB_ZONE) }
    val preview = exams.take(3)
    val lineColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)
    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth().clickable(onClick = onClickAll),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "近期考试",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(8.dp))
            Tag("待考 ${exams.size} 场", WarmOrange)
            Spacer(Modifier.weight(1f))
            Text("全部", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.width(2.dp))
            Icon(
                painter = painterResource(R.drawable.ic_chevron_right),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(15.dp),
            )
        }
        Spacer(Modifier.height(12.dp))
        preview.forEachIndexed { idx, exam ->
            val accent = colorFor(exam.title)
            val badge = remember(exam, now) { examStatusBadge(exam, now) }
            val isLast = idx == preview.lastIndex
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .clickable { onClickExam(exam) }
                    .padding(vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Canvas(Modifier.width(18.dp).height(42.dp)) {
                    val cx = size.width / 2f
                    val cy = size.height / 2f
                    if (idx > 0) {
                        drawLine(lineColor, Offset(cx, 0f), Offset(cx, cy - 6.dp.toPx()), strokeWidth = 2.dp.toPx())
                    }
                    if (!isLast) {
                        drawLine(lineColor, Offset(cx, cy + 6.dp.toPx()), Offset(cx, size.height), strokeWidth = 2.dp.toPx())
                    }
                    drawCircle(accent, radius = 5.dp.toPx(), center = Offset(cx, cy))
                }
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        exam.title,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        listOf(exam.subtitle, exam.detail).filter(String::isNotBlank).joinToString(" · "),
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Spacer(Modifier.width(8.dp))
                Tag(
                    text = badge.label,
                    color = when (badge.tone) {
                        ExamBadgeTone.Urgent -> WarmOrange
                        ExamBadgeTone.Upcoming -> accent
                        ExamBadgeTone.Finished -> MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            }
        }
    }
}

@Composable
private fun FreeRoomsBarCard(
    campus: Int,
    preset: RoomQuickPreset,
    resolvedPreset: RoomQueryPreset,
    result: AcademicResult?,
    loading: Boolean,
    onCampusChange: (Int) -> Unit,
    onPresetChange: (RoomQuickPreset) -> Unit,
    onOpenRooms: () -> Unit,
) {
    val bars = remember(result) { aggregateRoomsByBuilding(result?.items.orEmpty()).take(4) }
    val maxCount = bars.maxOfOrNull { it.count }?.coerceAtLeast(1) ?: 1
    val barColors = remember(bars) { TimetableParser.courseColors(bars.map { it.building }) }
    val anim = remember { Animatable(0f) }
    LaunchedEffect(bars) {
        anim.snapTo(0f)
        anim.animateTo(1f, tween(450, easing = FastOutSlowInEasing))
    }

    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth().clickable(onClick = onOpenRooms),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    "此刻空教室",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.height(2.dp))
                Text(
                    "${resolvedPreset.label}" + (result?.let { " · 共 ${it.items.size} 间" } ?: ""),
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Text("详情", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.width(2.dp))
            Icon(
                painter = painterResource(R.drawable.ic_chevron_right),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(15.dp),
            )
        }
        Spacer(Modifier.height(12.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                RoomQuickPreset.entries.forEach { p ->
                    val selected = p == preset
                    Surface(
                        onClick = { onPresetChange(p) },
                        shape = RoundedCornerShape(50),
                        color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceVariant,
                        contentColor = if (selected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant,
                    ) {
                        Text(
                            p.label,
                            modifier = Modifier.padding(horizontal = 11.dp, vertical = 5.dp),
                            fontSize = 12.sp,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        )
                    }
                }
            }
            SlidingToggle(
                firstLabel = "仙林",
                secondLabel = "福建路",
                selectedIndex = if (campus == 2) 0 else 1,
                onSelect = { idx -> onCampusChange(if (idx == 0) 2 else 3) },
            )
        }
        Spacer(Modifier.height(14.dp))
        if (loading) {
            HubSkeletonBlock(height = 84.dp)
        } else if (bars.isEmpty()) {
            Text(
                "当前时段暂无可用空教室，点击右上角切换其他节次",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        } else {
            Column(
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(onClick = onOpenRooms),
                verticalArrangement = Arrangement.spacedBy(9.dp),
            ) {
                bars.forEach { row ->
                    val color = parseColor(barColors[row.building] ?: "#4b63e0")
                    val ratio = (row.count.toFloat() / maxCount).coerceIn(0.08f, 1f) * anim.value
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            row.building,
                            modifier = Modifier.width(64.dp),
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.width(8.dp))
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(10.dp)
                                .clip(RoundedCornerShape(50))
                                .background(MaterialTheme.colorScheme.surfaceVariant),
                        ) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(ratio.coerceAtLeast(0.04f))
                                    .fillMaxHeight()
                                    .clip(RoundedCornerShape(50))
                                    .background(color),
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Text(
                            "${row.count} 间",
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun GpaMiniChartCard(
    result: AcademicResult?,
    loading: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val published = remember(result) {
        result?.items.orEmpty().filter { it.grade?.published != false && it.badge != "未发布" }.take(8)
    }
    val colors = remember(published) { TimetableParser.courseColors(published.map { it.title }) }
    val semLabel = remember(result) {
        result?.let { r ->
            r.semesters.firstOrNull { it.id == r.selectedSemesterId }?.name
                ?: r.items.firstOrNull()?.grade?.semester?.ifBlank { null }
        }.orEmpty()
    }
    val gpaText = result?.weightedGpa?.let { "%.2f".format(it) } ?: "—"

    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(24.dp),
        color = MaterialTheme.colorScheme.surface,
        contentColor = MaterialTheme.colorScheme.onSurface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.75f)),
        onClick = onClick,
    ) {
        Column(Modifier.padding(16.dp).height(142.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "成绩绩点",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f),
                )
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(14.dp),
                )
            }
            if (semLabel.isNotBlank()) {
                Text(
                    semLabel,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(Modifier.height(6.dp))
            if (loading) {
                HubSkeletonBlock(height = 82.dp)
            } else {
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(
                        gpaText,
                        fontSize = 26.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(
                        "GPA",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(bottom = 4.dp),
                    )
                }
                Spacer(Modifier.weight(1f))
                if (published.isNotEmpty()) {
                    Row(
                        modifier = Modifier.fillMaxWidth().height(34.dp),
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalAlignment = Alignment.Bottom,
                    ) {
                        published.forEach { item ->
                            val frac = gradeBarFraction(item)
                            val c = parseColor(colors[item.title] ?: "#4b63e0")
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(frac)
                                    .clip(RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp, bottomStart = 2.dp, bottomEnd = 2.dp))
                                    .background(c),
                            )
                        }
                    }
                } else {
                    Text(
                        "暂无已发布成绩",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
private fun NoticeMiniCard(
    result: AcademicResult?,
    loading: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val unread = result?.unreadNotices ?: 0
    val latest = result?.items.orEmpty().take(2)

    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(24.dp),
        color = MaterialTheme.colorScheme.surface,
        contentColor = MaterialTheme.colorScheme.onSurface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.75f)),
        onClick = onClick,
    ) {
        Column(Modifier.padding(16.dp).height(142.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "教务通知",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f),
                )
                if (unread > 0) {
                    Tag("$unread 未读", WarmOrange)
                } else {
                    Icon(
                        painter = painterResource(R.drawable.ic_chevron_right),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(14.dp),
                    )
                }
            }
            Spacer(Modifier.height(10.dp))
            if (loading) {
                HubSkeletonBlock(height = 82.dp)
            } else if (latest.isEmpty()) {
                Text(
                    "暂无新通知",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    latest.forEach { n ->
                        Row(verticalAlignment = Alignment.Top) {
                            Box(
                                Modifier
                                    .padding(top = 5.dp)
                                    .size(6.dp)
                                    .clip(CircleShape)
                                    .background(if (n.badge == "未读") WarmOrange else MaterialTheme.colorScheme.outline),
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(
                                n.title,
                                fontSize = 12.sp,
                                lineHeight = 16.sp,
                                color = MaterialTheme.colorScheme.onSurface,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HubToolTile(
    title: String,
    subtitle: String,
    accent: Color,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f),
        contentColor = MaterialTheme.colorScheme.onSurface,
        onClick = onClick,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .width(3.dp)
                    .height(26.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(accent),
            )
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    title,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
                if (subtitle.isNotBlank()) {
                    Text(
                        subtitle,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

@Composable
private fun RecentGradesCard(
    grades: List<AcademicEntry>,
    weightedGpa: Double?,
    colorFor: (String) -> Color,
    onClickAll: () -> Unit,
    onClickGrade: (AcademicEntry) -> Unit,
) {
    val shown = grades.take(4)
    SectionCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "近期成绩",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(8.dp))
            Tag("已出 ${grades.size} 门", SuccessGreen)
            if (weightedGpa != null) {
                Spacer(Modifier.width(6.dp))
                Text(
                    "GPA %.2f".format(weightedGpa),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.weight(1f))
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .clickable(onClick = onClickAll)
                    .padding(horizontal = 4.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("全部", fontSize = 12.sp, color = MaterialTheme.colorScheme.primary)
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(14.dp),
                )
            }
        }
        Spacer(Modifier.height(12.dp))
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            shown.forEach { entry ->
                val accent = colorFor(entry.title)
                val meta = entry.grade
                val score = meta?.grade?.ifBlank { null } ?: entry.badge.ifBlank { "已发布" }
                val passed = meta?.passed != false
                val scoreColor = if (passed) SuccessGreen else MaterialTheme.colorScheme.error
                val sub = buildList {
                    meta?.credits?.takeIf { it > 0.0 }?.let { add("${formatCredit(it)} 学分") }
                    meta?.gradePoint?.let { add("绩点 %.2f".format(it)) }
                    meta?.courseProperty?.takeIf { it.isNotBlank() }?.let { add(it) }
                }.joinToString(" · ").ifBlank { entry.detail }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                        .clickable { onClickGrade(entry) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(28.dp)
                            .clip(RoundedCornerShape(2.dp))
                            .background(accent),
                    )
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            entry.title,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (sub.isNotBlank()) {
                            Spacer(Modifier.height(2.dp))
                            Text(
                                sub,
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    Spacer(Modifier.width(8.dp))
                    Tag(score, scoreColor)
                }
            }
        }
        if (grades.size > shown.size) {
            Spacer(Modifier.height(10.dp))
            Text(
                "还有 ${grades.size - shown.size} 门已出分，点此查看全部 →",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.primary,
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(onClick = onClickAll)
                    .padding(vertical = 2.dp),
            )
        }
    }
}

// 声明顺序即总览展示优先级，徽标和前两行共用同一套状态。
internal enum class HubSelectionStatus(val label: String, val badge: String = label) {
    MultipleWins("多门需核对", "需核对"),
    Checking("已选中 · 核对中", "核对中"),
    Pending("等待学校确认"),
    Running("● 抢课中", "执行中"),
    Monitoring("● 监控中", "执行中"),
    Retry("待重试"),
    Ready("待提交"),
    AutoRetry("等待自动重试"),
    Unplanned("待选"),
    Scheduled("✓ 待执行", "已预约"),
    Partial("部分选中"),
    Success("✓ 已选上"),
    Ended("已结束"),
    Failed("执行失败"),
}

internal fun SelectionPlan.hubStatus(nowSec: Double): HubSelectionStatus {
    val selected = selectedLessonIds.toSet() + listOfNotNull(selectedLessonId)
    val started = startAt > 0 && nowSec >= startAt
    return when {
        mode == "race" && selected.size > 1 -> HubSelectionStatus.MultipleWins
        status == "success" -> HubSelectionStatus.Success
        status == "failed" && selected.isNotEmpty() -> HubSelectionStatus.Partial
        endAt > 0 && nowSec > endAt -> HubSelectionStatus.Ended
        mode == "race" && selected.isNotEmpty() -> HubSelectionStatus.Checking
        pendingLessonIds.isNotEmpty() -> HubSelectionStatus.Pending
        status == "running" -> HubSelectionStatus.Running
        status == "monitoring" -> HubSelectionStatus.Monitoring
        status == "scheduled" && nextAttemptAt != null -> HubSelectionStatus.AutoRetry
        status == "scheduled" && started -> HubSelectionStatus.Ready
        status == "scheduled" -> HubSelectionStatus.Scheduled
        status == "failed" && started -> HubSelectionStatus.Retry
        else -> HubSelectionStatus.Failed
    }
}

@Composable
private fun SelectionHeroCard(
    plans: List<SelectionPlan>,
    openTurns: List<SelectionTurn>,
    nowSec: Double,
    onClickAll: () -> Unit,
    onClickTurn: (Int) -> Unit,
) {
    val dark = isSystemInDarkTheme()
    val indigoAccent = if (dark) Color(0xFF6C8CFF) else Color(0xFF4B63E0)
    val planTurnIds = plans.map { it.turnId }.toSet()
    val unplanned = openTurns.filter { it.id !in planTurnIds }
    val rows = buildList {
        plans.forEach { add(Triple(it, null, it.hubStatus(nowSec))) }
        unplanned.forEach { add(Triple(null, it, HubSelectionStatus.Unplanned)) }
    }.sortedBy { it.third }
    val primary = rows.firstOrNull()?.third ?: return
    val badgeText = if (primary == HubSelectionStatus.Unplanned) "${unplanned.size} 个待选" else primary.badge
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    fun accentFor(status: HubSelectionStatus) = when (status) {
        HubSelectionStatus.Success, HubSelectionStatus.Unplanned -> SuccessGreen
        HubSelectionStatus.Ended -> muted
        HubSelectionStatus.Scheduled, HubSelectionStatus.Running, HubSelectionStatus.Monitoring,
        HubSelectionStatus.AutoRetry -> indigoAccent
        else -> WarmOrange
    }
    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "选课安排",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(8.dp))
            Tag(badgeText, accentFor(primary))
            Spacer(Modifier.weight(1f))
            Text(
                "全部 ›",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.primary,
                fontWeight = FontWeight.Medium,
                modifier = Modifier
                    .clip(RoundedCornerShape(50))
                    .clickable(onClick = onClickAll)
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
        Spacer(Modifier.height(10.dp))
        rows.take(2).forEachIndexed { idx, (plan, turn, status) ->
            if (idx > 0) Spacer(Modifier.height(8.dp))
            val accent = accentFor(status)
            val rowBg = if (plan == null) {
                MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
            } else {
                accent.copy(alpha = 0.08f)
            }
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .clickable {
                        val targetId = plan?.turnId ?: turn?.id ?: return@clickable
                        onClickTurn(targetId)
                    },
                shape = RoundedCornerShape(16.dp),
                color = rowBg,
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(IntrinsicSize.Min)
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier
                            .width(3.dp)
                            .fillMaxHeight()
                            .clip(RoundedCornerShape(50))
                            .background(accent),
                    )
                    Spacer(Modifier.width(10.dp))
                    if (plan != null) {
                        val firstLesson = plan.lessons.firstOrNull()?.displayTitle?.takeIf { it.isNotBlank() }
                        Column(Modifier.weight(1f)) {
                            Text(
                                cleanTurnTitle(plan.turnName),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                when {
                                    firstLesson != null ->
                                        "已设 ${plan.lessons.size} 志愿 · 首选：$firstLesson"
                                    else -> formatCompactTurnTime(plan.startAt, plan.endAt, "", nowSec)
                                },
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Tag(status.label, accent)
                    } else if (turn != null) {
                        val inProgress = turn.startAt > 0.0 && nowSec >= turn.startAt
                        val compact = formatCompactTurnTime(turn.startAt, turn.endAt, turn.startText, nowSec)
                        Column(Modifier.weight(1f)) {
                            Text(
                                cleanTurnTitle(turn.name),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                (if (inProgress) "进行中 · $compact" else compact) + " · ${turn.limitLabel}",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Surface(
                            shape = RoundedCornerShape(50),
                            color = SuccessGreen.copy(alpha = 0.14f),
                        ) {
                            Text(
                                if (inProgress) "立即选课" else "去设志愿",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = SuccessGreen,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HubSkeletonBlock(height: androidx.compose.ui.unit.Dp) {
    val transition = rememberInfiniteTransition(label = "hub-skeleton")
    val alpha by transition.animateFloat(
        initialValue = 0.35f,
        targetValue = 0.75f,
        animationSpec = infiniteRepeatable(tween(800), RepeatMode.Reverse),
        label = "hub-skeleton-alpha",
    )
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(height)
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = alpha)),
    )
}

private fun formatCredit(value: Double): String =
    if (value == value.toLong().toDouble()) value.toLong().toString() else "%.1f".format(value)
