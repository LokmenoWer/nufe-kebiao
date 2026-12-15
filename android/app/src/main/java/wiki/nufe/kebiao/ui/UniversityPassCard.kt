package wiki.nufe.kebiao.ui

import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import wiki.nufe.kebiao.data.UniversityProgress

private val TICKET_STUB_HEIGHT = 72.dp
private val TICKET_CORNER_RADIUS = 22.dp
private val TICKET_NOTCH_RADIUS = 9.dp

/** 带左右半圆缺口的实体车票 / 登机牌轮廓，缺口精确对齐下方票根高度。 */
private class TicketShape(
    private val cornerRadius: Dp = TICKET_CORNER_RADIUS,
    private val notchRadius: Dp = TICKET_NOTCH_RADIUS,
    private val stubHeight: Dp = TICKET_STUB_HEIGHT,
) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val r = with(density) { cornerRadius.toPx() }.coerceAtMost(size.minDimension / 4f)
        val n = with(density) { notchRadius.toPx() }
        val stub = with(density) { stubHeight.toPx() }
        val notchY = (size.height - stub).coerceIn(r + n + 4f, size.height - r - n - 4f)

        val path = Path().apply {
            moveTo(r, 0f)
            lineTo(size.width - r, 0f)
            arcTo(Rect(size.width - 2 * r, 0f, size.width, 2 * r), -90f, 90f, false)
            lineTo(size.width, notchY - n)
            // 右侧向内凹陷半圆缺口
            arcTo(Rect(size.width - n, notchY - n, size.width + n, notchY + n), -90f, -180f, false)
            lineTo(size.width, size.height - r)
            arcTo(Rect(size.width - 2 * r, size.height - 2 * r, size.width, size.height), 0f, 90f, false)
            lineTo(r, size.height)
            arcTo(Rect(0f, size.height - 2 * r, 2 * r, size.height), 90f, 90f, false)
            lineTo(0f, notchY + n)
            // 左侧向内凹陷半圆缺口
            arcTo(Rect(-n, notchY - n, n, notchY + n), 90f, -180f, false)
            lineTo(0f, r)
            arcTo(Rect(0f, 0f, 2 * r, 2 * r), 180f, 90f, false)
            close()
        }
        return Outline.Generic(path)
    }
}

/**
 * 课表页「大学进度」登机牌卡片：
 * 以实体旅途车票轮廓与学业Hub的理性学分圆环拉开区分度，
 * 轻点卡片可查看时间里程碑并校准入学年份与学制。
 */
@Composable
internal fun UniversityPassCard(
    progress: UniversityProgress,
    isManualEnrollYear: Boolean,
    inferredEnrollYear: Int,
    onUpdateConfig: (enrollYearOverride: Int?, durationYears: Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val dark = isSystemInDarkTheme()
    val view = LocalView.current
    fun haptic() {
        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
    }

    var showDialog by remember { mutableStateOf(false) }
    val anim = remember { Animatable(0f) }
    LaunchedEffect(progress.fraction) {
        anim.snapTo(0f)
        anim.animateTo(
            targetValue = progress.fraction,
            animationSpec = tween(durationMillis = 850, easing = FastOutSlowInEasing),
        )
    }

    val ticketShape = remember { TicketShape() }
    val headerBg = if (dark) Color(0xFF1D2436) else Color(0xFFF3EFE7)
    val headerInk = if (dark) Color(0xFFCBD5E1) else Color(0xFF475569)
    val ticketBg = if (dark) Color(0xFF141926) else Color(0xFFFFFCF7)
    val stubBg = if (dark) Color(0xFF101522) else Color(0xFFF8F4EC)
    val ticketBorder = if (dark) Color(0xFF28324A) else Color(0xFFE4DDD1)
    val inkPrimary = if (dark) Color(0xFFF1F5F9) else Color(0xFF181C24)
    val inkMuted = if (dark) Color(0xFF94A3B8) else Color(0xFF64748B)
    val routeStartColor = if (dark) Color(0xFF6C8CFF) else Color(0xFF4B63E0)
    val routeEndColor = if (dark) Color(0xFFFBBF24) else Color(0xFFD97706)
    val dashColor = if (dark) Color(0xFF334155) else Color(0xFFD6CEC2)
    val badgeColor = if (progress.isGraduated) SuccessGreen else routeEndColor

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .clip(ticketShape)
            .clickable {
                haptic()
                showDialog = true
            },
        shape = ticketShape,
        color = ticketBg,
        contentColor = inkPrimary,
        border = BorderStroke(1.dp, ticketBorder),
    ) {
        Column(Modifier.fillMaxWidth()) {
            // 1. 票头浅色柔光色带（不与上方课表争抢视觉重心）
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(headerBg)
                    .padding(horizontal = 18.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "NUFE · 大学旅途",
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = 1.sp,
                    color = headerInk,
                    modifier = Modifier.weight(1f),
                )
                Surface(
                    shape = RoundedCornerShape(50),
                    color = badgeColor.copy(alpha = 0.14f),
                    contentColor = badgeColor,
                ) {
                    Text(
                        text = "${progress.gradeLabel} · ${progress.statusLabel}",
                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 2.dp),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
            HorizontalDivider(color = ticketBorder.copy(alpha = 0.7f))

            // 2. 上半票面：起止站点 + 百分比 + 航线进度轨
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 14.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = "${progress.enrollYear}.09",
                            fontSize = 19.sp,
                            fontWeight = FontWeight.Bold,
                            color = inkPrimary,
                        )
                        Text(
                            text = "入学 · 启程",
                            fontSize = 11.sp,
                            color = inkMuted,
                        )
                    }
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = "${"%.1f".format(progress.percent)}%",
                            fontSize = 25.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = if (progress.isGraduated) SuccessGreen else routeStartColor,
                        )
                        Text(
                            text = "大学进度",
                            fontSize = 10.sp,
                            color = inkMuted,
                        )
                    }
                    Column(
                        modifier = Modifier.weight(1f),
                        horizontalAlignment = Alignment.End,
                    ) {
                        Text(
                            text = "${progress.graduationYear}.06",
                            fontSize = 19.sp,
                            fontWeight = FontWeight.Bold,
                            color = inkPrimary,
                            textAlign = TextAlign.End,
                        )
                        Text(
                            text = "毕业 · 盛夏",
                            fontSize = 11.sp,
                            color = inkMuted,
                            textAlign = TextAlign.End,
                        )
                    }
                }

                Spacer(Modifier.height(14.dp))

                // 航线进度轨
                Canvas(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(22.dp),
                ) {
                    val pad = 7.dp.toPx()
                    val cy = size.height / 2f
                    val trackStart = pad
                    val trackEnd = size.width - pad
                    val span = (trackEnd - trackStart).coerceAtLeast(1f)
                    val curX = trackStart + span * anim.value.coerceIn(0f, 1f)

                    // 未来虚线航道
                    drawLine(
                        color = dashColor,
                        start = Offset(trackStart, cy),
                        end = Offset(trackEnd, cy),
                        strokeWidth = 2.5.dp.toPx(),
                        cap = StrokeCap.Round,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 8f)),
                    )

                    // 学年刻度点
                    for (yr in 1 until progress.durationYears) {
                        val tx = trackStart + span * (yr.toFloat() / progress.durationYears.toFloat())
                        drawCircle(
                            color = if (tx <= curX) routeStartColor.copy(alpha = 0.5f) else dashColor,
                            radius = 2.dp.toPx(),
                            center = Offset(tx, cy),
                        )
                    }

                    // 已飞行渐变航线
                    if (curX > trackStart + 1f) {
                        drawLine(
                            brush = Brush.horizontalGradient(
                                colors = listOf(routeStartColor, routeEndColor),
                                startX = trackStart,
                                endX = trackEnd,
                            ),
                            start = Offset(trackStart, cy),
                            end = Offset(curX, cy),
                            strokeWidth = 3.5.dp.toPx(),
                            cap = StrokeCap.Round,
                        )
                    }

                    // 起点实心点 & 终点空心环
                    drawCircle(color = routeStartColor, radius = 4.dp.toPx(), center = Offset(trackStart, cy))
                    drawCircle(color = ticketBg, radius = 4.5.dp.toPx(), center = Offset(trackEnd, cy))
                    drawCircle(
                        color = if (progress.isGraduated) SuccessGreen else dashColor,
                        radius = 4.5.dp.toPx(),
                        center = Offset(trackEnd, cy),
                        style = Stroke(width = 2.dp.toPx()),
                    )

                    // 当前航标小纸飞机 / 箭头
                    val markerSize = 6.dp.toPx()
                    val markerColor = if (progress.isGraduated) SuccessGreen else routeEndColor
                    drawCircle(
                        color = markerColor.copy(alpha = 0.22f),
                        radius = markerSize * 1.55f,
                        center = Offset(curX, cy),
                    )
                    val plane = Path().apply {
                        moveTo(curX + markerSize, cy)
                        lineTo(curX - markerSize * 0.75f, cy - markerSize * 0.72f)
                        lineTo(curX - markerSize * 0.35f, cy)
                        lineTo(curX - markerSize * 0.75f, cy + markerSize * 0.72f)
                        close()
                    }
                    drawPath(plane, color = markerColor)
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    val labels = listOf("大一", "大二", "大三", "大四", "大五").take(progress.durationYears)
                    labels.forEachIndexed { idx, label ->
                        val active = !progress.isBeforeStart && !progress.isGraduated &&
                            ((progress.currentSemesterIndex - 1) / 2) == idx
                        Text(
                            text = label,
                            fontSize = 10.sp,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (active) routeStartColor else inkMuted.copy(alpha = 0.75f),
                        )
                    }
                }
            }

            // 3. 撕口虚线（精确落在左右半圆缺口连线上）
            Canvas(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(1.dp)
                    .background(stubBg),
            ) {
                val inset = (TICKET_NOTCH_RADIUS + 4.dp).toPx()
                drawLine(
                    color = dashColor,
                    start = Offset(inset, 0f),
                    end = Offset(size.width - inset, 0f),
                    strokeWidth = 1.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 8f)),
                )
            }

            // 4. 票根 4 列元数据（固定 72dp 高度，与 TicketShape 缺口精确齐平）
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(TICKET_STUB_HEIGHT)
                    .background(stubBg)
                    .padding(horizontal = 18.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                TicketStubMetric(
                    label = "年级",
                    value = progress.gradeLabel,
                    inkPrimary = inkPrimary,
                    inkMuted = inkMuted,
                    modifier = Modifier.weight(1f),
                )
                TicketStubMetric(
                    label = "学期",
                    value = "${progress.currentSemesterIndex}/${progress.totalSemesters}",
                    inkPrimary = inkPrimary,
                    inkMuted = inkMuted,
                    modifier = Modifier.weight(1f),
                )
                TicketStubMetric(
                    label = "已历",
                    value = "${progress.passedDays} 天",
                    inkPrimary = inkPrimary,
                    inkMuted = inkMuted,
                    modifier = Modifier.weight(1f),
                )
                TicketStubMetric(
                    label = "余下",
                    value = "${progress.remainingDays} 天",
                    inkPrimary = inkPrimary,
                    inkMuted = inkMuted,
                    alignment = Alignment.End,
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }

    if (showDialog) {
        UniversityProgressDialog(
            progress = progress,
            isManualEnrollYear = isManualEnrollYear,
            inferredEnrollYear = inferredEnrollYear,
            onHaptic = ::haptic,
            onUpdateConfig = onUpdateConfig,
            onDismiss = {
                haptic()
                showDialog = false
            },
        )
    }
}

@Composable
private fun TicketStubMetric(
    label: String,
    value: String,
    inkPrimary: Color,
    inkMuted: Color,
    modifier: Modifier = Modifier,
    alignment: Alignment.Horizontal = Alignment.Start,
) {
    Column(modifier = modifier, horizontalAlignment = alignment) {
        Text(
            text = label,
            fontSize = 10.sp,
            color = inkMuted,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = value,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = inkPrimary,
            maxLines = 1,
        )
    }
}

@Composable
private fun UniversityProgressDialog(
    progress: UniversityProgress,
    isManualEnrollYear: Boolean,
    inferredEnrollYear: Int,
    onHaptic: () -> Unit,
    onUpdateConfig: (enrollYearOverride: Int?, durationYears: Int) -> Unit,
    onDismiss: () -> Unit,
) {
    val passedMonths = (progress.passedDays / 30.4375).toInt()
    val totalMonths = (progress.totalDays / 30.4375).toInt()

    PopupCard(onDismissRequest = onDismiss) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                "大学旅途详情",
                fontSize = 19.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Tag(
                "${"%.1f".format(progress.percent)}%",
                if (progress.isGraduated) SuccessGreen else MaterialTheme.colorScheme.primary,
            )
        }
        Spacer(Modifier.height(10.dp))
        Text(
            "${progress.startDate} 启程  →  ${progress.endDate} 毕业",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(4.dp))
        Text(
            "共 ${progress.totalDays} 天 · 已度过 ${progress.passedDays} 天（约 $passedMonths/$totalMonths 个月）· 剩余 ${progress.remainingDays} 天",
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(14.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.6f))
        Spacer(Modifier.height(14.dp))

        // 入学年份校准
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Column {
                Text(
                    "入学年份",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Text(
                    if (isManualEnrollYear) "已手动校准" else "按学号/学期自动识别",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Surface(
                    onClick = {
                        onHaptic()
                        onUpdateConfig((progress.enrollYear - 1).coerceAtLeast(2016), progress.durationYears)
                    },
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier.size(32.dp),
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Text("−", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurface)
                    }
                }
                Text(
                    "${progress.enrollYear} 级",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Surface(
                    onClick = {
                        onHaptic()
                        onUpdateConfig((progress.enrollYear + 1).coerceAtMost(2035), progress.durationYears)
                    },
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier.size(32.dp),
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Text("+", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurface)
                    }
                }
            }
        }

        if (isManualEnrollYear && progress.enrollYear != inferredEnrollYear) {
            Spacer(Modifier.height(4.dp))
            Text(
                "恢复自动识别（${inferredEnrollYear} 级）",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.primary,
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable {
                        onHaptic()
                        onUpdateConfig(null, progress.durationYears)
                    }
                    .padding(vertical = 2.dp),
            )
        }

        Spacer(Modifier.height(14.dp))

        // 学制切换
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                "学制年数",
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(3, 4, 5).forEach { yrs ->
                    val active = progress.durationYears == yrs
                    Surface(
                        onClick = {
                            onHaptic()
                            onUpdateConfig(if (isManualEnrollYear) progress.enrollYear else null, yrs)
                        },
                        shape = RoundedCornerShape(50),
                        color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceVariant,
                        contentColor = if (active) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant,
                    ) {
                        Text(
                            "$yrs 年",
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                            fontSize = 12.sp,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(14.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDismiss) { Text("完成") }
        }
    }
}
