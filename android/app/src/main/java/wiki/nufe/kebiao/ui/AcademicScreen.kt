package wiki.nufe.kebiao.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.provider.CalendarContract
import android.view.HapticFeedbackConstants
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import java.time.DayOfWeek
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.AcademicClient
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicGroup
import wiki.nufe.kebiao.data.AcademicHubCache
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.SchoolPageException
import wiki.nufe.kebiao.data.SemesterOption
import wiki.nufe.kebiao.data.mobileCourseUnits
import wiki.nufe.kebiao.data.TimetableParser
import wiki.nufe.kebiao.data.withMobileAcademic
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.widget.parseColor

internal enum class AcademicModule(val label: String) {
    CourseSelection("抢课"), Exams("考试"), Grades("成绩"), Notices("通知"), Rooms("空教室"), Lessons("开课"),
    Program("毕业进度"), OtherExams("等级考试"), Textbooks("教材"), Classes("班级课表"), Profile("学籍");

    companion object {
        fun fromName(name: String?): AcademicModule = entries.firstOrNull { it.name == name } ?: Exams
    }
}

private const val ALL_SEMESTERS_KEY = "__ALL_SEMESTERS__"
private val SHANGHAI_ZONE: ZoneId = ZoneId.of("Asia/Shanghai")
private val TIME_ONLY_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm")

private fun academicCacheKey(
    module: AcademicModule,
    targetClass: Int?,
    targetGradeSemesterId: Int?,
    query: String,
    date: String,
    units: String,
    campus: Int,
    grade: String,
): String = when (module) {
    AcademicModule.CourseSelection -> "course_selection"
    AcademicModule.Exams -> "exams"
    AcademicModule.Grades -> "grades:${targetGradeSemesterId ?: "current"}"
    AcademicModule.Notices -> "notices"
    AcademicModule.Rooms -> "rooms:$campus:${date.trim()}:${units.trim()}"
    AcademicModule.Lessons -> "lessons:${query.trim()}"
    AcademicModule.Program -> "program"
    AcademicModule.OtherExams -> "other_exams"
    AcademicModule.Textbooks -> "textbooks"
    AcademicModule.Classes -> targetClass?.let { "class:$it" } ?: "classes:${grade.trim()}"
    AcademicModule.Profile -> "profile"
}

@Composable
internal fun AcademicScreen(
    repo: Repository,
    needsLogin: Boolean,
    onLogin: () -> Unit,
    deepLinkModule: AcademicModule? = null,
    onNeedHosting: () -> Unit = {},
    onOpenVpnSettings: () -> Unit = {},
    onSubpageChange: (Boolean) -> Unit = {},
) {
    val context = LocalContext.current
    val view = LocalView.current
    fun haptic() {
        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
    }

    val epoch = remember { repo.accountEpoch }
    val initialRoomPreset = remember { resolveRoomPreset(RoomQuickPreset.Now) }
    var activeModule by remember {
        val defaultKey = repo.defaultAcademicModule
        mutableStateOf(deepLinkModule ?: if (defaultKey == "Overview") null else AcademicModule.fromName(defaultKey))
    }
    var enteredFromOverview by remember { mutableStateOf(deepLinkModule != null) }
    var initialSelectionTurnId by remember { mutableStateOf<Int?>(null) }
    var creatingPlan by remember { mutableStateOf(false) }
    val hostedSelection = needsLogin && Hosting.state(context).hosted
    val loginRequired = needsLogin && !(hostedSelection && activeModule == AcademicModule.CourseSelection)
    var query by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(initialRoomPreset.date) }
    var showRoomDatePicker by remember { mutableStateOf(false) }
    var showRoomTimetable by remember(activeModule, needsLogin) { mutableStateOf(false) }
    var units by remember { mutableStateOf(initialRoomPreset.units) }
    var campus by remember { mutableIntStateOf(2) }
    var grade by remember { mutableStateOf((LocalDate.now().year - 2).toString()) }
    var classId by remember { mutableStateOf<Int?>(null) }
    var className by remember { mutableStateOf("") }
    val initialCached = remember(activeModule, needsLogin) {
        val m = activeModule ?: return@remember null
        if (needsLogin || m == AcademicModule.CourseSelection) null else AcademicClient.cachedResult(
            academicCacheKey(m, null, null, "", date, units, campus, grade),
        )
    }
    var selectedExamSemester by remember {
        mutableStateOf(
            initialCached?.groups?.firstOrNull { it.isCurrent }?.title
                ?: initialCached?.groups?.firstOrNull()?.title,
        )
    }
    var selectedGradeSemesterId by remember { mutableStateOf(initialCached?.selectedSemesterId) }
    var gradeSemesters by remember { mutableStateOf(initialCached?.semesters.orEmpty()) }
    var gradeCurrentSemesterId by remember { mutableStateOf(initialCached?.currentSemesterId) }
    var detailExam by remember { mutableStateOf<AcademicEntry?>(null) }
    var detailExamAccent by remember { mutableStateOf<Color?>(null) }
    var detailGrade by remember { mutableStateOf<AcademicEntry?>(null) }
    var detailGradeAccent by remember { mutableStateOf<Color?>(null) }
    var result by remember { mutableStateOf(initialCached) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var requestJob by remember { mutableStateOf<Job?>(null) }
    var requestGeneration by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()

    val hideNavigation = !loginRequired && activeModule != null && (enteredFromOverview || creatingPlan)
    LaunchedEffect(hideNavigation) { onSubpageChange(hideNavigation) }
    BackHandler(enabled = !loginRequired && activeModule != null && enteredFromOverview) {
        initialSelectionTurnId = null
        activeModule = null
        enteredFromOverview = false
    }

    suspend fun request(
        targetClass: Int?,
        requestedModule: AcademicModule,
        targetGradeSemesterId: Int?,
    ): AcademicResult = withContext(Dispatchers.IO) {
        val client = repo.academicClient()
        when (requestedModule) {
            AcademicModule.CourseSelection -> error("CourseSelection uses CourseSelectionClient")
            AcademicModule.Exams -> client.exams()
            AcademicModule.Grades -> client.grades(targetGradeSemesterId)
            AcademicModule.Notices -> client.notices()
            AcademicModule.Rooms -> client.freeRooms(date, units.split(',', '，').mapNotNull { it.trim().toIntOrNull() }, campus)
            AcademicModule.Lessons -> client.lessons(query.trim())
            AcademicModule.Program -> client.program()
            AcademicModule.OtherExams -> client.otherExams()
            AcademicModule.Textbooks -> client.textbooks()
            AcademicModule.Classes -> targetClass?.let { client.adminclass(it, className) } ?: client.adminclasses(grade.trim())
            AcademicModule.Profile -> client.profile()
        }
    }

    fun applyLoadedState(requestedModule: AcademicModule, loaded: AcademicResult, requestedGradeSemesterId: Int?) {
        result = loaded
        if (requestedModule == AcademicModule.Exams) {
            val validKeys = loaded.groups.map { it.title }.toSet()
            if (selectedExamSemester != ALL_SEMESTERS_KEY && selectedExamSemester !in validKeys) {
                selectedExamSemester = loaded.groups.firstOrNull { it.isCurrent }?.title
                    ?: loaded.groups.firstOrNull()?.title
            }
        } else if (requestedModule == AcademicModule.Grades) {
            if (loaded.semesters.isNotEmpty()) gradeSemesters = loaded.semesters
            if (loaded.currentSemesterId != null) gradeCurrentSemesterId = loaded.currentSemesterId
            if (requestedGradeSemesterId != null) {
                selectedGradeSemesterId = requestedGradeSemesterId
            } else if (selectedGradeSemesterId == null && loaded.selectedSemesterId != null) {
                selectedGradeSemesterId = loaded.selectedSemesterId
            }
        }
    }

    fun reload(
        targetClass: Int? = classId,
        targetGradeSemesterId: Int? = selectedGradeSemesterId,
        manual: Boolean = false,
    ) {
        val requestedModule = activeModule ?: return
        if (needsLogin || requestedModule == AcademicModule.CourseSelection) return
        val key = academicCacheKey(requestedModule, targetClass, targetGradeSemesterId, query, date, units, campus, grade)
        val generation = ++requestGeneration
        requestJob?.cancel()
        requestJob = scope.launch {
            loading = true
            error = null
            try {
                val loaded = request(targetClass, requestedModule, targetGradeSemesterId)
                val accepted = withContext(Dispatchers.IO) {
                    repo.ifAccountCurrent(epoch) {
                        AcademicClient.putCachedResult(key, loaded)
                        val section = AcademicHubCache.Section(loaded, System.currentTimeMillis())
                        when (requestedModule) {
                            AcademicModule.Exams -> {
                                AcademicHubCache.update(context) { it.copy(exams = section) }
                                ExamReminders.reschedule(context)
                            }
                            AcademicModule.Program -> AcademicHubCache.update(context) { it.copy(program = section) }
                            AcademicModule.Notices -> AcademicHubCache.update(context) { it.copy(notices = section) }
                            AcademicModule.Grades -> {
                                loaded.selectedSemesterId?.let { AcademicClient.putCachedResult("grades:$it", loaded) }
                                // 查往期成绩只更新该学期，避免覆盖总览与本学期出分通知基线。
                                if (loaded.selectedSemesterId == loaded.currentSemesterId) {
                                    AcademicClient.putCachedResult("grades:current", loaded)
                                    if (loaded.items.any { it.grade?.published == true }) {
                                        AcademicHubCache.update(context) { it.copy(grades = section) }
                                    }
                                }
                            }
                            else -> Unit
                        }
                    }
                }
                if (accepted && generation == requestGeneration && repo.accountEpoch == epoch) {
                    applyLoadedState(requestedModule, loaded, targetGradeSemesterId)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                if (generation == requestGeneration) {
                    val msg = e.message ?: "读取教务数据失败"
                    if (result == null) {
                        error = msg
                    } else if (manual) {
                        Toast.makeText(context, "$msg，已保留当前内容", Toast.LENGTH_SHORT).show()
                    }
                }
            } finally {
                if (generation == requestGeneration) loading = false
            }
        }
    }

    LaunchedEffect(activeModule, needsLogin) {
        requestJob?.cancel()
        val target = activeModule ?: return@LaunchedEffect
        if (target == AcademicModule.CourseSelection) {
            loading = false
            error = null
            result = null
            return@LaunchedEffect
        }
        initialSelectionTurnId = null
        classId = null
        className = ""
        selectedExamSemester = null
        selectedGradeSemesterId = null
        gradeSemesters = emptyList()
        gradeCurrentSemesterId = null
        detailExam = null
        detailExamAccent = null
        detailGrade = null
        error = null
        val key = academicCacheKey(target, null, null, query, date, units, campus, grade)
        val cached = if (needsLogin) null else AcademicClient.cachedResult(key)
        if (cached != null) {
            applyLoadedState(target, cached, null)
        } else {
            result = null
        }
        reload(targetClass = null, targetGradeSemesterId = null)
    }

    if (loginRequired) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .padding(24.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                "学业Hub",
                fontSize = 34.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = (-0.5).sp,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(Modifier.height(10.dp))
            Text(
                "登录学校账号后可读取考试、成绩和更多教务数据。",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(18.dp))
            Button(
                onClick = {
                    haptic()
                    onLogin()
                },
                shape = RoundedCornerShape(16.dp),
            ) { Text("登录学校账号") }
            if (hostedSelection) {
                TextButton(onClick = {
                    enteredFromOverview = true
                    activeModule = AcademicModule.CourseSelection
                }) { Text("查看托管抢课计划") }
            }
        }
        return
    }

    val currentModule = activeModule
    val examGroups = if (currentModule == AcademicModule.Exams) result?.groups.orEmpty() else emptyList()
    val courseColors = remember(result, currentModule) {
        if (currentModule == AcademicModule.Exams || currentModule == AcademicModule.Grades) {
            val names = buildList {
                result?.items?.forEach { add(it.title) }
                result?.groups?.forEach { group -> group.items.forEach { add(it.title) } }
            }
            TimetableParser.courseColors(names)
        } else emptyMap()
    }
    fun colorForCourse(name: String): Color = parseColor(courseColors[name] ?: "#4b63e0")
    val defaultSemesterKey = examGroups.firstOrNull { it.isCurrent }?.title ?: examGroups.firstOrNull()?.title
    val activeSemesterKey = selectedExamSemester ?: defaultSemesterKey
    val selectedGroup: AcademicGroup? = if (activeSemesterKey == ALL_SEMESTERS_KEY) null
        else examGroups.firstOrNull { it.title == activeSemesterKey }
    val summaryText = result?.let { data ->
        if (currentModule == AcademicModule.Exams && examGroups.isNotEmpty()) {
            when {
                selectedGroup == null -> {
                    val upcoming = data.items.count { !it.finished }
                    "全部学期共 ${data.items.size} 场 · 待考 $upcoming 场"
                }
                selectedGroup.isCurrent -> {
                    val upcoming = selectedGroup.items.count { !it.finished }
                    val finished = selectedGroup.items.size - upcoming
                    when {
                        selectedGroup.items.isEmpty() -> "本学期待考 0 场"
                        finished > 0 -> "本学期待考 $upcoming 场 · 已结束 $finished 场"
                        else -> "本学期待考 $upcoming 场"
                    }
                }
                else -> {
                    val upcoming = selectedGroup.items.count { !it.finished }
                    val finished = selectedGroup.items.size - upcoming
                    when {
                        selectedGroup.items.isEmpty() -> "本学期暂无考试记录"
                        upcoming > 0 -> "待考 $upcoming 场 · 已结束 $finished 场"
                        else -> "共 ${selectedGroup.items.size} 场 · 已全部结束"
                    }
                }
            }
        } else data.summary
    }

    AnimatedContent(
        targetState = currentModule != null,
        modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            (slideInHorizontally(tween(340, easing = QuadraticEaseInOut)) { if (targetState) it / 5 else -it / 5 } +
                fadeIn(tween(180))) togetherWith
                (slideOutHorizontally(tween(280, easing = QuadraticEaseInOut)) { if (targetState) -it / 5 else it / 5 } +
                    fadeOut(tween(150)))
        },
        label = "academic-hub-subpage",
    ) { inSubpage ->
        if (!inSubpage) {
            AcademicHubOverview(
                repo = repo,
                onOpenModule = { mod ->
                    enteredFromOverview = true
                    activeModule = mod
                },
                onOpenSelectionTurn = { turnId ->
                    initialSelectionTurnId = turnId
                    enteredFromOverview = true
                    activeModule = AcademicModule.CourseSelection
                },
                onOpenRoomsWithPreset = { c, d, u ->
                    campus = c
                    date = d
                    units = u
                    enteredFromOverview = true
                    activeModule = AcademicModule.Rooms
                },
                onClickExam = { exam, accent ->
                    detailExam = exam
                    detailExamAccent = accent
                },
                onClickGrade = { gradeEntry, accent ->
                    detailGrade = gradeEntry
                    detailGradeAccent = accent
                },
            )
        } else if (currentModule == AcademicModule.CourseSelection) {
            CourseSelectionScreen(
                onNeedHosting = onNeedHosting,
                onOpenVpnSettings = onOpenVpnSettings,
                onBack = {
                    initialSelectionTurnId = null
                    activeModule = null
                    enteredFromOverview = false
                },
                backLabel = if (enteredFromOverview) "返回" else "总览",
                initialTurnId = initialSelectionTurnId,
                onInitialTurnConsumed = { initialSelectionTurnId = null },
                onCreatingChange = { creatingPlan = it },
            )
        } else {
            val module = currentModule ?: AcademicModule.Exams
            Box(Modifier.fillMaxSize()) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .safeDrawingPadding()
                        .padding(start = 24.dp, end = 24.dp, top = 24.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .clickable {
                                haptic()
                                activeModule = null
                                enteredFromOverview = false
                            }
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.ic_chevron_right),
                            contentDescription = "返回",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier
                                .size(18.dp)
                                .graphicsLayer { rotationZ = 180f },
                        )
                        Spacer(Modifier.width(4.dp))
                        Text(
                            if (enteredFromOverview) "返回" else "总览",
                            fontSize = 15.sp,
                            color = MaterialTheme.colorScheme.primary,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                    Spacer(Modifier.height(6.dp))
                    var userRefreshing by remember { mutableStateOf(false) }
                    LaunchedEffect(loading) { if (!loading) userRefreshing = false }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            module.label,
                            fontSize = 34.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = (-0.5).sp,
                            color = MaterialTheme.colorScheme.onBackground,
                            modifier = Modifier.weight(1f),
                        )
                        if (module == AcademicModule.Rooms) {
                            TextButton(onClick = { haptic(); showRoomTimetable = true }) { Text("教室课表") }
                        }
                    }
                    AnimatedContent(
                        targetState = module,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                        transitionSpec = {
                            val forward = targetState.ordinal > initialState.ordinal
                            val springSpec = spring<IntOffset>(dampingRatio = 0.72f, stiffness = 360f)
                            (slideInHorizontally(springSpec) { if (forward) -it / 18 else it / 18 } +
                                slideInVertically(springSpec) { it / 16 } +
                                fadeIn(tween(160))) togetherWith fadeOut(tween(120))
                        },
                        label = "academic-module-page",
                    ) { targetModule ->
                        Column(Modifier.fillMaxSize()) {
                            Spacer(Modifier.height(4.dp))
                            if (targetModule != AcademicModule.Program) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        if (targetModule == module) summaryText.orEmpty() else "",
                                        modifier = Modifier.weight(1f),
                                        color = MaterialTheme.colorScheme.primary,
                                        style = MaterialTheme.typography.titleSmall,
                                    )
                                if (targetModule == AcademicModule.Exams && module == AcademicModule.Exams && examGroups.isNotEmpty()) {
                                    val examOptions = buildList {
                                        examGroups.forEach { g ->
                                            add(SemesterPillOption(g.title, g.title, if (g.isCurrent) "${g.title} · 本学期" else g.title))
                                        }
                                        if (examGroups.size > 1) {
                                            add(SemesterPillOption(ALL_SEMESTERS_KEY, "全部学期", "全部学期"))
                                        }
                                    }
                                    SemesterDropdownPill(
                                        options = examOptions,
                                        selectedKey = activeSemesterKey,
                                        onSelect = { key ->
                                            haptic()
                                            selectedExamSemester = key
                                        },
                                    )
                                } else if (targetModule == AcademicModule.Grades && module == AcademicModule.Grades && gradeSemesters.isNotEmpty()) {
                                    val gradeOptions = gradeSemesters.map { opt ->
                                        val isCur = gradeCurrentSemesterId != null && opt.id == gradeCurrentSemesterId
                                        SemesterPillOption(
                                            key = opt.id.toString(),
                                            label = opt.name,
                                            menuLabel = if (isCur) "${opt.name} · 本学期" else opt.name,
                                        )
                                    }
                                    val activeGradeKey = (selectedGradeSemesterId ?: gradeSemesters.first().id).toString()
                                    SemesterDropdownPill(
                                        options = gradeOptions,
                                        selectedKey = activeGradeKey,
                                        onSelect = { key ->
                                            val sid = key.toIntOrNull() ?: return@SemesterDropdownPill
                                            haptic()
                                            if (sid != selectedGradeSemesterId) {
                                                selectedGradeSemesterId = sid
                                                val cached = AcademicClient.cachedResult("grades:$sid")
                                                result = cached
                                                reload(targetGradeSemesterId = sid)
                                            }
                                        },
                                    )
                                }
                            }
                            }
                            Spacer(Modifier.height(12.dp))
                            when (targetModule) {
                                AcademicModule.Rooms -> {
                                    Row(
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Surface(
                                            onClick = {
                                                haptic()
                                                showRoomDatePicker = true
                                            },
                                            modifier = Modifier
                                                .weight(1f)
                                                .height(56.dp),
                                            shape = RoundedCornerShape(16.dp),
                                            color = MaterialTheme.colorScheme.surface,
                                            contentColor = MaterialTheme.colorScheme.onSurface,
                                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                                        ) {
                                            Row(
                                                modifier = Modifier
                                                    .fillMaxSize()
                                                    .padding(horizontal = 14.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                            ) {
                                                Column(Modifier.weight(1f)) {
                                                    Text(
                                                        "日期",
                                                        fontSize = 11.sp,
                                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                    )
                                                    Text(
                                                        formatRoomDateLabel(date),
                                                        fontSize = 14.sp,
                                                        fontWeight = FontWeight.Medium,
                                                        color = MaterialTheme.colorScheme.onSurface,
                                                        maxLines = 1,
                                                    )
                                                }
                                                Icon(
                                                    painter = painterResource(R.drawable.ic_chevron_right),
                                                    contentDescription = "选择日期",
                                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                                    modifier = Modifier
                                                        .size(16.dp)
                                                        .graphicsLayer { rotationZ = 90f },
                                                )
                                            }
                                        }
                                        RoomUnitsDropdownButton(
                                            date = date,
                                            units = units,
                                            modifier = Modifier.weight(1f),
                                            onHaptic = ::haptic,
                                            onSelect = { nextDate, nextUnits ->
                                                val changed = nextDate != date || nextUnits != units
                                                date = nextDate
                                                units = nextUnits
                                                if (changed) reload()
                                            },
                                        )
                                    }
                                    Row(
                                        modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        SlidingToggle(
                                            firstLabel = "仙林",
                                            secondLabel = "福建路",
                                            selectedIndex = if (campus == 2) 0 else 1,
                                            onSelect = { index ->
                                                haptic()
                                                campus = if (index == 0) 2 else 3
                                                reload()
                                            },
                                        )
                                        Button(
                                            onClick = {
                                                haptic()
                                                reload()
                                            },
                                            shape = RoundedCornerShape(16.dp),
                                        ) { Text("查询") }
                                    }
                                }
                                AcademicModule.Lessons -> Row(
                                    modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    OutlinedTextField(
                                        value = query,
                                        onValueChange = { query = it },
                                        modifier = Modifier.weight(1f),
                                        label = { Text("课程 / 代码 / 教师") },
                                        singleLine = true,
                                        shape = RoundedCornerShape(16.dp),
                                        trailingIcon = {
                                            if (query.isNotEmpty()) {
                                                Text(
                                                    "清除",
                                                    modifier = Modifier
                                                        .clickable {
                                                            haptic()
                                                            query = ""
                                                        }
                                                        .padding(horizontal = 8.dp),
                                                    color = MaterialTheme.colorScheme.primary,
                                                    style = MaterialTheme.typography.labelMedium,
                                                )
                                            }
                                        },
                                    )
                                    Button(
                                        onClick = {
                                            haptic()
                                            reload()
                                        },
                                        shape = RoundedCornerShape(16.dp),
                                    ) { Text("搜索") }
                                }
                                AcademicModule.Classes -> Row(
                                    modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    OutlinedTextField(
                                        value = grade,
                                        onValueChange = { grade = it },
                                        modifier = Modifier.weight(1f),
                                        label = { Text("年级，如2024") },
                                        enabled = classId == null,
                                        singleLine = true,
                                        shape = RoundedCornerShape(16.dp),
                                    )
                                    Button(
                                        onClick = {
                                            haptic()
                                            if (classId == null) reload() else {
                                                classId = null
                                                className = ""
                                                reload(null)
                                            }
                                        },
                                        shape = RoundedCornerShape(16.dp),
                                    ) { Text(if (classId == null) "搜索" else "班级列表") }
                                }
                                else -> Unit
                            }
                            AppPullToRefreshBox(
                                isRefreshing = userRefreshing && loading,
                                onRefresh = {
                                    if (!loading) {
                                        userRefreshing = true
                                        reload(manual = true)
                                    }
                                },
                                modifier = Modifier.weight(1f).fillMaxWidth(),
                            ) {
                            if (targetModule != module || (loading && result == null)) {
                                Column(
                                    modifier = Modifier.fillMaxWidth().padding(40.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                ) {
                                    CircularProgressIndicator(color = MaterialTheme.colorScheme.primary)
                                    Spacer(Modifier.height(10.dp))
                                    Text(
                                        "正在读取教务数据…",
                                        fontSize = 14.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            } else if (error != null) {
                                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                                    SectionCard {
                                        Text("暂时无法读取", color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
                                        Spacer(Modifier.height(4.dp))
                                        Text(error ?: "", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                                        Spacer(Modifier.height(12.dp))
                                        Button(
                                            onClick = {
                                                haptic()
                                                reload()
                                            },
                                            shape = RoundedCornerShape(16.dp),
                                        ) { Text("重新加载") }
                                    }
                                }
                            } else if (targetModule == AcademicModule.Program && result != null) {
                                ProgramDetailContent(result = requireNotNull(result), haptic = ::haptic)
                            } else {
                                val data = result
                                val now = remember(result, activeSemesterKey) { OffsetDateTime.now(SHANGHAI_ZONE) }
                                LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    if (targetModule == AcademicModule.Exams && data != null) {
                                        if (examGroups.isNotEmpty()) {
                                            if (selectedGroup != null) {
                                                if (selectedGroup.items.isEmpty()) {
                                                    item {
                                                        SectionCard {
                                                            Text(
                                                                if (selectedGroup.isCurrent) "本学期暂未发布考试安排" else "该学期暂无考试记录",
                                                                fontSize = 15.sp,
                                                                fontWeight = FontWeight.SemiBold,
                                                                color = MaterialTheme.colorScheme.onSurface,
                                                            )
                                                        }
                                                    }
                                                } else {
                                                    examPartitionItems(
                                                        items = selectedGroup.items,
                                                        now = now,
                                                        colorFor = ::colorForCourse,
                                                        onClickExam = { exam ->
                                                            haptic()
                                                            detailExam = exam
                                                            detailExamAccent = colorForCourse(exam.title)
                                                        },
                                                    )
                                                }
                                            } else {
                                                examGroups.forEach { group ->
                                                    item(key = "header:${group.title}") {
                                                        Row(
                                                            modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                                                            verticalAlignment = Alignment.Bottom,
                                                        ) {
                                                            Text(
                                                                if (group.isCurrent) "${group.title}（本学期）" else group.title,
                                                                modifier = Modifier.weight(1f),
                                                                style = MaterialTheme.typography.titleMedium,
                                                                fontWeight = FontWeight.SemiBold,
                                                                color = MaterialTheme.colorScheme.onBackground,
                                                            )
                                                            Text(
                                                                if (group.items.isEmpty()) "暂无安排" else "${group.items.size} 场",
                                                                color = if (group.items.isEmpty()) MaterialTheme.colorScheme.onSurfaceVariant
                                                                    else MaterialTheme.colorScheme.primary,
                                                                style = MaterialTheme.typography.labelLarge,
                                                            )
                                                        }
                                                    }
                                                    if (group.items.isNotEmpty()) {
                                                        examPartitionItems(
                                                            items = group.items,
                                                            now = now,
                                                            colorFor = ::colorForCourse,
                                                            showFinishedDivider = false,
                                                            onClickExam = { exam ->
                                                                haptic()
                                                                detailExam = exam
                                                                detailExamAccent = colorForCourse(exam.title)
                                                            },
                                                        )
                                                    }
                                                }
                                            }
                                        } else if (data.items.isNotEmpty()) {
                                            examPartitionItems(
                                                items = data.items,
                                                now = now,
                                                colorFor = ::colorForCourse,
                                                onClickExam = { exam ->
                                                    haptic()
                                                    detailExam = exam
                                                    detailExamAccent = colorForCourse(exam.title)
                                                },
                                            )
                                        } else {
                                            item {
                                                Text(
                                                    emptyAcademicMessage(targetModule, query, classId),
                                                    modifier = Modifier.padding(vertical = 24.dp),
                                                    fontSize = 14.sp,
                                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                )
                                            }
                                        }
                                    } else {
                                        val shown = data?.items.orEmpty()
                                        items(shown) { item ->
                                            val isGrade = targetModule == AcademicModule.Grades
                                            val isClickableClass = targetModule == AcademicModule.Classes && classId == null
                                            val gradeAccent = if (isGrade) colorForCourse(item.title) else null
                                            AcademicCard(
                                                item = item,
                                                clickable = isClickableClass || isGrade,
                                                accentColor = gradeAccent,
                                                useGradeBadge = isGrade,
                                                onClick = {
                                                    if (isGrade) {
                                                        haptic()
                                                        detailGrade = item
                                                    } else if (isClickableClass && item.id != null) {
                                                        haptic()
                                                        classId = item.id
                                                        className = item.title
                                                        result = null
                                                        reload(item.id)
                                                    }
                                                },
                                            )
                                        }
                                        if (shown.isEmpty()) item {
                                            Text(
                                                emptyAcademicMessage(targetModule, query, classId),
                                                modifier = Modifier.padding(vertical = 24.dp),
                                                fontSize = 14.sp,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            )
                                        }
                                    }
                                    item { Spacer(Modifier.height(if (enteredFromOverview) 96.dp else 160.dp)) }
                                }
                            }
                            }
                        }
                    }
                }

            }
        }
    }

    detailExam?.let { exam ->
        ExamDetailDialog(
            entry = exam,
            accentColor = detailExamAccent ?: colorForCourse(exam.title),
            onCopy = {
                haptic()
                val text = buildExamCopyText(exam)
                val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                clipboard?.setPrimaryClip(ClipData.newPlainText("考试安排", text))
                Toast.makeText(context, "已复制考场信息", Toast.LENGTH_SHORT).show()
            },
            onAddCalendar = {
                haptic()
                addExamToCalendar(context, exam)
            },
            onDismiss = {
                haptic()
                detailExam = null
                detailExamAccent = null
            },
        )
    }

    detailGrade?.let { item ->
        GradeDetailDialog(
            entry = item,
            accentColor = detailGradeAccent ?: colorForCourse(item.title),
            onDismiss = {
                haptic()
                detailGrade = null
                detailGradeAccent = null
            },
        )
    }

    if (showRoomTimetable && epoch == repo.accountEpoch) {
        ClassroomDialog(
            search = { name, page ->
                repo.withMobileAcademic(epoch) { client, code ->
                    val semester = repo.cached()?.payload?.semesterId?.toIntOrNull()
                        ?: throw SchoolPageException("请先重新导入本学期课表。")
                    client.searchRooms(code, semester, name, page)
                }
            },
            load = { room ->
                repo.withMobileAcademic(epoch) { client, code ->
                    val payload = repo.cached()?.payload ?: throw SchoolPageException("请先重新导入本学期课表。")
                    client.roomTimetable(code, room, payload)
                }
            },
            onDismiss = { showRoomTimetable = false },
        )
    }
    if (showRoomDatePicker) {
        RoomDatePickerDialog(
            initialDate = date,
            onConfirm = { picked ->
                haptic()
                showRoomDatePicker = false
                if (picked != date) {
                    date = picked
                    reload()
                }
            },
            onDismiss = {
                haptic()
                showRoomDatePicker = false
            },
        )
    }
}

internal fun roomDateToUtcMillis(date: String): Long {
    val parsed = runCatching { LocalDate.parse(date.trim()) }
        .getOrElse { LocalDate.now(ZoneId.of("Asia/Shanghai")) }
    return parsed.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
}

internal fun utcMillisToRoomDate(millis: Long): String =
    Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate().toString()

internal fun formatRoomDateLabel(date: String): String {
    val parsed = runCatching { LocalDate.parse(date.trim()) }.getOrNull() ?: return date
    val weekday = when (parsed.dayOfWeek) {
        DayOfWeek.MONDAY -> "周一"
        DayOfWeek.TUESDAY -> "周二"
        DayOfWeek.WEDNESDAY -> "周三"
        DayOfWeek.THURSDAY -> "周四"
        DayOfWeek.FRIDAY -> "周五"
        DayOfWeek.SATURDAY -> "周六"
        DayOfWeek.SUNDAY -> "周日"
    }
    return "${parsed.monthValue}月${parsed.dayOfMonth}日 $weekday"
}

internal fun formatRoomUnitsLabel(units: String): String {
    val nums = units.split(',', '，').mapNotNull { it.trim().toIntOrNull() }.distinct().sorted()
    if (nums.isEmpty()) return "选择节次"
    if (nums.size == 1) return "第 ${nums.first()} 节"
    val contiguous = nums.zipWithNext().all { (a, b) -> b == a + 1 }
    return if (contiguous) "第 ${nums.first()}–${nums.last()} 节" else "第 ${nums.joinToString(",")} 节"
}

internal data class RoomUnitSlotOption(val numbers: IntRange) {
    val units = numbers.joinToString(",")
    val label = formatRoomUnitsLabel(units)
    val period = when (numbers.first) {
        in 1..5 -> "上午"
        in 6..10 -> "下午"
        else -> "晚间"
    }
    val endTime: LocalTime = mobileCourseUnits[numbers.last - 1].second.let { LocalTime.of(it / 100, it % 100) }
}

internal val ROOM_DAILY_SLOTS = listOf(1..2, 3..4, 5..5, 6..7, 8..9, 10..10, 11..13).map(::RoomUnitSlotOption)
private val ROOM_ALL_DAY_SLOTS = (ROOM_DAILY_SLOTS + listOf(1..5, 6..10).map(::RoomUnitSlotOption) +
    (1..mobileCourseUnits.size).map { RoomUnitSlotOption(it..it) }).distinctBy { it.units }

internal fun remainingRoomSlots(
    selectedDate: String,
    now: ZonedDateTime = ZonedDateTime.now(SHANGHAI_ZONE),
): List<RoomUnitSlotOption> {
    val shanghai = now.withZoneSameInstant(SHANGHAI_ZONE)
    val today = shanghai.toLocalDate()
    val parsed = runCatching { LocalDate.parse(selectedDate.trim()) }.getOrNull()
    if (parsed == null || parsed != today) return ROOM_DAILY_SLOTS
    val time = shanghai.toLocalTime()
    return ROOM_DAILY_SLOTS.filter { slot -> time.isBefore(slot.endTime) }
}

@Composable
private fun RoomUnitsDropdownButton(
    date: String,
    units: String,
    modifier: Modifier = Modifier,
    onHaptic: () -> Unit,
    onSelect: (nextDate: String, nextUnits: String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    var showAllDay by remember { mutableStateOf(false) }
    val normalizedUnits = remember(units) {
        units.split(',', '，').mapNotNull { it.trim().toIntOrNull() }.distinct().sorted().joinToString(",")
    }
    val density = LocalDensity.current
    val gapPx = with(density) { 6.dp.roundToPx() }
    val marginPx = with(density) { 12.dp.roundToPx() }
    val positionProvider = remember(gapPx, marginPx) {
        object : PopupPositionProvider {
            override fun calculatePosition(
                anchorBounds: IntRect,
                windowSize: IntSize,
                layoutDirection: LayoutDirection,
                popupContentSize: IntSize,
            ): IntOffset {
                val x = (anchorBounds.right - popupContentSize.width)
                    .coerceIn(marginPx, (windowSize.width - popupContentSize.width - marginPx).coerceAtLeast(marginPx))
                val y = (anchorBounds.bottom + gapPx)
                    .coerceAtMost((windowSize.height - popupContentSize.height - marginPx).coerceAtLeast(marginPx))
                return IntOffset(x, y)
            }
        }
    }

    Box(modifier = modifier) {
        Surface(
            onClick = {
                onHaptic()
                showAllDay = false
                expanded = true
            },
            modifier = Modifier
                .fillMaxWidth()
                .height(56.dp),
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surface,
            contentColor = MaterialTheme.colorScheme.onSurface,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "节次",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        formatRoomUnitsLabel(units),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                    )
                }
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = "选择节次",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .size(16.dp)
                        .graphicsLayer { rotationZ = 90f },
                )
            }
        }
        if (expanded) {
            val remaining = remember(date, expanded) { remainingRoomSlots(date) }
            val tomorrowDate = remember(expanded) { LocalDate.now(SHANGHAI_ZONE).plusDays(1).toString() }
            Popup(
                popupPositionProvider = positionProvider,
                onDismissRequest = {
                    expanded = false
                    showAllDay = false
                },
                properties = PopupProperties(focusable = true),
            ) {
                Surface(
                    modifier = Modifier.width(196.dp),
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surface,
                    contentColor = MaterialTheme.colorScheme.onSurface,
                    shadowElevation = 8.dp,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.7f)),
                ) {
                    AnimatedContent(
                        targetState = showAllDay,
                        transitionSpec = {
                            (slideInHorizontally(tween(180)) { if (targetState) it / 3 else -it / 3 } +
                                fadeIn(tween(140))) togetherWith
                                (slideOutHorizontally(tween(150)) { if (targetState) -it / 3 else it / 3 } +
                                    fadeOut(tween(120)))
                        },
                        label = "room-units-submenu",
                    ) { inAllDay ->
                        Column(modifier = Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()).padding(vertical = 6.dp)) {
                            if (!inAllDay) {
                                if (remaining.isEmpty()) {
                                    Text(
                                        "今日剩余节次已结束",
                                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    RoomUnitPopupRow(
                                        label = "明日 第 1–2 节",
                                        trailing = "上午",
                                        active = date == tomorrowDate && normalizedUnits == "1,2",
                                        onClick = {
                                            onHaptic()
                                            expanded = false
                                            onSelect(tomorrowDate, "1,2")
                                        },
                                    )
                                } else {
                                    remaining.forEachIndexed { idx, slot ->
                                        val active = normalizedUnits == slot.units
                                        val tag = when (idx) {
                                            0 -> "当前"
                                            1 -> "下节"
                                            else -> slot.period
                                        }
                                        RoomUnitPopupRow(
                                            label = slot.label,
                                            trailing = tag,
                                            active = active,
                                            onClick = {
                                                onHaptic()
                                                expanded = false
                                                onSelect(date, slot.units)
                                            },
                                        )
                                    }
                                }
                                HorizontalDivider(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.5f),
                                )
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            onHaptic()
                                            showAllDay = true
                                        }
                                        .padding(horizontal = 14.dp, vertical = 9.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    Text(
                                        "全天",
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    Icon(
                                        painter = painterResource(R.drawable.ic_chevron_right),
                                        contentDescription = "展开全天节次",
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(14.dp),
                                    )
                                }
                            } else {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            onHaptic()
                                            showAllDay = false
                                        }
                                        .padding(horizontal = 12.dp, vertical = 7.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Icon(
                                        painter = painterResource(R.drawable.ic_chevron_right),
                                        contentDescription = "返回",
                                        tint = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier
                                            .size(14.dp)
                                            .graphicsLayer { rotationZ = 180f },
                                    )
                                    Spacer(Modifier.width(4.dp))
                                    Text(
                                        "全天节次",
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.primary,
                                    )
                                }
                                HorizontalDivider(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 2.dp),
                                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.5f),
                                )
                                ROOM_ALL_DAY_SLOTS.forEach { slot ->
                                    RoomUnitPopupRow(
                                        label = slot.label,
                                        trailing = slot.period,
                                        active = normalizedUnits == slot.units,
                                        onClick = {
                                            onHaptic()
                                            expanded = false
                                            showAllDay = false
                                            onSelect(date, slot.units)
                                        },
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

@Composable
private fun RoomUnitPopupRow(
    label: String,
    trailing: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .background(
                if (active) MaterialTheme.colorScheme.primary.copy(alpha = 0.08f) else Color.Transparent,
            )
            .padding(horizontal = 14.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            label,
            fontSize = 13.sp,
            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
            color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
        )
        Text(
            trailing,
            fontSize = 11.sp,
            color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RoomDatePickerDialog(
    initialDate: String,
    onConfirm: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val pickerState = rememberDatePickerState(
        initialSelectedDateMillis = roomDateToUtcMillis(initialDate),
    )
    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(
                onClick = {
                    val millis = pickerState.selectedDateMillis
                    if (millis != null) onConfirm(utcMillisToRoomDate(millis)) else onDismiss()
                },
            ) { Text("确定") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("取消") }
        },
    ) {
        DatePicker(state = pickerState)
    }
}

private fun LazyListScope.examPartitionItems(
    items: List<AcademicEntry>,
    now: OffsetDateTime,
    colorFor: (String) -> Color,
    showFinishedDivider: Boolean = true,
    onClickExam: (AcademicEntry) -> Unit,
) {
    val pending = items.filterNot { it.finished }.sortedBy { it.exam?.startAt ?: it.subtitle }
    val finished = items.filter { it.finished }.sortedByDescending { it.exam?.startAt ?: it.subtitle }
    items(pending) { exam ->
        ExamCard(entry = exam, now = now, accentColor = colorFor(exam.title), onClick = { onClickExam(exam) })
    }
    if (showFinishedDivider && pending.isNotEmpty() && finished.isNotEmpty()) {
        item {
            Row(
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                HorizontalDivider(
                    modifier = Modifier.weight(1f),
                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f),
                )
                Text(
                    "已结束 · ${finished.size} 场",
                    modifier = Modifier.padding(horizontal = 12.dp),
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                HorizontalDivider(
                    modifier = Modifier.weight(1f),
                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f),
                )
            }
        }
    }
    items(finished) { exam ->
        ExamCard(entry = exam, now = now, accentColor = colorFor(exam.title), onClick = { onClickExam(exam) })
    }
}

@Composable
private fun ExamCard(
    entry: AcademicEntry,
    now: OffsetDateTime,
    accentColor: Color,
    onClick: () -> Unit,
) {
    val statusBadge = remember(entry, now) { examStatusBadge(entry, now) }
    val typeLabel = entry.exam?.type.orEmpty().ifBlank { if (entry.badge != "已结束" && entry.badge != "未开始") entry.badge else "" }
    val contentAlpha = if (entry.finished) 0.62f else 1f
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(22.dp),
        color = MaterialTheme.colorScheme.surface,
        contentColor = MaterialTheme.colorScheme.onSurface,
        border = BorderStroke(
            1.dp,
            MaterialTheme.colorScheme.outline.copy(alpha = if (entry.finished) 0.5f else 0.75f),
        ),
        onClick = onClick,
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Max)
                .padding(16.dp)
                .alpha(contentAlpha),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .width(3.dp)
                    .fillMaxHeight()
                    .clip(RoundedCornerShape(2.dp))
                    .background(accentColor),
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        entry.title,
                        modifier = Modifier.weight(1f),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = if (entry.finished) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                    )
                    Spacer(Modifier.width(8.dp))
                    Tag(
                        text = statusBadge.label,
                        color = when (statusBadge.tone) {
                            ExamBadgeTone.Urgent -> WarmOrange
                            ExamBadgeTone.Upcoming -> accentColor
                            ExamBadgeTone.Finished -> MaterialTheme.colorScheme.onSurfaceVariant
                        },
                    )
                }
                if (entry.subtitle.isNotBlank() || typeLabel.isNotBlank()) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (entry.subtitle.isNotBlank()) {
                            Text(
                                entry.subtitle,
                                modifier = Modifier.weight(1f),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodySmall,
                            )
                        } else {
                            Spacer(Modifier.weight(1f))
                        }
                        if (typeLabel.isNotBlank()) {
                            Spacer(Modifier.width(8.dp))
                            Text(
                                typeLabel,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.labelMedium,
                            )
                        }
                    }
                }
                if (entry.detail.isNotBlank()) {
                    Text(
                        entry.detail,
                        modifier = Modifier.padding(top = 4.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        }
    }
}

@Composable
private fun ExamDetailDialog(
    entry: AcademicEntry,
    accentColor: Color,
    onCopy: () -> Unit,
    onAddCalendar: () -> Unit,
    onDismiss: () -> Unit,
) {
    val now = remember(entry) { OffsetDateTime.now(SHANGHAI_ZONE) }
    val detailStatus = remember(entry, now) { examDetailCountdown(entry, now) }
    val meta = entry.exam
    val dateLine = remember(entry) { formatExamDate(meta?.startAt, meta?.time ?: entry.subtitle) }
    val timeLine = remember(entry) { formatExamTimeRange(meta?.startAt, meta?.endAt, meta?.time ?: entry.subtitle) }
    val locationLine = entry.detail.ifBlank { "待定" }
    val typeLabel = meta?.type.orEmpty().ifBlank { if (entry.badge != "已结束" && entry.badge != "未开始") entry.badge else "" }
    val canAddCalendar = !entry.finished && parseOffset(meta?.startAt) != null && parseOffset(meta?.endAt) != null

    PopupCard(onDismissRequest = onDismiss) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Tag(
                text = detailStatus.label,
                color = when (detailStatus.tone) {
                    ExamBadgeTone.Urgent -> WarmOrange
                    ExamBadgeTone.Upcoming -> accentColor
                    ExamBadgeTone.Finished -> MaterialTheme.colorScheme.onSurfaceVariant
                },
            )
            if (typeLabel.isNotBlank()) {
                Tag(text = typeLabel, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.height(10.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                modifier = Modifier
                    .size(10.dp)
                    .clip(CircleShape)
                    .background(accentColor),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                entry.title,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.height(14.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
        Spacer(Modifier.height(12.dp))
        if (dateLine.isNotBlank()) ExamDetailRow("考试日期", dateLine)
        if (timeLine.isNotBlank()) ExamDetailRow("考试时间", timeLine)
        ExamDetailRow("考场地点", locationLine)
        if (meta != null && meta.semester.isNotBlank()) ExamDetailRow("所属学期", meta.semester)
        if (meta != null && meta.status.isNotBlank()) ExamDetailRow("教务状态", meta.status)
        Spacer(Modifier.height(12.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (!entry.finished) {
                TextButton(onClick = onCopy) { Text("复制") }
                if (canAddCalendar) {
                    TextButton(onClick = onAddCalendar) { Text("加日历") }
                }
                Spacer(Modifier.weight(1f))
            }
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    }
}

@Composable
private fun GradeDetailDialog(
    entry: AcademicEntry,
    accentColor: Color,
    onDismiss: () -> Unit,
) {
    val meta = entry.grade
    val published = meta?.published ?: (entry.badge != "未发布")
    val passed = meta?.passed ?: !entry.detail.contains("未通过")
    val scoreText = if (published) (meta?.grade?.ifBlank { null } ?: entry.badge) else "未发布"
    val scoreColor = when {
        !published -> MaterialTheme.colorScheme.onSurfaceVariant
        !passed -> MaterialTheme.colorScheme.error
        else -> accentColor
    }
    val statusText = when {
        !published -> "成绩未发布"
        passed -> "已通过"
        else -> "未通过"
    }
    val statusColor = when {
        !published -> MaterialTheme.colorScheme.onSurfaceVariant
        passed -> SuccessGreen
        else -> MaterialTheme.colorScheme.error
    }
    val creditText = meta?.credits?.let { c ->
        if (c == c.toLong().toDouble()) "${c.toLong()} 学分" else "$c 学分"
    }.orEmpty()
    val gpText = meta?.gradePoint?.let { "%.2f".format(it) }.orEmpty()
    val categoryText = buildList {
        meta?.courseType?.takeIf { it.isNotBlank() }?.let(::add)
        meta?.courseProperty?.takeIf { it.isNotBlank() }?.let(::add)
        meta?.compulsory?.let { add(if (it) "必修" else "选修") }
    }.distinct().joinToString(" · ")

    PopupCard(onDismissRequest = onDismiss) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (scoreText.isNotBlank()) Tag(text = scoreText, color = scoreColor)
            Tag(text = statusText, color = statusColor)
        }
        Spacer(Modifier.height(10.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                modifier = Modifier
                    .size(10.dp)
                    .clip(CircleShape)
                    .background(accentColor),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                entry.title,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.height(14.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
        Spacer(Modifier.height(12.dp))
        ExamDetailRow("总评成绩", scoreText)
        if (published && gpText.isNotBlank()) ExamDetailRow("课程绩点", gpText)
        if (creditText.isNotBlank()) ExamDetailRow("课程学分", creditText)
        if (meta != null && meta.courseCode.isNotBlank()) ExamDetailRow("课程代码", meta.courseCode)
        if (meta != null && meta.lessonCode.isNotBlank()) ExamDetailRow("教学班号", meta.lessonCode)
        if (categoryText.isNotBlank()) ExamDetailRow("课程性质", categoryText)
        if (meta != null && meta.semester.isNotBlank()) ExamDetailRow("所属学期", meta.semester)
        if (meta == null && entry.subtitle.isNotBlank()) ExamDetailRow("课程编号", entry.subtitle)
        if (meta == null && entry.detail.isNotBlank()) ExamDetailRow("成绩信息", entry.detail)
        Spacer(Modifier.height(12.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    }
}

@Composable
private fun ExamDetailRow(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            label,
            modifier = Modifier.width(72.dp),
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            value,
            modifier = Modifier.weight(1f),
            fontSize = 14.sp,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}

internal enum class ExamBadgeTone { Urgent, Upcoming, Finished }
internal data class ExamBadge(val label: String, val tone: ExamBadgeTone)

private fun parseOffset(value: String?): OffsetDateTime? =
    value?.takeIf { it.isNotBlank() }?.let { runCatching { OffsetDateTime.parse(it) }.getOrNull() }

internal fun examStatusBadge(entry: AcademicEntry, now: OffsetDateTime): ExamBadge {
    if (entry.finished) return ExamBadge("已结束", ExamBadgeTone.Finished)
    val start = parseOffset(entry.exam?.startAt)?.atZoneSameInstant(SHANGHAI_ZONE)
        ?: return ExamBadge("待考", ExamBadgeTone.Upcoming)
    val end = parseOffset(entry.exam?.endAt)?.atZoneSameInstant(SHANGHAI_ZONE)
    val zonedNow = now.atZoneSameInstant(SHANGHAI_ZONE)
    if (end != null && !zonedNow.isBefore(start) && zonedNow.isBefore(end)) {
        return ExamBadge("进行中", ExamBadgeTone.Urgent)
    }
    if (end != null && !zonedNow.isBefore(end)) {
        return ExamBadge("已结束", ExamBadgeTone.Finished)
    }
    val days = ChronoUnit.DAYS.between(zonedNow.toLocalDate(), start.toLocalDate())
    return when {
        days <= 0L -> ExamBadge("今天", ExamBadgeTone.Urgent)
        days == 1L -> ExamBadge("明天", ExamBadgeTone.Urgent)
        days <= 3L -> ExamBadge("${days} 天后", ExamBadgeTone.Urgent)
        else -> ExamBadge("${days} 天后", ExamBadgeTone.Upcoming)
    }
}

internal fun examDetailCountdown(entry: AcademicEntry, now: OffsetDateTime): ExamBadge {
    if (entry.finished) return ExamBadge("已结束", ExamBadgeTone.Finished)
    val start = parseOffset(entry.exam?.startAt)?.atZoneSameInstant(SHANGHAI_ZONE)
        ?: return ExamBadge("待考", ExamBadgeTone.Upcoming)
    val end = parseOffset(entry.exam?.endAt)?.atZoneSameInstant(SHANGHAI_ZONE)
    val zonedNow = now.atZoneSameInstant(SHANGHAI_ZONE)
    if (end != null && !zonedNow.isBefore(start) && zonedNow.isBefore(end)) {
        val leftMin = Duration.between(zonedNow, end).toMinutes().coerceAtLeast(1)
        return ExamBadge("进行中 · 剩 $leftMin 分钟", ExamBadgeTone.Urgent)
    }
    if (end != null && !zonedNow.isBefore(end)) {
        return ExamBadge("已结束", ExamBadgeTone.Finished)
    }
    val totalMinutes = Duration.between(zonedNow, start).toMinutes().coerceAtLeast(1)
    val days = totalMinutes / (24 * 60)
    val hours = (totalMinutes % (24 * 60)) / 60
    val minutes = totalMinutes % 60
    val label = when {
        days >= 1L && hours > 0L -> "还有 $days 天 $hours 小时"
        days >= 1L -> "还有 $days 天"
        hours >= 1L && minutes > 0L -> "还有 $hours 小时 $minutes 分钟"
        hours >= 1L -> "还有 $hours 小时"
        else -> "还有 $minutes 分钟"
    }
    return ExamBadge(label, if (days <= 3L) ExamBadgeTone.Urgent else ExamBadgeTone.Upcoming)
}

internal fun formatExamDate(startAt: String?, rawTime: String): String {
    val start = parseOffset(startAt)?.atZoneSameInstant(SHANGHAI_ZONE)
    if (start != null) {
        val wk = when (start.dayOfWeek) {
            DayOfWeek.MONDAY -> "周一"
            DayOfWeek.TUESDAY -> "周二"
            DayOfWeek.WEDNESDAY -> "周三"
            DayOfWeek.THURSDAY -> "周四"
            DayOfWeek.FRIDAY -> "周五"
            DayOfWeek.SATURDAY -> "周六"
            DayOfWeek.SUNDAY -> "周日"
        }
        return "${start.toLocalDate()}（$wk）"
    }
    return rawTime.substringBefore(' ').ifBlank { rawTime }
}

internal fun formatExamTimeRange(startAt: String?, endAt: String?, rawTime: String): String {
    val start = parseOffset(startAt)?.atZoneSameInstant(SHANGHAI_ZONE)
    val end = parseOffset(endAt)?.atZoneSameInstant(SHANGHAI_ZONE)
    if (start != null && end != null) {
        val mins = Duration.between(start, end).toMinutes()
        val range = "${start.format(TIME_ONLY_FMT)}–${end.format(TIME_ONLY_FMT)}"
        return if (mins > 0) "$range（$mins 分钟）" else range
    }
    return rawTime.substringAfter(' ', "").ifBlank { rawTime }
}

private fun buildExamCopyText(entry: AcademicEntry): String = listOf(
    entry.title,
    entry.exam?.time?.ifBlank { null } ?: entry.subtitle,
    entry.detail,
).filter { it.isNotBlank() }.joinToString(" · ")

private fun addExamToCalendar(context: Context, entry: AcademicEntry) {
    val start = parseOffset(entry.exam?.startAt) ?: return
    val end = parseOffset(entry.exam?.endAt) ?: return
    val type = entry.exam?.type.orEmpty().ifBlank { "考试" }
    val intent = Intent(Intent.ACTION_INSERT)
        .setData(CalendarContract.Events.CONTENT_URI)
        .putExtra(CalendarContract.Events.TITLE, "${entry.title}（$type）")
        .putExtra(CalendarContract.Events.EVENT_LOCATION, entry.detail)
        .putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, start.toInstant().toEpochMilli())
        .putExtra(CalendarContract.EXTRA_EVENT_END_TIME, end.toInstant().toEpochMilli())
    runCatching { context.startActivity(intent) }
        .onFailure { Toast.makeText(context, "未找到可用的日历应用", Toast.LENGTH_SHORT).show() }
}

private data class SemesterPillOption(val key: String, val label: String, val menuLabel: String)

@Composable
private fun SemesterDropdownPill(
    options: List<SemesterPillOption>,
    selectedKey: String?,
    onSelect: (String) -> Unit,
) {
    val view = LocalView.current
    var expanded by remember { mutableStateOf(false) }
    val label = options.firstOrNull { it.key == selectedKey }?.label ?: options.firstOrNull()?.label.orEmpty()
    Box {
        Surface(
            onClick = {
                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                expanded = true
            },
            shape = RoundedCornerShape(50),
            color = MaterialTheme.colorScheme.surfaceVariant,
            contentColor = MaterialTheme.colorScheme.onSurface,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.6f)),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    label,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.width(4.dp))
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = "切换学期",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .size(13.dp)
                        .graphicsLayer { rotationZ = 90f },
                )
            }
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            offset = DpOffset(0.dp, 6.dp),
            shape = RoundedCornerShape(18.dp),
            containerColor = MaterialTheme.colorScheme.surface,
            modifier = Modifier.heightIn(max = 320.dp),
        ) {
            options.forEach { opt ->
                val isSelected = selectedKey == opt.key
                DropdownMenuItem(
                    text = {
                        Text(
                            opt.menuLabel,
                            color = if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        )
                    },
                    trailingIcon = {
                        if (isSelected) Text("✓", color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
                    },
                    onClick = {
                        expanded = false
                        onSelect(opt.key)
                    },
                )
            }
        }
    }
}

@Composable
internal fun AcademicModulePicker(
    selected: AcademicModule,
    onSelect: (AcademicModule) -> Unit,
    buttonLabel: String = "选择功能",
) {
    val view = LocalView.current
    val density = LocalDensity.current
    val popupGapPx = with(density) { 10.dp.roundToPx() }
    val edgeMarginPx = with(density) { 16.dp.roundToPx() }
    var expanded by remember { mutableStateOf(false) }

    Box {
        BouncyActionButton(
            text = buttonLabel,
            onClick = { expanded = !expanded },
        )

        if (expanded) {
            val positionProvider = remember(popupGapPx, edgeMarginPx) {
                object : PopupPositionProvider {
                    override fun calculatePosition(
                        anchorBounds: IntRect,
                        windowSize: IntSize,
                        layoutDirection: LayoutDirection,
                        popupContentSize: IntSize,
                    ): IntOffset {
                        val rawX = anchorBounds.right - popupContentSize.width
                        val maxX = (windowSize.width - popupContentSize.width - edgeMarginPx).coerceAtLeast(edgeMarginPx)
                        val x = rawX.coerceIn(edgeMarginPx, maxX)
                        val y = (anchorBounds.top - popupContentSize.height - popupGapPx).coerceAtLeast(edgeMarginPx)
                        return IntOffset(x, y)
                    }
                }
            }
            Popup(
                popupPositionProvider = positionProvider,
                onDismissRequest = { expanded = false },
                properties = PopupProperties(focusable = true),
            ) {
                Surface(
                    modifier = Modifier.width(196.dp),
                    shape = RoundedCornerShape(18.dp),
                    color = MaterialTheme.colorScheme.surface,
                    contentColor = MaterialTheme.colorScheme.onSurface,
                    shadowElevation = 12.dp,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.7f)),
                ) {
                    Column(
                        modifier = Modifier
                            .heightIn(max = 360.dp)
                            .verticalScroll(rememberScrollState()),
                    ) {
                        AcademicModule.entries.forEach { item ->
                            PopupMenuOptionRow(
                                label = item.label,
                                selected = item == selected,
                                onClick = {
                                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                    expanded = false
                                    onSelect(item)
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PopupMenuOptionRow(label: String, selected: Boolean, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label,
            modifier = Modifier.weight(1f),
            fontSize = 14.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
        )
        if (selected) {
            Spacer(Modifier.width(8.dp))
            Text("✓", fontSize = 14.sp, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
        }
    }
}

private fun emptyAcademicMessage(
    module: AcademicModule, query: String, classId: Int?,
): String = when (module) {
    AcademicModule.CourseSelection -> "暂无选课批次"
    AcademicModule.Exams -> "暂无考试记录"
    AcademicModule.Grades -> "该学期暂无成绩"
    AcademicModule.Notices -> "暂无教务通知"
    AcademicModule.Rooms -> "当前日期、节次和校区没有空闲教室"
    AcademicModule.Lessons -> if (query.isBlank()) "当前学期暂无可查询课程" else "没有匹配的课程，请更换关键词"
    AcademicModule.Program -> "暂未读取到培养方案"
    AcademicModule.OtherExams -> "暂无等级考试报名或成绩记录"
    AcademicModule.Textbooks -> "当前学期暂无教材信息"
    AcademicModule.Classes -> if (classId == null) "未找到对应行政班" else "该班级当前学期暂无课表"
    AcademicModule.Profile -> "学校暂未提供可展示的学籍字段"
}

@Composable
internal fun AcademicCard(
    item: AcademicEntry,
    clickable: Boolean,
    onClick: () -> Unit,
    accentColor: Color? = null,
    useGradeBadge: Boolean = false,
) {
    val shape = RoundedCornerShape(22.dp)
    val border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.75f))
    if (clickable) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = shape,
            color = MaterialTheme.colorScheme.surface,
            contentColor = MaterialTheme.colorScheme.onSurface,
            border = border,
            onClick = onClick,
        ) {
            AcademicCardContent(item, accentColor, useGradeBadge)
        }
    } else {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = shape,
            color = MaterialTheme.colorScheme.surface,
            contentColor = MaterialTheme.colorScheme.onSurface,
            border = border,
        ) {
            AcademicCardContent(item, accentColor, useGradeBadge)
        }
    }
}

@Composable
private fun AcademicCardContent(
    item: AcademicEntry,
    accentColor: Color?,
    useGradeBadge: Boolean,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Max)
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (accentColor != null) {
            Box(
                modifier = Modifier
                    .width(3.dp)
                    .fillMaxHeight()
                    .clip(RoundedCornerShape(2.dp))
                    .background(accentColor),
            )
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    item.title,
                    modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (item.badge.isNotBlank()) {
                    Spacer(Modifier.width(8.dp))
                    if (useGradeBadge && accentColor != null) {
                        val badgeColor = when {
                            item.badge == "未发布" -> MaterialTheme.colorScheme.onSurfaceVariant
                            item.detail.contains("未通过") -> MaterialTheme.colorScheme.error
                            else -> accentColor
                        }
                        Tag(item.badge, badgeColor)
                    } else {
                        Text(
                            item.badge,
                            color = MaterialTheme.colorScheme.primary,
                            style = MaterialTheme.typography.labelLarge,
                        )
                    }
                }
            }
            if (item.subtitle.isNotBlank()) {
                Text(
                    item.subtitle,
                    modifier = Modifier.padding(top = 5.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            if (item.detail.isNotBlank()) {
                Text(
                    item.detail,
                    modifier = Modifier.padding(top = 5.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
    }
}
