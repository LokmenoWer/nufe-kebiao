package wiki.nufe.kebiao.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.LocalSize
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.ColumnScope
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import wiki.nufe.kebiao.data.Cancelled
import wiki.nufe.kebiao.data.DayPlan
import wiki.nufe.kebiao.data.EmptyKind
import wiki.nufe.kebiao.data.Exam
import wiki.nufe.kebiao.data.Now
import wiki.nufe.kebiao.data.Note
import wiki.nufe.kebiao.data.Tone
import wiki.nufe.kebiao.data.Payload
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.Slot
import wiki.nufe.kebiao.data.State
import wiki.nufe.kebiao.data.WEEKDAY
import wiki.nufe.kebiao.data.buildTodayPlan
import wiki.nufe.kebiao.data.headerNote
import wiki.nufe.kebiao.data.isRestMessage
import wiki.nufe.kebiao.data.lessonMs
import wiki.nufe.kebiao.data.shortDate

/** 今天：正在上的课倒计时到下课，下一节 1 小时内倒计时到上课；今天全部上完后直接显示明天的完整课表。 */
class TodayWidget : DayWidget()

class TodayReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = TodayWidget()

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        onWidgetSystemUpdate(context)
        super.onUpdate(context, appWidgetManager, appWidgetIds)
    }
}

private const val ROW_H = 44      // 列表一行（课名 + 时间教室）的高度，含间距；汉字行高约 1.4 倍字号
private const val HEADER_H = 26

open class DayWidget : GlanceAppWidget() {
    override val sizeMode = SizeMode.Exact
    override val previewSizeMode = SizeMode.Responsive(
        setOf(DpSize(140.dp, 140.dp), DpSize(250.dp, 140.dp), DpSize(250.dp, 250.dp)),
    )

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            val data = rememberWidgetData(context)
            GlanceTheme(colors = WidgetColors) {
                val message = placeholderMessage(data)
                if (message != null) Placeholder(context, message) else DayContent(context, data)
            }
        }
    }

    override suspend fun providePreview(context: Context, widgetCategory: Int) {
        provideContent { GlanceTheme(colors = WidgetColors) { DayPreview(context) } }
    }
}

/** Android 15+ 小组件选择器里的生成预览：不读账号数据，画一张稳定的示意卡片。 */
@Composable
private fun DayPreview(context: Context) {
    val small = LocalSize.current.height < 180.dp
    WidgetRoot(onClick = openApp(context)) {
        Column(GlanceModifier.fillMaxSize()) {
            Header("今天", "周一 11/2", null, compact = true)
            Spacer(GlanceModifier.height(4.dp))
            PreviewLesson("算法设计与分析", "13:30–14:55 · 博观楼 JB404", "#9c36b5")
            Spacer(GlanceModifier.height(5.dp))
            PreviewLesson("企业营销道德", "18:30–20:50 · 德济楼 Z2-112", "#e8590c")
            if (!small) {
                Spacer(GlanceModifier.height(5.dp))
                PreviewLesson("大学英语", "10:00–11:35 · 德济楼 305", "#2f9e44")
            }
        }
    }
}

@Composable
private fun PreviewLesson(name: String, meta: String, color: String) {
    Chip(color, height = 40.dp) {
        Column(GlanceModifier.fillMaxWidth()) {
            Label(name, size = 12.sp, bold = true, color = chipText(color))
            Label(meta, size = 10.sp, color = GlanceTheme.colors.onSurfaceVariant)
        }
    }
}

@Composable
private fun DayContent(context: Context, data: WidgetData) {
    val snapshot = data.snapshot!!
    val now = Now.current()
    val plan = buildTodayPlan(snapshot.payload, now)
    val size = LocalSize.current
    val tablet = context.resources.configuration.smallestScreenWidthDp >= 600
    // 平板只把 1×1 当小号；1×2 / 2×2 用列表。手机沿用原来的宽度判断，避免改坏手机上正常的版面。
    val small = if (tablet) size.width < 220.dp && size.height < 220.dp else size.width < 200.dp
    val smallList = small && Repository(context).widgetSmallList
    val tomorrowList = if (smallList && plan.slots.isEmpty() && !plan.showPreviewTitle &&
        plan.emptyKind != EmptyKind.ALL_CANCELLED && plan.cancelled.isEmpty()
    ) plan.preview else null
    val changed = plan.slots.any { it.lesson.changed } || plan.cancelled.isNotEmpty()
    val note = if (data.needsLogin) {
        Note(if (small) "App 内登录" else "在 App 重新登录", Tone.WARN)
    } else headerNote(snapshot, plan.day, now, compact = small, changed = changed)
    val dateText = (tomorrowList?.day ?: plan.day)?.let { "周${WEEKDAY[it.weekday]} ${shortDate(it.date)}" }.orEmpty()
    val count = tomorrowList?.slots?.size ?: plan.slots.size
    val subtitle = when {
        small && count > 0 -> "还有 $count 门"
        small -> plan.statusSummary
        count > 0 && dateText.isNotEmpty() -> "$dateText · 还有 $count 门"
        count > 0 -> "还有 $count 门"
        dateText.isNotEmpty() -> "$dateText · ${plan.statusSummary}"
        else -> plan.statusSummary
    }
    WidgetRoot(onClick = openApp(context, "day")) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            Header(if (tomorrowList != null) "明天" else plan.title, if (data.needsLogin) "" else subtitle, if (small && !data.needsLogin) null else note, compact = small)
            Spacer(GlanceModifier.height(4.dp))
            when {
                tomorrowList != null -> LessonList(context, tomorrowList.slots, tomorrowList.cancelled, null, size.height.value - PADDING.value * 2 - HEADER_H)
                plan.slots.isEmpty() && small -> SmallEmptyFocus(plan, snapshot.payload.nextExam)
                plan.slots.isEmpty() -> EmptyState(context, plan, snapshot.payload.nextExam)
                smallList -> LessonList(context, plan.slots, plan.cancelled, null, size.height.value - PADDING.value * 2 - HEADER_H)
                small -> Focus(context, plan)
                else -> LessonList(context, plan.slots, plan.cancelled, plan.day?.date, size.height.value - PADDING.value * 2 - HEADER_H)
            }
        }
    }
}

private const val MORE_H = 16f  // “还有 N 节”一行

/**
 * 小号（和 iOS 的小号一样）：只画最要紧的一节——正在上的，或下一节。
 * 从上到下：“上课中 / 下一节”（调过的课加“· 调课”）→ 大字起止时间 → 课名（课程色）→ 教室 → 倒计时 → “之后还有 N 节”或停课。
 */
@Composable
private fun ColumnScope.Focus(context: Context, plan: DayPlan) {
    val slot = plan.slots.first()
    val lesson = slot.lesson
    val date = plan.day?.date
    val height = LocalSize.current.height.value
    val tag = when (slot.state) {
        State.LIVE -> "上课中"
        State.NEXT -> "下一节"
        else -> ""
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (tag.isNotEmpty()) Label(tag, size = 11.sp, bold = true, color = if (slot.state == State.LIVE) solid(LIVE) else GlanceTheme.colors.primary)
        if (lesson.changed) Label(if (tag.isNotEmpty()) " · 调课" else "调课", size = 11.sp, bold = true, color = solid(WARN))
    }
    Label("${lesson.start}–${lesson.end}", size = 18.sp, bold = true)
    // 2×2 一般只有 140dp 上下：课名矮的时候只写一行
    Label(lesson.name, size = 14.sp, bold = true, lines = if (height >= 170) 2 else 1, color = chipText(lesson.color))
    Label(roomText(lesson.room, lesson.was), size = 11.sp,
        color = if (lesson.changed) solid(WARN) else GlanceTheme.colors.onSurfaceVariant)
    if (date != null) StateLine(context, slot, date)
    Spacer(GlanceModifier.defaultWeight())
    val more = plan.slots.size - 1
    when {
        plan.cancelled.isNotEmpty() -> Label(cancelledText(plan.cancelled), size = 10.sp, color = solid(WARN))
        more > 0 -> Label("之后还有 $more 节", size = 10.sp, color = GlanceTheme.colors.onSurfaceVariant)
    }
}

/** 倒计时（系统每秒自己走）：上课中“还剩 mm:ss”，下一节“距上课 h:mm:ss”——不论多久以后都显示。 */
@Composable
private fun StateLine(context: Context, slot: Slot, date: String) {
    val lesson = slot.lesson
    Row(verticalAlignment = Alignment.CenterVertically) {
        when (slot.state) {
            State.LIVE -> {
                Label("还剩 ", size = 11.sp, color = GlanceTheme.colors.onSurfaceVariant)
                Countdown(context, lessonMs(date, lesson.end), LIVE)
            }
            State.NEXT -> {
                Label("距上课 ", size = 11.sp, color = GlanceTheme.colors.onSurfaceVariant)
                Countdown(context, lessonMs(date, lesson.start), ACCENT)
            }
            else -> Unit
        }
    }
}

fun roomText(room: String, was: String? = null): String {
    val place = room.ifEmpty { "地点待定" }
    return if (was != null) "$place（$was）" else place
}

private val CAMPUS_PREFIX = Regex("^\\s*\\S*?校区\\s*")
private val ROOM_CODE = Regex("[A-Za-z]+\\d[A-Za-z0-9-]*")
private val ROOM_SPACES = Regex("\\s+")

/** 和 iOS 窄卡片一致：空间不够时优先留下房间编号；纯数字房间去掉楼名会认不出，保留楼名。 */
internal fun compactRoom(room: String): String {
    val trimmed = room.trim().ifEmpty { return "地点待定" }
    val withoutCampus = trimmed.replaceFirst(CAMPUS_PREFIX, "").ifBlank { trimmed }
    val compact = withoutCampus.replace(ROOM_SPACES, "")
    return ROOM_CODE.findAll(compact).lastOrNull()?.value ?: compact
}

internal fun fitRoom(room: String, width: Float, measure: (String) -> Float): String {
    val full = room.trim().ifEmpty { "地点待定" }
    if (measure(full) <= width) return full
    return compactRoom(full)
}

fun cancelledText(list: List<Cancelled>) = "停课：" + list.joinToString("、") { "${it.name} ${it.start}" }

/**
 * 中 / 大号：按高度能放几行就放几行，放不下的合成“还有 N 节”；有停课时停课比“还有 N 节”更要紧，挤掉最后一节。
 * 大号（拉高拉宽）再写上教师。
 */
@Composable
private fun ColumnScope.LessonList(context: Context, slots: List<Slot>, cancelled: List<Cancelled>, date: String?, height: Float) {
    val size = LocalSize.current
    val showTeacher = size.width.value >= 250 && size.height.value >= 250
    val fitAll = ((height + 4) / ROW_H).toInt()
    val reserve = (if (cancelled.isNotEmpty()) MORE_H else 0f)
    val shown = if (slots.size <= ((height - reserve + 4) / ROW_H).toInt()) slots
    else slots.take(maxOf(1, ((height - reserve - MORE_H + 4) / ROW_H).toInt()))
    for (slot in shown) {
        LessonRow(context, slot, date, showTeacher)
        Spacer(GlanceModifier.height(4.dp))
    }
    if (cancelled.isNotEmpty() && fitAll > 0) Label(cancelledText(cancelled), size = 11.sp, color = solid(WARN))
    val hidden = slots.size - shown.size
    if (hidden > 0) {
        val last = slots.last().lesson
        Label("还有 $hidden 节 · 到 ${last.end}", size = 11.sp, color = GlanceTheme.colors.onSurfaceVariant)
    }
}

/** 一行课：课名（调过的加“调”）、“起止 · 教室 · 教师”（调过的标橙色），右边“上课中 / 下一节”和倒计时。 */
@Composable
private fun LessonRow(context: Context, slot: Slot, date: String?, showTeacher: Boolean = false) {
    val lesson = slot.lesson
    val live = slot.state == State.LIVE
    val size = LocalSize.current
    val m = remember(context.resources.configuration.fontScale, context.resources.displayMetrics.density) {
        TextMeasure(context)
    }
    val metaSp = if (size.width.value < 200) 10f else 11f
    val countdownW = if (date != null && (live || slot.state == State.NEXT)) 64f else 0f
    val metaW = size.width.value - PADDING.value * 2 - 11f - countdownW
    val time = "${lesson.start}–${lesson.end}"
    val roomW = metaW - m.width("$time · ", metaSp, false)
    val place = fitRoom(roomText(lesson.room), roomW) { m.width(it, metaSp, false) }
    val meta = listOfNotNull(time, roomText(place, lesson.was),
        lesson.teachers.takeIf { showTeacher && it.isNotEmpty() }).joinToString(" · ")
    Chip(lesson.color, height = 40.dp) {
        Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = GlanceModifier.defaultWeight()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Label(lesson.name, size = 13.sp, bold = true, color = chipText(lesson.color))
                    if (lesson.changed) Label(" 调", size = 11.sp, bold = true, color = solid(WARN))
                }
                Label(meta, size = metaSp.sp,
                    color = if (lesson.changed) solid(WARN) else GlanceTheme.colors.onSurfaceVariant)
            }
            if (date != null && (live || slot.state == State.NEXT)) {
                Spacer(GlanceModifier.width(4.dp))
                // 嵌入的 RemoteViews 不受 Glance 的权重约束，给它一个固定宽度，免得把课名挤没
                Column(modifier = GlanceModifier.width(60.dp), horizontalAlignment = Alignment.End) {
                    Label(if (live) "上课中" else "下一节", size = 10.sp, bold = true,
                        color = if (live) solid(LIVE) else GlanceTheme.colors.primary)
                    Countdown(context, lessonMs(date, if (live) lesson.end else lesson.start), if (live) LIVE else ACCENT)
                }
            }
        }
    }
}

/**
 * 2×2 小号无课态：与有课时的 [Focus] 保持完全一致的 4 层极简排版，无内嵌色块与分割线。
 */
@Composable
private fun ColumnScope.SmallEmptyFocus(plan: DayPlan, exam: Exam?) {
    val height = LocalSize.current.height.value
    val preview = plan.preview
    val first = preview?.slots?.firstOrNull()?.lesson
    if (preview != null && first != null) {
        Label(preview.title, size = 11.sp, bold = true, color = solid(ACCENT))
        Label("${first.start}–${first.end}", size = 18.sp, bold = true)
        Label(
            first.name,
            size = 14.sp,
            bold = true,
            lines = if (height >= 170) 2 else 1,
            color = chipText(first.color),
        )
        Label(
            compactRoom(first.room),
            size = 11.sp,
            color = GlanceTheme.colors.onSurfaceVariant,
        )
        Spacer(GlanceModifier.defaultWeight())
        val todayCancelled = if (plan.emptyKind == EmptyKind.ALL_CANCELLED) {
            plan.day?.cancelled.orEmpty()
        } else {
            plan.cancelled
        }
        when {
            exam != null -> Label("考试 · ${exam.course}", size = 10.sp, bold = true, color = solid(WARN))
            todayCancelled.isNotEmpty() -> Label(
                "今日停课 ${todayCancelled.size} 门",
                size = 10.sp,
                color = solid(WARN),
            )
            preview.slots.size > 1 -> Label(
                "共 ${preview.slots.size} 门课",
                size = 10.sp,
                color = GlanceTheme.colors.onSurfaceVariant,
            )
        }
        return
    }

    val (tagText, heroText, noteText, accent) = when (plan.emptyKind) {
        EmptyKind.AFTER_TERM -> SmallEmptyCopy("本学期", "已结课", "后续暂无排课", ACCENT)
        EmptyKind.HOLIDAY -> SmallEmptyCopy("假期", "假期中", "好好休息", REST)
        EmptyKind.BEFORE_TERM -> SmallEmptyCopy("开学前", plan.statusSummary.removePrefix("距开学 ").ifBlank { "即将开学" }, "新学期将至", ACCENT)
        EmptyKind.ALL_CANCELLED -> SmallEmptyCopy("今日", "已停课", "今日课程全部停课", WARN)
        EmptyKind.STALE -> SmallEmptyCopy("缓存", "请刷新", "点按同步最新课表", WARN)
        EmptyKind.FINISHED -> SmallEmptyCopy("今日", "已下课", "已完成今日全部课程", ACCENT)
        EmptyKind.REST_WEEKEND -> SmallEmptyCopy("周末", "无排课", "好好休息", REST)
        else -> SmallEmptyCopy("今日", "无排课", "好好休息", REST)
    }
    Label(tagText, size = 11.sp, bold = true, color = solid(accent))
    Label(
        heroText,
        size = 18.sp,
        bold = true,
        color = if (accent == REST) solid(REST) else GlanceTheme.colors.onSurface,
    )
    Spacer(GlanceModifier.height(2.dp))
    Label(noteText, size = 11.sp, lines = 2, color = GlanceTheme.colors.onSurfaceVariant)
    Spacer(GlanceModifier.defaultWeight())
    if (exam != null) {
        Label("考试 · ${exam.course}", size = 10.sp, bold = true, color = solid(WARN))
    }
}

private data class SmallEmptyCopy(
    val tag: String,
    val hero: String,
    val note: String,
    val accent: androidx.compose.ui.graphics.Color,
)

/** 扣除状态块、可选提示和预告标题，剩余高度放不下完整课程行时改用紧凑布局。 */
internal fun emptyPreviewRows(height: Float, hasCancellation: Boolean, hasExam: Boolean): Int {
    val banner = 50f
    val previewHeader = 34f
    val notices = (if (hasCancellation) 36f else 0f) + (if (hasExam) 48f else 0f)
    val available = height - PADDING.value * 2 - HEADER_H - banner - previewHeader - notices
    // Glance 的一个 Column 最多保留 10 个直接子元素。
    return (available / ROW_H).toInt().coerceIn(0, 10)
}

/**
 * 中大号（4×2 / 4×4）无课态：先以柔和着色状态块说清场景（已下课 / 空堂 / 周末 / 停课 / 结课 / 假期），
 * 再用分隔线自然衔接下次上课预告（统一展示日期、门数与首节开课时间）。
 */
@Composable
private fun ColumnScope.EmptyState(context: Context, plan: DayPlan, exam: Exam?) {
    val shownCancelled = if (plan.emptyKind == EmptyKind.ALL_CANCELLED) {
        plan.day?.cancelled.orEmpty()
    } else {
        plan.cancelled
    }
    val preview = plan.preview
    val first = preview?.slots?.firstOrNull()
    val height = LocalSize.current.height.value
    val count = emptyPreviewRows(height, shownCancelled.isNotEmpty(), exam != null)
    if (count == 0 && (first != null || exam != null || shownCancelled.isNotEmpty())) {
        // 矮卡片的标题栏已有今日状态，省掉重复的状态块，优先给停课、考试和下次上课留空间。
        if (shownCancelled.isNotEmpty()) {
            Label(cancelledText(shownCancelled), size = 10.sp, color = solid(WARN))
        }
        if (exam != null) {
            Label("${exam.type} · ${exam.course} · ${exam.time}", size = 10.sp, bold = true, color = solid(WARN))
            if (first == null) Label("${exam.campus} ${exam.room}", size = 10.sp)
        }
        if (preview != null && first != null) {
            Label("${preview.title} · ${preview.slots.size} 门", size = 11.sp, bold = true, color = solid(ACCENT))
            val lines = 1 + (if (shownCancelled.isNotEmpty()) 1 else 0) + (if (exam != null) 1 else 0)
            if (height - PADDING.value * 2 - HEADER_H - lines * MORE_H >= 40f) {
                LessonRow(context, first, null)
            } else {
                Label("${first.lesson.start} · ${first.lesson.name}", size = 11.sp, bold = true)
            }
        }
        return
    }
    val accent = when (plan.emptyKind) {
        EmptyKind.REST_WEEKDAY, EmptyKind.REST_WEEKEND, EmptyKind.HOLIDAY -> REST
        EmptyKind.ALL_CANCELLED, EmptyKind.STALE -> WARN
        else -> ACCENT
    }
    val headlineRest = isRestMessage(plan.empty)
    Row(
        modifier = GlanceModifier
            .fillMaxWidth()
            .cornerRadius(10.dp)
            .background(widgetTintBg(accent))
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = GlanceModifier
                .width(3.dp)
                .height(if (plan.emptySubtitle.isNullOrBlank()) 18.dp else 30.dp)
                .cornerRadius(2.dp)
                .background(solid(accent)),
        ) {}
        Spacer(GlanceModifier.width(8.dp))
        Column(modifier = GlanceModifier.defaultWeight()) {
            Label(
                plan.empty,
                size = 13.sp,
                bold = true,
                lines = 1,
                color = if (headlineRest) solid(REST) else GlanceTheme.colors.onSurface,
            )
            plan.emptySubtitle?.takeIf { it.isNotBlank() }?.let { sub ->
                Spacer(GlanceModifier.height(1.dp))
                Label(sub, size = 10.sp, lines = 1, color = GlanceTheme.colors.onSurfaceVariant)
            }
        }
    }
    if (shownCancelled.isNotEmpty()) {
        Spacer(GlanceModifier.height(4.dp))
        Label(cancelledText(shownCancelled), size = 10.sp, color = solid(WARN), lines = 2)
    }
    if (exam != null) {
        Column(modifier = GlanceModifier.fillMaxWidth().padding(top = 6.dp)) {
            WidgetDivider()
            Spacer(GlanceModifier.height(4.dp))
            Label("${exam.type} · ${exam.course}", size = 12.sp, bold = true, color = solid(WARN), lines = 1)
            Label("${exam.time} · ${exam.campus} ${exam.room}", size = 10.sp, color = GlanceTheme.colors.onSurfaceVariant, lines = 1)
        }
    }
    if (preview == null || first == null) return
    // 停课、考试、预告同时出现时也不能超过 Glance 的 10 个直接子元素上限。
    Spacer(GlanceModifier.height(6.dp))
    WidgetDivider()
    Row(
        modifier = GlanceModifier.fillMaxWidth().padding(top = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Label(
            "${preview.title} · ${preview.slots.size} 门",
            size = 11.sp,
            bold = true,
            color = GlanceTheme.colors.onSurfaceVariant,
            modifier = GlanceModifier.defaultWeight(),
        )
        Label("首节 ${first.lesson.start}", size = 11.sp, bold = true, color = solid(ACCENT))
    }
    Column(modifier = GlanceModifier.fillMaxWidth().clickable(openApp(context, "day"))) {
        for (slot in preview.slots.take(count)) {
            Column(modifier = GlanceModifier.fillMaxWidth().padding(top = 4.dp)) {
                LessonRow(context, slot, null)
            }
        }
    }
}
