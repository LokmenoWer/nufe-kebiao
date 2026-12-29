#if os(iOS)
import SwiftUI
import WidgetKit

/// 锁屏和 App 中的预览共用相同的布局和隐私范围。
struct WidgetLessonAccessory: View {
    let family: WidgetFamily
    let next: WidgetItem?
    let empty: String
    let now: Date
    let notice: String?
    var body: some View {
        switch family {
        case .accessoryInline:
            if let next {
                let info = WidgetGlance(next, now: now)
                Text(
                    [next.active(at: now) ? info.label : info.date, info.time, info.title, next.roomCode]
                        .joinedNonempty(" "))
            } else {
                Text(empty)
            }
        case .accessoryRectangular:
            if let next {
                let info = WidgetGlance(next, now: now)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.title).font(.headline)
                    Text(
                        [info.date, next.hasTime ? Campus.interval(next.start, next.end) : next.units, next.roomCode]
                            .joinedNonempty(" ")
                    )
                    .font(.caption)
                    if let alert = notice {
                        Text(alert).font(.caption)
                    } else if let timer = info.countdown {
                        HStack(spacing: 4) {
                            Text("距\(info.label)")
                            Text(timerInterval: timer, countsDown: true).monospacedDigit()
                        }.font(.caption.bold())
                    } else if let more = next.former ?? next.teacher {
                        Text(more).font(.caption)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(empty)
            }
        case .accessoryCircular:
            if let next {
                let info = WidgetGlance(next, now: now)
                VStack(spacing: 1) {
                    Text(info.label).font(.caption2)
                    Text(info.time).font(.caption.bold().monospacedDigit())
                }
                .lineLimit(1).minimumScaleFactor(0.72)
                .accessibilityElement(children: .ignore).accessibilityLabel(next.spoken)
            } else {
                Image(systemName: "calendar")
            }
        default: EmptyView()
        }
    }
}

struct WidgetExamAccessory: View {
    // 锁屏不显示座位号，即便用户已允许主屏幕显示。
    let plan: WidgetExamPlan
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let exam = plan.focus {
                Text(exam.name).font(.headline)
                Text([Campus.numeric(exam.start), exam.examTime, exam.roomCode].joinedNonempty(" ")).font(.caption)
                HStack(spacing: 4) {
                    Text(plan.notice ?? plan.label)
                    if plan.notice == nil, let interval = plan.interval {
                        Text(timerInterval: interval, countsDown: true).monospacedDigit()
                    }
                }.font(.caption.bold())
            } else {
                Text("考试安排").font(.headline)
                Text(plan.notice ?? plan.label).font(.caption)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.76)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WidgetTaskAccessory: View {
    let items: WidgetTasks?
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(items.map { "\($0.count) 项待完成" } ?? "待办未共享", systemImage: "checklist").font(.headline)
            if let first = items?.rows.first { Text(first.label(at: now)).font(.caption) }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}
#endif
