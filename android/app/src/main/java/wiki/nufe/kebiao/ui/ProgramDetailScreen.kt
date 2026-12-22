package wiki.nufe.kebiao.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.AcademicEntry
import wiki.nufe.kebiao.data.AcademicGroup
import wiki.nufe.kebiao.data.AcademicResult
import wiki.nufe.kebiao.data.ProgramSummary

private val TakingIndigo = Color(0xFF4B63E0)

private fun String.stripNullLiteral(): String =
    trim().let { if (it.equals("null", ignoreCase = true)) "" else it }

private fun formatProgramCredit(v: Double): String =
    if (v % 1.0 == 0.0) v.toInt().toString() else "%.1f".format(v)

private fun entryStatusCategory(entry: AcademicEntry): String = when {
    entry.finished || entry.badge in setOf("已完成", "已认定", "免修") -> "passed"
    entry.badge == "在修" -> "taking"
    entry.badge == "未通过" -> "failed"
    else -> "unrepaired"
}

private fun entryGradeOrNull(entry: AcademicEntry): String? {
    val part = entry.detail.split("·")
        .map { it.trim() }
        .firstOrNull { it.startsWith("成绩：") }
        ?: return null
    val value = part.removePrefix("成绩：").stripNullLiteral()
    return value.takeIf { it.isNotEmpty() && it != "未出成绩" }
}

private fun entryCleanDetail(entry: AcademicEntry): String =
    entry.detail.split("·")
        .map { it.trim() }
        .filter { part ->
            part.isNotEmpty() &&
                !part.equals("null", ignoreCase = true) &&
                !part.startsWith("成绩：") &&
                part != "未指定学期"
        }
        .joinToString(" · ")

private fun resolveProgramGroups(result: AcademicResult): List<AcademicGroup> {
    if (result.groups.isNotEmpty()) return result.groups
    return result.items
        .groupBy { it.subtitle.substringBefore(" · ").stripNullLiteral().ifBlank { "其他课程" } }
        .map { (title, list) ->
            val passed = list.count { entryStatusCategory(it) == "passed" }
            val taking = list.count { entryStatusCategory(it) == "taking" }
            val sub = buildString {
                append("$passed/${list.size} 门")
                if (taking > 0) append(" · 在修 $taking 门")
            }
            AcademicGroup(title = title, subtitle = sub, items = list, isCurrent = taking > 0)
        }
}

@Composable
internal fun ProgramDetailContent(
    result: AcademicResult,
    haptic: () -> Unit,
) {
    val groups = remember(result) { resolveProgramGroups(result) }
    val allItems = remember(groups) { groups.flatMap { it.items } }
    val summary = result.programSummary

    var statusFilter by remember { mutableStateOf("all") }
    var searchQuery by remember { mutableStateOf("") }
    var detailEntry by remember { mutableStateOf<AcademicEntry?>(null) }

    val expandedMap = remember(groups) {
        mutableStateMapOf<String, Boolean>().apply {
            val anyCurrent = groups.any { it.isCurrent || it.items.any { e -> entryStatusCategory(e) == "unrepaired" } }
            groups.forEachIndexed { idx, g ->
                val shouldOpen = if (anyCurrent) {
                    g.isCurrent || g.items.any { entryStatusCategory(it) == "unrepaired" }
                } else {
                    idx < 2
                }
                put(g.title, shouldOpen)
            }
        }
    }

    val passedCount = summary?.passedCount ?: allItems.count { entryStatusCategory(it) == "passed" }
    val takingCount = summary?.takingCount ?: allItems.count { entryStatusCategory(it) == "taking" }
    val failedCount = summary?.failedCount ?: allItems.count { entryStatusCategory(it) == "failed" }
    val unrepairedCount = summary?.unrepairedCount ?: allItems.count { entryStatusCategory(it) == "unrepaired" }

    val q = searchQuery.trim()
    val filteredGroups = remember(groups, statusFilter, q) {
        groups.mapNotNull { g ->
            val filtered = g.items.filter { entry ->
                val statusOk = statusFilter == "all" || entryStatusCategory(entry) == statusFilter
                val searchOk = q.isEmpty() ||
                    entry.title.contains(q, ignoreCase = true) ||
                    entry.subtitle.contains(q, ignoreCase = true) ||
                    g.title.contains(q, ignoreCase = true)
                statusOk && searchOk
            }
            when {
                filtered.isNotEmpty() -> g to filtered
                statusFilter == "all" && g.items.isEmpty() && (q.isEmpty() || g.title.contains(q, ignoreCase = true)) -> g to emptyList()
                else -> null
            }
        }
    }
    val forceExpand = q.isNotEmpty() || statusFilter != "all"

    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val playedAnimations = remember(result) { mutableStateMapOf<String, Boolean>() }
    val subExpandedMap = remember(groups) { mutableStateMapOf<String, Boolean>() }
    val showJumpUp by remember {
        derivedStateOf {
            listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 180
        }
    }

    Box(Modifier.fillMaxSize()) {
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        contentPadding = PaddingValues(bottom = 110.dp),
    ) {
        if (summary != null) {
            item(key = "program-hero") {
                ProgramHeroCard(
                    summary = summary,
                    passedCount = passedCount,
                    takingCount = takingCount,
                    failedCount = failedCount,
                    unrepairedCount = unrepairedCount,
                    alreadyPlayed = playedAnimations["hero"] == true,
                    onAnimationPlayed = { playedAnimations["hero"] = true },
                )
            }
        }

        item(key = "program-filters") {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val options = listOf(
                        Triple("all", "全部", allItems.size),
                        Triple("taking", "在修", takingCount),
                        Triple("unrepaired", "未修", unrepairedCount),
                        Triple("passed", "已完成", passedCount),
                        Triple("failed", "未通过", failedCount),
                    )
                    options.forEach { (key, label, count) ->
                        val selected = statusFilter == key
                        val accent = when (key) {
                            "passed" -> SuccessGreen
                            "taking" -> TakingIndigo
                            "failed" -> MaterialTheme.colorScheme.error
                            else -> MaterialTheme.colorScheme.primary
                        }
                        Surface(
                            modifier = Modifier
                                .clip(RoundedCornerShape(50))
                                .clickable {
                                    haptic()
                                    statusFilter = key
                                },
                            shape = RoundedCornerShape(50),
                            color = if (selected) accent.copy(alpha = 0.14f) else MaterialTheme.colorScheme.surface,
                            border = BorderStroke(
                                1.dp,
                                if (selected) accent.copy(alpha = 0.65f) else MaterialTheme.colorScheme.outline.copy(alpha = 0.65f),
                            ),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Text(
                                    label,
                                    fontSize = 13.sp,
                                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (selected) accent else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Text(
                                    count.toString(),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = if (selected) accent else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.75f),
                                )
                            }
                        }
                    }
                }

                OutlinedTextField(
                    value = searchQuery,
                    onValueChange = { searchQuery = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("搜索课程名、代码、模块", fontSize = 14.sp) },
                    singleLine = true,
                    shape = RoundedCornerShape(16.dp),
                    trailingIcon = if (searchQuery.isNotEmpty()) {
                        {
                            TextButton(onClick = { searchQuery = "" }) {
                                Text("清除", fontSize = 12.sp)
                            }
                        }
                    } else null,
                )
            }
        }

        if (filteredGroups.isEmpty()) {
            item(key = "program-empty") {
                SectionCard {
                    Text(
                        "没有符合当前筛选条件的课程",
                        fontSize = 14.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        } else {
            items(filteredGroups, key = { (g, _) -> "mod:${g.title}" }) { (group, shownItems) ->
                val isExpanded = forceExpand || (expandedMap[group.title] == true)
                ProgramModuleCard(
                    group = group,
                    shownItems = shownItems,
                    expanded = isExpanded,
                    forceExpandSub = forceExpand,
                    alreadyPlayed = playedAnimations["mod:${group.title}"] == true,
                    onAnimationPlayed = { playedAnimations["mod:${group.title}"] = true },
                    subExpandedMap = subExpandedMap,
                    onToggle = {
                        haptic()
                        expandedMap[group.title] = !(expandedMap[group.title] == true)
                    },
                    onClickCourse = { entry ->
                        haptic()
                        detailEntry = entry
                    },
                )
            }
        }
    }

    AnimatedVisibility(
        visible = showJumpUp,
        enter = fadeIn(tween(180)) + scaleIn(tween(180), initialScale = 0.85f),
        exit = fadeOut(tween(140)) + scaleOut(tween(140), targetScale = 0.85f),
        modifier = Modifier
            .align(Alignment.BottomEnd)
            .navigationBarsPadding()
            .padding(end = 4.dp, bottom = 24.dp),
    ) {
        Surface(
            onClick = {
                haptic()
                scope.launch {
                    if (listState.firstVisibleItemScrollOffset > 40) {
                        listState.animateScrollToItem(listState.firstVisibleItemIndex, 0)
                    } else if (listState.firstVisibleItemIndex > 0) {
                        listState.animateScrollToItem(0, 0)
                    }
                }
            },
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surface,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)),
            shadowElevation = 6.dp,
            modifier = Modifier.size(44.dp),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = "返回上层标题",
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(20.dp).rotate(-90f),
                )
            }
        }
    }
    }

    detailEntry?.let { entry ->
        ProgramCourseDetailDialog(
            entry = entry,
            onDismiss = { detailEntry = null },
        )
    }
}

@Composable
private fun ProgramHeroCard(
    summary: ProgramSummary,
    passedCount: Int,
    takingCount: Int,
    failedCount: Int,
    unrepairedCount: Int,
    alreadyPlayed: Boolean = false,
    onAnimationPlayed: () -> Unit = {},
) {
    val progressAnim = remember { Animatable(if (alreadyPlayed) 1f else 0f) }
    LaunchedEffect(summary, alreadyPlayed) {
        if (!alreadyPlayed) {
            progressAnim.animateTo(1f, tween(650, easing = FastOutSlowInEasing))
            onAnimationPlayed()
        }
    }
    val required = summary.requiredCredits.takeIf { it > 0.0 } ?: 0.0
    val earnedAndTaking = summary.passedCredits + summary.inProgressCredits
    val passedRatio = when {
        required > 0.0 -> (summary.passedCredits / required).toFloat().coerceIn(0f, 1f)
        earnedAndTaking > 0.0 -> (summary.passedCredits / earnedAndTaking).toFloat().coerceIn(0f, 1f)
        else -> 0f
    }
    val takingRatio = when {
        required > 0.0 -> (summary.inProgressCredits / required).toFloat().coerceIn(0f, (1f - passedRatio).coerceAtLeast(0f))
        earnedAndTaking > 0.0 -> (summary.inProgressCredits / earnedAndTaking).toFloat().coerceIn(0f, (1f - passedRatio).coerceAtLeast(0f))
        else -> 0f
    }
    val pct = (passedRatio * 100f).toInt()
    val trackColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f)

    SectionCard {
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
                            color = TakingIndigo,
                            startAngle = -90f + pSweep,
                            sweepAngle = tSweep,
                            useCenter = false,
                            style = stroke,
                            size = arcSize,
                        )
                    }
                    if (pSweep > 0.5f) {
                        drawArc(
                            color = SuccessGreen,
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
                        if (required > 0.0) "$pct%" else formatProgramCredit(summary.passedCredits),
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
                ProgramCreditLine(
                    dot = SuccessGreen,
                    label = "已修学分",
                    value = if (required > 0.0) "${formatProgramCredit(summary.passedCredits)} / ${formatProgramCredit(required)}"
                    else "${formatProgramCredit(summary.passedCredits)} 学分",
                )
                ProgramCreditLine(
                    dot = TakingIndigo,
                    label = "本学期在修",
                    value = "${formatProgramCredit(summary.inProgressCredits)} 学分",
                )
                Text(
                    when {
                        required > 0.0 && summary.passedCredits >= required -> "已修满毕业学分要求"
                        required > 0.0 -> "还差 ${formatProgramCredit(required - summary.passedCredits)} 学分达标"
                        else -> "已通过 $passedCount 门 · 在修 $takingCount 门"
                    },
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Spacer(Modifier.height(14.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            ProgramStatChip("已完成", passedCount, SuccessGreen, Modifier.weight(1f))
            ProgramStatChip("在修", takingCount, TakingIndigo, Modifier.weight(1f))
            ProgramStatChip("未修", unrepairedCount, MaterialTheme.colorScheme.onSurfaceVariant, Modifier.weight(1f))
            ProgramStatChip("未通过", failedCount, MaterialTheme.colorScheme.error, Modifier.weight(1f))
        }
    }
}

@Composable
private fun ProgramCreditLine(dot: Color, label: String, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(dot))
        Spacer(Modifier.width(8.dp))
        Text(label, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        Text(value, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface)
    }
}

@Composable
private fun ProgramStatChip(label: String, count: Int, tint: Color, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(14.dp),
        color = tint.copy(alpha = 0.08f),
    ) {
        Column(
            modifier = Modifier.padding(vertical = 8.dp, horizontal = 4.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(count.toString(), fontSize = 16.sp, fontWeight = FontWeight.Bold, color = tint)
            Text(label, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

private val MODULE_CREDIT_RE = Regex("已修\\s*([0-9.]+)\\s*/\\s*([0-9.]+)\\s*学分")
private val MODULE_TAKING_RE = Regex("在修\\s*([0-9.]+)\\s*学分")
private val CODE_LIKE_RE = Regex("^[A-Za-z0-9._-]+$")

private fun subModuleNameOf(entry: AcademicEntry, moduleTitle: String): String {
    val parts = entry.subtitle.split("·").map { it.stripNullLiteral() }.filter(String::isNotEmpty)
    return when {
        parts.size >= 3 -> parts[1]
        parts.size == 2 && parts[0] == moduleTitle && !CODE_LIKE_RE.matches(parts[1]) -> parts[1]
        else -> ""
    }
}

@Composable
private fun ProgramModuleCard(
    group: AcademicGroup,
    shownItems: List<AcademicEntry>,
    expanded: Boolean,
    forceExpandSub: Boolean = false,
    alreadyPlayed: Boolean = false,
    onAnimationPlayed: () -> Unit = {},
    subExpandedMap: MutableMap<String, Boolean>,
    onToggle: () -> Unit,
    onClickCourse: (AcademicEntry) -> Unit,
) {
    val passed = group.items.count { entryStatusCategory(it) == "passed" }
    val taking = group.items.count { entryStatusCategory(it) == "taking" }
    val creditMatch = MODULE_CREDIT_RE.find(group.subtitle)
    val earned = creditMatch?.groupValues?.get(1)?.toFloatOrNull()
    val required = creditMatch?.groupValues?.get(2)?.toFloatOrNull()?.takeIf { it > 0f }
    val modTaking = MODULE_TAKING_RE.find(group.subtitle)?.groupValues?.get(1)?.toFloatOrNull() ?: 0f
    val hasCreditTarget = earned != null && required != null
    val passedFrac = if (earned != null && required != null) (earned / required).coerceIn(0f, 1f) else 0f
    val takingFrac = if (earned != null && required != null) (modTaking / required).coerceIn(0f, (1f - passedFrac).coerceAtLeast(0f)) else 0f
    val chevronRot by animateFloatAsState(
        targetValue = if (expanded) 90f else 0f,
        animationSpec = tween(180),
        label = "program-chevron",
    )
    val barAnim = remember { Animatable(if (alreadyPlayed) 1f else 0f) }
    LaunchedEffect(group.title, alreadyPlayed) {
        if (!alreadyPlayed) {
            barAnim.animateTo(1f, tween(500, easing = FastOutSlowInEasing))
            onAnimationPlayed()
        }
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(22.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)),
    ) {
        Column {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clickable(onClick = onToggle)
                .padding(horizontal = 16.dp, vertical = 14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    group.title,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.width(8.dp))
                Tag(
                    if (earned != null && required != null) {
                        "${formatProgramCredit(earned.toDouble())}/${formatProgramCredit(required.toDouble())} 学分"
                    } else if (taking > 0) {
                        "在修 $taking 门"
                    } else {
                        "已过 $passed 门"
                    },
                    when {
                        earned != null && required != null && earned >= required -> SuccessGreen
                        taking > 0 || modTaking > 0f -> TakingIndigo
                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
                Spacer(Modifier.width(6.dp))
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp).rotate(chevronRot),
                )
            }
            if (group.subtitle.isNotBlank()) {
                Spacer(Modifier.height(4.dp))
                Text(
                    group.subtitle,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (hasCreditTarget) {
                Spacer(Modifier.height(8.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(6.dp)
                        .clip(RoundedCornerShape(50))
                        .background(MaterialTheme.colorScheme.outline.copy(alpha = 0.25f)),
                ) {
                    val pW = passedFrac * barAnim.value
                    val tW = takingFrac * barAnim.value
                    if (tW > 0f) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth((pW + tW).coerceIn(0f, 1f))
                                .fillMaxHeight()
                                .clip(RoundedCornerShape(50))
                                .background(TakingIndigo),
                        )
                    }
                    if (pW > 0f) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth(pW.coerceIn(0f, 1f))
                                .fillMaxHeight()
                                .clip(RoundedCornerShape(50))
                                .background(SuccessGreen),
                        )
                    }
                }
            }
        }
        AnimatedVisibility(
            visible = expanded,
            enter = expandVertically(tween(220)) + fadeIn(tween(180)),
            exit = shrinkVertically(tween(180)) + fadeOut(tween(120)),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                if (shownItems.isEmpty()) {
                    Text(
                        "暂无课程明细，以教务学分认定或实践学分为准",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 8.dp),
                    )
                } else {
                    val subGroups = shownItems.groupBy { subModuleNameOf(it, group.title) }
                    val hasSubModules = subGroups.keys.any { it.isNotEmpty() }
                    if (hasSubModules) {
                        subGroups.forEach { (subName, subItems) ->
                            if (subName.isEmpty()) {
                                subItems.forEach { entry ->
                                    ProgramCourseRow(entry = entry, onClick = { onClickCourse(entry) })
                                }
                            } else {
                                val subKey = "${group.title}::$subName"
                                val subOpen = forceExpandSub || (subExpandedMap[subKey] == true)
                                val subPassed = subItems.count { entryStatusCategory(it) == "passed" }
                                val subChevron by animateFloatAsState(
                                    targetValue = if (subOpen) 90f else 0f,
                                    animationSpec = tween(160),
                                    label = "sub-chevron",
                                )
                                Surface(
                                    modifier = Modifier.fillMaxWidth(),
                                    shape = RoundedCornerShape(14.dp),
                                    color = MaterialTheme.colorScheme.background.copy(alpha = 0.45f),
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.35f)),
                                ) {
                                    Column {
                                        Row(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .clickable {
                                                    subExpandedMap[subKey] = !subOpen
                                                }
                                                .padding(horizontal = 12.dp, vertical = 10.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            Box(
                                                modifier = Modifier
                                                    .size(6.dp)
                                                    .clip(CircleShape)
                                                    .background(if (subPassed > 0) SuccessGreen else TakingIndigo.copy(alpha = 0.8f)),
                                            )
                                            Spacer(Modifier.width(8.dp))
                                            Text(
                                                subName,
                                                fontSize = 13.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                color = MaterialTheme.colorScheme.onSurface,
                                                modifier = Modifier.weight(1f),
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            Text(
                                                if (subPassed > 0) "已过 $subPassed / ${subItems.size} 门" else "${subItems.size} 门",
                                                fontSize = 11.sp,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            )
                                            Spacer(Modifier.width(4.dp))
                                            Icon(
                                                painter = painterResource(R.drawable.ic_chevron_right),
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                                modifier = Modifier.size(14.dp).rotate(subChevron),
                                            )
                                        }
                                        AnimatedVisibility(
                                            visible = subOpen,
                                            enter = expandVertically(tween(180)) + fadeIn(tween(140)),
                                            exit = shrinkVertically(tween(150)) + fadeOut(tween(100)),
                                        ) {
                                            Column(
                                                modifier = Modifier
                                                    .fillMaxWidth()
                                                    .padding(start = 8.dp, end = 8.dp, bottom = 8.dp),
                                                verticalArrangement = Arrangement.spacedBy(6.dp),
                                            ) {
                                                subItems.forEach { entry ->
                                                    ProgramCourseRow(entry = entry, onClick = { onClickCourse(entry) })
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        shownItems.forEach { entry ->
                            ProgramCourseRow(entry = entry, onClick = { onClickCourse(entry) })
                        }
                    }
                }
            }
        }
        }
    }
}

@Composable
private fun ProgramCourseRow(
    entry: AcademicEntry,
    onClick: () -> Unit,
) {
    val category = entryStatusCategory(entry)
    val accent = when (category) {
        "passed" -> SuccessGreen
        "taking" -> TakingIndigo
        "failed" -> MaterialTheme.colorScheme.error
        else -> MaterialTheme.colorScheme.outline.copy(alpha = 0.7f)
    }
    val grade = entryGradeOrNull(entry)
    val cleanDetail = entryCleanDetail(entry)
    val badgeText = grade ?: entry.badge.stripNullLiteral().ifBlank { "未修" }
    val badgeColor = when {
        category == "failed" -> MaterialTheme.colorScheme.error
        grade != null || category == "passed" -> SuccessGreen
        category == "taking" -> TakingIndigo
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.background.copy(alpha = 0.55f))
            .clickable(onClick = onClick)
            .height(IntrinsicSize.Min)
            .padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .width(3.5.dp)
                .fillMaxHeight()
                .clip(RoundedCornerShape(50))
                .background(accent),
        )
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(
                entry.title.stripNullLiteral().ifBlank { "未命名课程" },
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (cleanDetail.isNotEmpty()) {
                Spacer(Modifier.height(2.dp))
                Text(
                    cleanDetail,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Spacer(Modifier.width(8.dp))
        Tag(badgeText, badgeColor)
    }
}

@Composable
private fun ProgramCourseDetailDialog(
    entry: AcademicEntry,
    onDismiss: () -> Unit,
) {
    val subParts = entry.subtitle.split("·").map { it.stripNullLiteral() }.filter(String::isNotEmpty)
    val moduleName = subParts.getOrNull(0).orEmpty()
    val subModule = if (subParts.size >= 3) subParts[1] else ""
    val courseCode = if (subParts.size >= 3) subParts[2] else subParts.getOrNull(1).orEmpty()
    val detailParts = entry.detail.split("·").map { it.stripNullLiteral() }.filter(String::isNotEmpty)
    val credits = detailParts.firstOrNull { it.endsWith("学分") }.orEmpty()
    val grade = detailParts.firstOrNull { it.startsWith("成绩：") }?.removePrefix("成绩：").orEmpty()
    val term = detailParts.firstOrNull { !it.endsWith("学分") && !it.startsWith("成绩：") && it != "未指定学期" }.orEmpty()

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                entry.title.stripNullLiteral().ifBlank { "课程详情" },
                fontWeight = FontWeight.SemiBold,
                fontSize = 17.sp,
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (moduleName.isNotEmpty()) DialogInfoRow("所属模块", moduleName)
                if (subModule.isNotEmpty()) DialogInfoRow("子模块", subModule)
                if (courseCode.isNotEmpty()) DialogInfoRow("课程代码", courseCode)
                if (credits.isNotEmpty()) DialogInfoRow("学分", credits)
                DialogInfoRow("修读状态", entry.badge.stripNullLiteral().ifBlank { "状态待确认" })
                if (grade.isNotEmpty()) DialogInfoRow("成绩", grade)
                if (term.isNotEmpty()) DialogInfoRow("建议学期", term)
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("知道了") }
        },
    )
}

@Composable
private fun DialogInfoRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(
            label,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(76.dp),
        )
        Text(
            value,
            fontSize = 13.sp,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}
