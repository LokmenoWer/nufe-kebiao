#if os(macOS)
import SwiftUI

struct MenuSchedule: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Date?

    var body: some View {
        VStack(spacing: 0) {
            if let book = model.notebook {
                TimelineView(.everyMinute) { context in
                    let now = context.date
                    let day = selected ?? Campus.day(now)
                    header(book, day: day, now: now)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if model.requiresLogin || model.syncMessage != nil {
                                Button {
                                    showMain()
                                    model.tab = .account
                                } label: {
                                    Label(
                                        model.requiresLogin ? "需要更新登录或订阅，当前为离线记录" : "刷新未完成，查看原因",
                                        systemImage: "exclamationmark.triangle"
                                    )
                                    .font(.callout).foregroundStyle(.orange)
                                }.buttonStyle(.plain)
                            }
                            lessons(book, day: day, now: now)
                            if !book.primary.changes.isEmpty {
                                Button("未读课表变动 · \(book.primary.changes.count)", systemImage: "arrow.triangle.2.circlepath")
                                {
                                    visit("changes")
                                }.buttonStyle(.link)
                            }
                            if let exam = book.exams.pending(at: now).first {
                                Divider()
                                Button {
                                    visit("exams")
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "pencil.and.list.clipboard").foregroundStyle(.orange)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(exam.name).font(.headline)
                                            let label =
                                                exam.phase(at: now) == .active
                                                ? "考试中" : Campus.relative(exam.start, now: now)
                                            Text(
                                                [label, Campus.interval(exam.start, exam.end), exam.room].joinedNonempty()
                                            ).font(.callout).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            Divider()
                            taskList(book.assignments.pendingTasks(), now: now)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 326)
                }
                Divider()
            }
            HStack {
                Button("打开南财课表") { showMain() }
                Spacer()
                if model.canRefreshSchedule {
                    if model.loading || model.planner.refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("刷新", systemImage: "arrow.clockwise") { Task { await model.refresh(primaryOnly: true) } }
                            .labelStyle(.iconOnly).help("刷新常用学期与系统安排")
                    }
                }
                Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }.padding(12)
        }.frame(width: 344)
            .privacySensitive()
            .task {
                selected = nil; model.restore(); await model.refreshIfNeeded()
            }
    }

    private func header(_ book: Notebook, day: Date, now: Date) -> some View {
        let term = book.primary.term
        let bounds = book.primary.termBounds
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Campus.short(day))  \(Campus.weekdayText(day))").font(.title3.bold())
                Text([term.name, term.label(for: day)].joinedNonempty()).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("前一天", systemImage: "chevron.left") { selected = term.closestDay(to: Campus.adding(-1, to: day)) }
                .labelStyle(.iconOnly).disabled(day <= bounds.lowerBound)
            Button("今天") { selected = nil }.disabled(day == Campus.day(now))
            Button("后一天", systemImage: "chevron.right") { selected = term.closestDay(to: Campus.adding(1, to: day)) }
                .labelStyle(.iconOnly).disabled(day >= bounds.upperBound)
        }.padding(14)
    }

    @ViewBuilder private func lessons(_ book: Notebook, day: Date, now: Date) -> some View {
        let agenda = book.primary.agenda
        let rows = agenda.on(day)
        if rows.isEmpty {
            Text(book.primary.termBounds.contains(day) ? "这一天没有排课" : "不在常用学期范围内").foregroundStyle(.secondary)
        }
        ForEach(rows) { item in
            lessonRow(item, now: now)
        }
        if day == Campus.day(now), let next = agenda.next(after: now), next.day != day {
            Text("下次上课  " + Campus.relative(next.day, now: now)).font(.caption.bold()).foregroundStyle(.secondary)
            lessonRow(next, now: now)
        }
    }

    private func lessonRow(_ item: Meeting, now: Date) -> some View {
        Button {
            showMain()
            if let url = item.liveItem?.lessonURL {
                model.open(url)
            } else {
                model.open(URL(string: "nufetimetable://day?date=\(Campus.ymd(item.day))")!)
                model.modal = .meeting(item)
            }
        } label: {
            HStack(spacing: 10) {
                Capsule().fill(item.isCurrent(now) ? Color.green : Color.brand).frame(width: 4, height: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.course.name).font(.headline)
                    Text([item.course.clock.or(item.course.units).or("时间待定"), item.course.location].joinedNonempty()).font(
                        .callout
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                if item.isCurrent(now) { Text("上课中").font(.caption.bold()).foregroundStyle(.green) }
            }.opacity(item.phase(at: now) == .finished ? 0.5 : 1).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func taskList(_ tasks: [Assignment], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button("待办事项 · \(tasks.count)") { visit("tasks") }.font(.headline)
                Spacer()
                Button("新建待办", systemImage: "plus.circle.fill") { visit("tasks?new=1") }.labelStyle(.iconOnly)
                    .foregroundStyle(Color.brand)
            }
            ForEach(tasks.prefix(3)) { task in
                Button {
                    showMain(); model.open(task.url)
                } label: {
                    HStack {
                        Text(task.title).lineLimit(2)
                        Spacer()
                        Text(task.dueText(at: now)).font(.caption).foregroundStyle(
                            task.isOverdue(at: now) ? .red : Color.secondary)
                    }.contentShape(Rectangle())
                }
            }
        }.buttonStyle(.plain)
    }

    private func visit(_ path: String) {
        showMain()
        if let url = URL(string: "nufetimetable://" + path) { model.open(url) }
    }
    private func showMain() {
        dismiss()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
