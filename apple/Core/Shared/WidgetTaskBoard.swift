import SwiftUI
#if !SWIFT_PACKAGE
import AppIntents
#endif

struct WidgetTaskBoard: View {
    let items: WidgetTasks?
    let now: Date
    let size: WidgetAgenda.Size
    var interactive = false
    @Environment(\.colorScheme) private var scheme

    private var accent: Color { Color(rgb: scheme == .dark ? 0x63d6c5 : 0x00786b) }
    private var urgent: Color { Color(rgb: scheme == .dark ? 0xffaa93 : 0xb13d27) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if let items, let first = items.rows.first {
                if size == .small {
                    Spacer(minLength: 0)
                    Text(first.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    Text(first.label(at: now)).font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(first.overdue(now) ? urgent : .secondary)
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        check(first, withText: true)
                        Spacer(minLength: 0)
                        if first.priority != .none {
                            Text(first.priority.symbol).bold().foregroundStyle(urgent)
                        }
                    }.foregroundStyle(accent)
                } else {
                    GeometryReader { geo in
                        let count = min(size == .large ? 7 : 3, max(1, Int(geo.size.height / (size == .large ? 35 : 29))))
                        let height = min(size == .large ? 52 : 40, geo.size.height / CGFloat(count))
                        VStack(spacing: 0) {
                            ForEach(Array(items.rows.prefix(count))) { task in
                                row(task, height: height)
                            }
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
                Text(items == nil ? "待办尚未共享" : "待办已清空").font(.headline)
                Text(items == nil ? "在“我的”中开启小组件显示待办" : "点按添加一项安排")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 5) {
            Label("待办", systemImage: "checklist")
            if let items {
                Text("\(items.count)").font(.system(size: 13, weight: .bold, design: .rounded))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(accent.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 2)
            if size != .small {
                Text(Campus.short(now) + " " + Campus.weekdayText(now)).font(.caption).foregroundStyle(Color.secondary)
                Link(destination: URL(string: "nufetimetable://tasks?new=1")!) {
                    Image(systemName: "plus.circle.fill").font(.title3).frame(width: 28, height: 26)
                }.accessibilityLabel("添加待办")
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(accent)
    }

    private func row(_ task: WidgetTasks.Row, height: CGFloat) -> some View {
        HStack(spacing: 5) {
            check(task)
            Link(destination: task.link) {
                HStack(spacing: 5) {
                    if task.priority != .none {
                        Text(task.priority.symbol).font(.caption.bold()).foregroundStyle(urgent)
                    }
                    Text(task.title).font(.system(size: size == .large ? 15 : 14, weight: .medium))
                        .lineLimit(size == .large && height > 40 ? 2 : 1)
                    Spacer(minLength: 2)
                    Text(task.label(at: now))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(task.overdue(now) ? urgent : .secondary)
                        .fixedSize()
                }.contentShape(Rectangle())
            }
        }
        .frame(height: height)
    }

    @ViewBuilder private func check(_ task: WidgetTasks.Row, withText: Bool = false) -> some View {
        let symbol = HStack(spacing: 3) {
            Image(systemName: "circle").font(.system(size: 20, weight: .regular))
                .frame(width: 28, height: 28)
            if withText { Text("完成").font(.caption) }
        }
        .foregroundStyle(accent)
        .contentShape(Rectangle())
        Group {
            #if !SWIFT_PACKAGE
            if interactive {
                #if compiler(>=6.4)
                if #available(iOS 27, macOS 27, *) {
                    Button(intent: CompleteWidgetTask(task.id)) { symbol }
                } else {
                    Button(intent: CompleteTaskInApp(task.id)) { symbol }
                }
                #else
                Button(intent: CompleteTaskInApp(task.id)) { symbol }
                #endif
            } else {
                symbol
            }
            #else
            symbol
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel("完成\(task.title)")
    }
}
