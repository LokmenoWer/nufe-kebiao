#if os(macOS)
import SwiftUI

struct MenuSchedule: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Date?
    @State private var finishing: UUID?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            if let book = model.notebook {
                TimelineView(.everyMinute) { context in
                    let now = context.date
                    let content = MenuDay(book, selection: selected, now: now)
                    header(book, day: content.date, now: now)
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
                            lessons(book, content: content, now: now)
                            if !book.primary.changes.isEmpty {
                                Button("未读课表变动 · \(book.primary.changes.count)", systemImage: "arrow.triangle.2.circlepath")
                                {
                                    visit("changes")
                                }.buttonStyle(.link)
                            }
                            ForEach(content.exams) { exam in
                                Divider()
                                Button {
                                    visit("exams?date=" + Campus.ymd(exam.start))
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "pencil.and.list.clipboard").foregroundStyle(.orange)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(exam.name).font(.headline)
                                            let date =
                                                exam.phase(at: now) == .active
                                                ? "考试中" : Campus.relative(exam.start, now: now)
                                            Text([date, Campus.interval(exam.start, exam.end), exam.room].joinedNonempty())
                                                .font(.callout).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            Divider()
                            taskList(content, now: now)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: height(content))
                }
                Divider()
            } else {
                Label(model.restoreError == nil ? "请先在应用中添加课表" : "请打开应用检查本机数据", systemImage: "calendar")
                    .padding(.top, 14).foregroundStyle(.secondary)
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
                selected = nil; failure = nil; model.restore(); await model.refreshIfNeeded()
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

    private func height(_ content: MenuDay) -> CGFloat {
        let upcoming = content.next == nil ? 0 : 62
        let lessonHeight = max(1, content.lessons.count) * 49 + upcoming
        let assessment = content.exams.count * 57
        let tasks = max(1, min(3, content.tasks.count)) * 32
        let estimate = CGFloat(88 + lessonHeight + assessment + tasks)
        let available = (NSScreen.main?.visibleFrame.height ?? 680) - 180
        return min(max(200, estimate), max(200, min(484, available)))
    }

    @ViewBuilder private func lessons(_ book: Notebook, content: MenuDay, now: Date) -> some View {
        if content.lessons.isEmpty {
            Text(book.primary.termBounds.contains(content.date) ? "这一天没有排课" : "不在常用学期范围内")
                .foregroundStyle(.secondary)
        }
        ForEach(content.lessons) { item in lessonRow(item, now: now) }
        if let next = content.next {
            Text("下次上课  " + Campus.relative(next.day, now: now)).font(.caption.bold()).foregroundStyle(.secondary)
            lessonRow(next, now: now)
        }
    }

    private func lessonRow(_ item: Meeting, now: Date) -> some View {
        let finished = item.phase(at: now) == .finished
        return Button {
            showMain()
            if let url = item.liveItem?.lessonURL {
                model.open(url)
            } else {
                model.open(URL(string: "nufetimetable://day?date=\(Campus.ymd(item.day))")!)
                model.modal = .meeting(item)
            }
        } label: {
            HStack(spacing: 10) {
                Capsule().fill(finished ? .gray : item.isCurrent(now) ? Color.green : Color.brand).frame(
                    width: 4, height: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.course.name).font(.headline)
                    Text([item.course.clock.or(item.course.units).or("时间待定"), item.course.location].joinedNonempty()).font(
                        .callout
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                if item.isCurrent(now) { Text("上课中").font(.caption.bold()).foregroundStyle(.green) }
            }.foregroundStyle(finished ? .secondary : .primary).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func taskList(_ content: MenuDay, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button("全部待办 · \(content.totalPending)") { visit("tasks") }.font(.headline)
                Spacer()
                if !content.today { Text("当天 \(content.tasks.count) 项").font(.caption).foregroundStyle(.secondary) }
                Button("新建待办", systemImage: "plus.circle.fill") {
                    visit("tasks?new=1&date=" + Campus.ymd(content.date))
                }.labelStyle(.iconOnly).foregroundStyle(Color.brand)
            }
            if let failure { Text(failure).foregroundStyle(.orange).font(.callout) }
            if content.tasks.isEmpty {
                Text(content.today ? "暂无待办" : "这一天没有待办到期").foregroundStyle(.secondary)
            }
            ForEach(content.tasks.prefix(3)) { task in
                HStack(spacing: 8) {
                    Button {
                        guard finishing == nil else { return }
                        finishing = task.id
                        failure = nil
                        Task {
                            let result = await model.completeTask(task.id)
                            finishing = nil
                            if !result { failure = "未能确认完成状态，请在应用里核对。" }
                        }
                    } label: {
                        if finishing == task.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "circle").font(.title3).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).disabled(finishing != nil).help("标为完成").accessibilityLabel("完成" + task.title)
                    Button {
                        showMain()
                        model.open(task.url)
                    } label: {
                        HStack {
                            Text(task.title).lineLimit(2)
                            Spacer()
                            Text(task.dueText(at: now)).font(.caption).foregroundStyle(
                                task.isOverdue(at: now) ? .red : Color.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if content.tasks.count > 3 {
                Button("另有 \(content.tasks.count - 3) 项，查看全部") { visit("tasks") }.buttonStyle(.link)
            }
        }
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
