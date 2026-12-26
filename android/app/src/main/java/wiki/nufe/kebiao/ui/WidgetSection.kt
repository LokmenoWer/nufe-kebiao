package wiki.nufe.kebiao.ui

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.widget.Toast
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import wiki.nufe.kebiao.R
import wiki.nufe.kebiao.data.Repository
import wiki.nufe.kebiao.data.WidgetListStyle
import wiki.nufe.kebiao.remind.Reminders
import wiki.nufe.kebiao.sync.Sync
import wiki.nufe.kebiao.widget.TodayReceiver
import wiki.nufe.kebiao.widget.WeekReceiver

@Composable
internal fun AddWidgetCard() {
    val context = LocalContext.current
    val view = LocalView.current
    val manager = remember { AppWidgetManager.getInstance(context) }
    var showPicker by remember { mutableStateOf(false) }
    var lastPinAt by remember { mutableLongStateOf(0L) }
    var showGuide by remember { mutableStateOf(false) }

    fun pin(receiver: Class<*>) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastPinAt < PIN_COOLDOWN_MS) return
        lastPinAt = now
        val provider = ComponentName(context, receiver)
        val ok = runCatching { manager.requestPinAppWidget(provider, null, null) }.getOrDefault(false)
        if (!ok) {
            Toast.makeText(
                context,
                "当前桌面不支持直接添加，请点击「帮助」查看手动添加步骤",
                Toast.LENGTH_LONG,
            ).show()
        }
    }

    SectionCard {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable {
                    view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    showPicker = true
                },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "添加课表小组件到桌面",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
            )
            Icon(
                painter = painterResource(R.drawable.ic_chevron_right),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(18.dp),
            )
        }
    }

    if (showPicker) {
        WidgetPickerDialog(
            onDismiss = { showPicker = false },
            onPick = { receiver ->
                showPicker = false
                pin(receiver)
            },
            onOpenHelp = {
                showPicker = false
                showGuide = true
            },
        )
    }

    if (showGuide) {
        AlertDialog(
            onDismissRequest = { showGuide = false },
            title = { Text("手动添加小组件") },
            text = {
                Text(
                    "部分系统桌面（如 OPPO、一加、vivo、华为等）需开启「创建卡片」权限或从桌面手动添加：\n\n$MANUAL_ADD",
                )
            },
            confirmButton = {
                TextButton(onClick = { showGuide = false }) { Text("知道了") }
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        showGuide = false
                        openPinWidgetSettings(context)
                    },
                ) { Text("去开启权限") }
            },
        )
    }
}

@Composable
internal fun WidgetSection() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val repo = remember { Repository(context) }
    var punctual by remember { mutableStateOf(repo.widgetPunctual) }
    var smallList by remember { mutableStateOf(repo.widgetSmallList) }
    var listStyle by remember { mutableStateOf(repo.widgetListStyle) }

    fun setSmallList(value: Boolean) {
        smallList = value
        repo.widgetSmallList = value
        scope.launch { Sync.redraw(context) }
    }

    fun setListStyle(value: WidgetListStyle) {
        if (value == listStyle) return
        listStyle = value
        repo.widgetListStyle = value
        scope.launch { Sync.redraw(context) }
    }

    fun setPunctual(value: Boolean) {
        punctual = value
        repo.widgetPunctual = value
        scope.launch(Dispatchers.IO) { Sync.armBoundary(context) }
    }

    SectionCard {
        Text("桌面小组件", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(10.dp))
        Row(
            modifier = Modifier.fillMaxWidth()
                .toggleable(value = smallList, role = Role.Switch, onValueChange = ::setSmallList)
                .heightIn(min = 48.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text("小号显示课程列表", fontSize = 14.sp)
                Spacer(Modifier.height(2.dp))
                Hint("仅适用于小号“今天”小组件，关闭后只显示一节课。")
            }
            Switch(checked = smallList, onCheckedChange = null)
        }
        if (smallList) {
            HorizontalDivider(
                modifier = Modifier.padding(vertical = 8.dp),
                color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f),
            )
            Column(Modifier.selectableGroup()) {
                for (style in WidgetListStyle.entries) {
                    val selected = style == listStyle
                    Row(
                        modifier = Modifier.fillMaxWidth()
                            .selectable(selected, role = Role.RadioButton, onClick = { setListStyle(style) })
                            .heightIn(min = 48.dp)
                            .padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(style.label, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                            Spacer(Modifier.height(2.dp))
                            Hint(style.desc)
                        }
                        RadioButton(selected = selected, onClick = null, modifier = Modifier.padding(horizontal = 14.dp))
                    }
                }
            }
        }
        // 只有普通精确闹钟可能被延后的 ROM 才需要选；其他手机不用为它多显示一个闹钟
        if (Reminders.needsAlarmClock()) {
            HorizontalDivider(
                modifier = Modifier.padding(vertical = 14.dp),
                color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f),
            )
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("小组件准时切换", fontSize = 14.sp)
                    Spacer(Modifier.height(2.dp))
                    Hint("在上下课时刻准时切换小组件状态（状态栏可能显示闹钟图标，需授予“闹钟和提醒”权限）。")
                }
                Switch(checked = punctual, onCheckedChange = ::setPunctual)
            }
        }
    }
}

@Composable
private fun WidgetPickerDialog(
    onDismiss: () -> Unit,
    onPick: (Class<*>) -> Unit,
    onOpenHelp: () -> Unit,
) {
    PopupCard(onDismissRequest = onDismiss) {
        Text("添加课表小组件", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(4.dp))
        Hint("选择一种样式添加到桌面。")
        Spacer(Modifier.height(10.dp))
        WidgetOption("今天", "查看当前或下一节课，今天没课时预告下次上课。小号可在设置中切换为课程列表。", TodayReceiver::class.java, onPick)
        HorizontalDivider(
            modifier = Modifier.padding(vertical = 4.dp),
            color = MaterialTheme.colorScheme.outline.copy(alpha = 0.7f),
        )
        WidgetOption("本周", "标准教务课表网格，按节次排列并标注准确起止时间", WeekReceiver::class.java, onPick)
        Spacer(Modifier.height(6.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .clickable(onClick = onOpenHelp)
                    .padding(vertical = 6.dp, horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "帮助",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.width(2.dp))
                Icon(
                    painter = painterResource(R.drawable.ic_chevron_right),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(14.dp),
                )
            }
            TextButton(
                onClick = onDismiss,
                contentPadding = PaddingValues(horizontal = 8.dp),
            ) { Text("取消", fontSize = 12.sp) }
        }
    }
}

@Composable
private fun WidgetOption(
    title: String,
    description: String,
    receiver: Class<*>,
    onPin: (Class<*>) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onPin(receiver) }
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.Medium)
            Spacer(Modifier.height(2.dp))
            Text(description, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text("添加", fontSize = 12.sp, color = MaterialTheme.colorScheme.primary)
    }
}
