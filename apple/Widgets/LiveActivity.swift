#if os(iOS)
import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents

struct LessonLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LessonAttributes.self) { context in
            let row = context.state.item
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 3).fill(Color(rgb: row.color)).frame(width: 5)
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.name).font(.headline).lineLimit(2)
                    Text([Campus.interval(row.start, row.end), row.room].joinedNonempty()).font(.subheadline).lineLimit(2)
                }
                Spacer()
                ActivityClock(item: row, stale: context.isStale)
                Button(intent: EndLessonActivity(id: context.activityID)) {
                    Image(systemName: "xmark").font(.caption.bold()).frame(minWidth: 24, minHeight: 32)
                }.buttonStyle(.bordered).buttonBorderShape(.circle).accessibilityLabel("结束实时活动")
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.87))
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
            .widgetURL(row.lessonURL)
        } dynamicIsland: { context in
            let row = context.state.item
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(row.name, systemImage: "book.closed.fill").lineLimit(1).font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) { ActivityClock(item: row, stale: context.isStale) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        HStack {
                            Text(row.room.or("地点待定")).lineLimit(1)
                            Spacer()
                            Text(Campus.interval(row.start, row.end))
                        }.font(.subheadline)
                        ProgressView(timerInterval: row.start...row.end, countsDown: false)
                            .tint(.mint).labelsHidden()
                    }
                }
            } compactLeading: {
                Image(systemName: context.isStale ? "checkmark.circle" : "book.closed.fill").foregroundStyle(.mint)
            } compactTrailing: {
                if context.isStale {
                    Text("已下课").font(.caption2)
                } else {
                    Text(timerInterval: row.start.addingTimeInterval(-3600)...row.end, countsDown: true, showsHours: true)
                        .monospacedDigit().font(.caption2).frame(maxWidth: 55)
                }
            } minimal: {
                Image(systemName: context.isStale ? "checkmark.circle" : "book.closed.fill").foregroundStyle(.mint)
            }
            .widgetURL(row.lessonURL)
            .keylineTint(.mint)
        }
    }
}

private struct ActivityClock: View {
    let item: WidgetItem
    let stale: Bool
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if stale {
                Text("已下课").font(.headline)
            } else {
                Text("距下课").font(.caption2)
                Text(timerInterval: item.start.addingTimeInterval(-3600)...item.end, countsDown: true)
                    .monospacedDigit().font(.headline).multilineTextAlignment(.trailing).frame(width: 88)
            }
        }.foregroundStyle(.mint)
    }
}
#endif
