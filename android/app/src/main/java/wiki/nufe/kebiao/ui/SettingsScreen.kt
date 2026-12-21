package wiki.nufe.kebiao.ui

import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.Hosting
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.diag.Diag
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.remind.LiveUpdates
import wiki.nufe.kebiao.remind.Reminders

@Composable
internal fun SettingsScreen(
    repo: Repository,
    notificationsOk: Boolean,
    exactOk: Boolean,
    promotedOk: Boolean,
    batteryOk: Boolean,
    onLogin: () -> Unit,
    rhythmClock12h: Boolean,
    onRhythmClockChange: (Boolean) -> Unit,
    hostingVersion: Int,
    onHostingChanged: () -> Unit,
    focusVpn: Boolean,
    onVpnFocusHandled: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val view = LocalView.current
    val density = LocalDensity.current
    val scroll = rememberScrollState()
    var vpnOffset by remember { mutableIntStateOf(0) }
    val hostingState = remember(hostingVersion) { Hosting.state(context) }
    val liveName = liveUpdateName()
    var defaultAcademicKey by remember { mutableStateOf(repo.defaultAcademicModule) }
    var showDefaultModulePicker by remember { mutableStateOf(false) }
    var gradeAlertEnabled by remember { mutableStateOf(repo.academicGradeAlertEnabled) }
    var gradeAlertHideScore by remember { mutableStateOf(repo.academicGradeAlertHideScore) }
    var examAlertEnabled by remember { mutableStateOf(repo.academicExamAlertEnabled) }
    var selectionAlertEnabled by remember { mutableStateOf(repo.academicSelectionAlertEnabled) }
    var noticeAlertEnabled by remember { mutableStateOf(repo.academicNoticeAlertEnabled) }
    var examReminderEnabled by remember { mutableStateOf(repo.examReminderEnabled) }
    var examLeadMinutes by remember { mutableIntStateOf(repo.examRemindLeadMinutes) }
    var examEveEnabled by remember { mutableStateOf(repo.examEveReminderEnabled) }
    var liveUpdate by remember { mutableStateOf(repo.liveUpdateEnabled) }
    var alarmEnabled by remember { mutableStateOf(repo.alarmEnabled) }
    var minutes by remember { mutableIntStateOf(repo.remindMinutes) }
    var showWheel by remember { mutableStateOf(false) }
    var showExamWheel by remember { mutableStateOf(false) }

    LaunchedEffect(focusVpn, vpnOffset) {
        if (focusVpn && vpnOffset > 0) {
            val margin = with(density) { 24.dp.roundToPx() }
            scroll.animateScrollTo((vpnOffset - margin).coerceAtLeast(0))
            onVpnFocusHandled()
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .verticalScroll(scroll)
            .padding(horizontal = 24.dp, vertical = 24.dp),
    ) {
        Row(
            modifier = Modifier
                .clickable(onClick = onBack)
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
                "返回",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.primary,
                fontWeight = FontWeight.Medium,
            )
        }
        Spacer(Modifier.height(8.dp))
        Text(
            "设置",
            fontSize = 34.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.5).sp,
            color = MaterialTheme.colorScheme.onBackground,
        )
        Spacer(Modifier.height(20.dp))

        SectionCard {
            Text("首页显示", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("今日节奏表盘", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Spacer(Modifier.width(8.dp))
                SlidingToggle(
                    firstLabel = "12 小时",
                    secondLabel = "24 小时",
                    selectedIndex = if (rhythmClock12h) 0 else 1,
                    onSelect = { index -> onRhythmClockChange(index == 0) },
                )
            }
        }
        Spacer(Modifier.height(14.dp))
        SectionCard {
            Text("学业Hub", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(4.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable {
                        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                        showDefaultModulePicker = true
                    }
                    .padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("默认进入功能", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text(
                    if (defaultAcademicKey == "Overview") "总览" else AcademicModule.fromName(defaultAcademicKey).label,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.width(4.dp))
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp),
                )
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            AcademicAlertSwitchRow(
                title = "成绩出分提醒",
                checked = gradeAlertEnabled,
                onCheckedChange = { checked ->
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    gradeAlertEnabled = checked
                    repo.academicGradeAlertEnabled = checked
                },
            )
            if (gradeAlertEnabled) {
                AcademicAlertSwitchRow(
                    title = "出分通知隐藏具体分数",
                    checked = gradeAlertHideScore,
                    onCheckedChange = { checked ->
                        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                        gradeAlertHideScore = checked
                        repo.academicGradeAlertHideScore = checked
                    },
                )
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            AcademicAlertSwitchRow(
                title = "排考更新提醒",
                checked = examAlertEnabled,
                onCheckedChange = { checked ->
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    examAlertEnabled = checked
                    repo.academicExamAlertEnabled = checked
                },
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            AcademicAlertSwitchRow(
                title = "选课开放提醒",
                checked = selectionAlertEnabled,
                onCheckedChange = { checked ->
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    selectionAlertEnabled = checked
                    repo.academicSelectionAlertEnabled = checked
                },
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            AcademicAlertSwitchRow(
                title = "教务公告提醒",
                checked = noticeAlertEnabled,
                onCheckedChange = { checked ->
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    noticeAlertEnabled = checked
                    repo.academicNoticeAlertEnabled = checked
                },
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            AcademicAlertSwitchRow(
                title = "考前精准提醒",
                checked = examReminderEnabled,
                onCheckedChange = { checked ->
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    examReminderEnabled = checked
                    repo.examReminderEnabled = checked
                    ExamReminders.rescheduleAsync(context)
                    Reminders.rescheduleAsync(context)
                },
            )
            if (examReminderEnabled) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                            showExamWheel = true
                        }
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("考前提前时间", fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(2.dp))
                        Text(
                            "提前 $examLeadMinutes 分钟",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(
                        painter = painterResource(R.drawable.ic_chevron_right),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp),
                    )
                }
                AcademicAlertSwitchRow(
                    title = "前晚 20:00 考试汇总预告",
                    checked = examEveEnabled,
                    onCheckedChange = { checked ->
                        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                        examEveEnabled = checked
                        repo.examEveReminderEnabled = checked
                        ExamReminders.rescheduleAsync(context)
                    },
                )
            }
            Spacer(Modifier.height(4.dp))
            Hint("后台随课表同步分频检查更新（夜间 23:00–07:00 免打扰）；考前提醒在开考瞬间自动收起，已开灵动显示时将同步展示倒计时胶囊。")
        }
        Spacer(Modifier.height(14.dp))
        AssistSection(repo = repo, onLogin = onLogin, onHostingChanged = onHostingChanged)
        Spacer(Modifier.height(14.dp))
        Box(Modifier.onGloballyPositioned { vpnOffset = it.positionInParent().y.toInt() }) {
            VpnSection(hosted = hostingState.hosted)
        }
        Spacer(Modifier.height(14.dp))
        WidgetSection()
        Spacer(Modifier.height(14.dp))
        ReminderSection(
            repo = repo,
            minutes = minutes,
            alarmEnabled = alarmEnabled,
            onPickTime = { showWheel = true },
            onAlarmToggle = { enabled ->
                Diag.i("alarm enabled=$enabled")
                alarmEnabled = enabled
                repo.alarmEnabled = enabled
                if (enabled && minutes == 0) {
                    minutes = Repository.DEFAULT_REMIND_MINUTES
                    repo.remindMinutes = Repository.DEFAULT_REMIND_MINUTES
                }
                if (!enabled) LiveUpdates.cancel(context)
                Reminders.rescheduleAsync(context)
            },
            liveUpdate = liveUpdate,
            onLiveUpdateChange = { checked ->
                Diag.i("live update enabled=$checked")
                liveUpdate = checked
                repo.liveUpdateEnabled = checked
                if (!checked) LiveUpdates.cancel(context)
                Reminders.rescheduleAsync(context)
            },
        )

        Spacer(Modifier.height(14.dp))
        val rom = remember { detectRomFamily() }
        SectionCard {
            Text("权限", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(4.dp))
            PermissionRow(
                title = "通知",
                allowed = notificationsOk,
            ) {
                openNotificationSettings(context)
            }
            // Android 12 以下不需要也没有“闹钟和提醒”授权页，启动该 intent 会抛 ActivityNotFoundException。
            if (Build.VERSION.SDK_INT >= 31) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
                PermissionRow(
                    title = "准时提醒",
                    allowed = exactOk,
                ) {
                    openExactAlarmSettings(context)
                }
            }
            if (isLiveUpdateSupported()) {
                val tier = detectLiveUpdateTier()
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
                PermissionRow(
                    title = "系统实时提醒（$liveName）",
                    allowed = promotedOk,
                    statusOverride = if (tier != LiveUpdateTier.NATIVE_PROMOTED) "已就绪" else null,
                ) {
                    openPromotedNotificationSettings(context)
                }
            }
            if (rom.needsAutoStart) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
                PermissionRow(
                    title = "自启动",
                    allowed = false,
                    statusOverride = "请确认",
                ) {
                    openAutoStartSettings(context)
                }
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            PermissionRow(
                title = "创建卡片",
                allowed = false,
                statusOverride = "请确认",
            ) {
                openPinWidgetSettings(context)
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            PermissionRow(
                title = "后台运行",
                allowed = batteryOk,
            ) {
                openBatteryOptimizationSettings(context)
            }
        }

        Spacer(Modifier.height(36.dp))
    }

    if (showWheel) {
        TimeWheelDialog(
            initial = minutes,
            onDismiss = { showWheel = false },
            onConfirm = { selected ->
                showWheel = false
                minutes = selected
                repo.remindMinutes = selected
                Reminders.rescheduleAsync(context)
            },
        )
    }

    if (showExamWheel) {
        TimeWheelDialog(
            initial = examLeadMinutes,
            title = "考前提前时间",
            subtitle = "开考前多久提醒你",
            maxMinutes = 120,
            onDismiss = { showExamWheel = false },
            onConfirm = { selected ->
                showExamWheel = false
                examLeadMinutes = selected
                repo.examRemindLeadMinutes = selected
                ExamReminders.rescheduleAsync(context)
            },
        )
    }

    if (showDefaultModulePicker) {
        PopupCard(onDismissRequest = { showDefaultModulePicker = false }) {
            Text(
                "学业Hub 默认功能",
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(10.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f))
            Column(
                modifier = Modifier
                    .heightIn(max = 360.dp)
                    .verticalScroll(rememberScrollState()),
            ) {
                val pickerOptions = listOf("Overview" to "总览（默认）") + AcademicModule.entries.map { it.name to it.label }
                pickerOptions.forEachIndexed { idx, (key, label) ->
                    if (idx > 0) {
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.45f))
                    }
                    val selected = key == defaultAcademicKey
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                                defaultAcademicKey = key
                                repo.defaultAcademicModule = key
                                showDefaultModulePicker = false
                            }
                            .padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            label,
                            modifier = Modifier.weight(1f),
                            fontSize = 15.sp,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                        )
                        if (selected) {
                            Text("✓", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary)
                        }
                    }
                }
            }
            Spacer(Modifier.height(4.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = { showDefaultModulePicker = false }) { Text("关闭") }
            }
        }
    }
}

@Composable
private fun PermissionRow(
    title: String,
    allowed: Boolean,
    statusOverride: String? = null,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { launchSafely(title, onClick) }
            .padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Text(
            statusOverride ?: if (allowed) "已允许" else "未允许",
            fontSize = 12.sp,
            color = when {
                statusOverride != null -> MaterialTheme.colorScheme.onSurfaceVariant
                allowed -> SuccessGreen
                else -> WarmOrange
            },
        )
        Spacer(Modifier.width(4.dp))
        Icon(
            painter = painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(16.dp),
        )
    }
}

@Composable
private fun AcademicAlertSwitchRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onCheckedChange(!checked) }
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
