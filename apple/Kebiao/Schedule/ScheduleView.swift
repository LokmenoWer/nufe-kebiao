import SwiftUI

struct ScheduleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let agenda: Agenda
    let book: Notebook
    @State private var showingWeeks = false
    @State private var leavingDemo = false

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 775
            let padding: CGFloat = wide ? 24 : 16
            TimelineView(.periodic(from: Campus.at(Campus.minute(.now), on: .now), by: 60)) { tick in
                ScrollView {
                    VStack(alignment: .leading, spacing: wide ? 20 : 16) {
                        header(wide)
                        if let notice { notice }
                        if wide {
                            HStack(alignment: .top, spacing: 22) {
                                dayContent(tick.date, wide: true).frame(width: min(geo.size.width * 0.345, 375))
                                WeekGrid(
                                    agenda: agenda, selected: model.selectedDay, now: tick.date,
                                    hideWeekend: model.prefs.hideWeekend, rowHeight: 51, dayAction: select,
                                    open: { model.modal = .meeting($0) }
                                )
                                .panel(22, padding: 12)
                            }
                        } else {
                            if model.mode == .day {
                                DayStrip(
                                    agenda: agenda, book: book, date: model.selectedDay, now: tick.date, onSelect: select
                                )
                                .padding(.horizontal, -2)
                                dayContent(tick.date, wide: false)
                            } else {
                                WeekGrid(
                                    agenda: agenda, selected: model.selectedDay, now: tick.date,
                                    hideWeekend: model.prefs.hideWeekend,
                                    rowHeight: max(48, min(72, (geo.size.height - 175) / 12)),
                                    dayAction: { date in
                                        select(date)
                                        model.mode = .day
                                    }, open: { model.modal = .meeting($0) }
                                )
                                .padding(.horizontal, -8)
                            }
                        }
                        if wide || model.mode == .week {
                            WeekDeadlines(book: book, selected: model.selectedDay, now: tick.date)
                            WeekSummary(agenda: agenda, selected: model.selectedDay, now: tick.date) { day in
                                select(day)
                                if !wide { model.mode = .day }
                            }
                        }
                        footer
                    }
                    .padding(.horizontal, padding).padding(.top, 10).padding(.bottom, 30)
                    .frame(maxWidth: 1440, alignment: .topLeading)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 42).onEnded { drag in
                            let move = drag.translation
                            guard abs(move.width) > 70 && abs(move.width) > abs(move.height) * 2 else { return }
                            shift(move.width > 0 ? -1 : 1)
                        })
                }
                .refreshable { if model.canRefreshSchedule { await model.refresh() } }
                .accessibilityAction(named: "刷新课表") { if model.canRefreshSchedule { Task { await model.refresh() } } }
                .background(Color.canvas)
                #if os(iOS)
                .sensoryFeedback(.selection, trigger: Campus.monday(model.selectedDay))
                #endif
                .onChange(of: Campus.day(tick.date)) { oldDate, newDate in
                    if oldDate == model.selectedDay { model.selectedDay = agenda.term.closestDay(to: newDate) }
                }
            }
            .toolbar { scheduleToolbar(wide: wide) }
        }
        .navigationTitle("课表").compactTitle()

    }

    @ToolbarContentBuilder private func scheduleToolbar(wide: Bool) -> some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .topBarLeading) {
            Button {
                model.modal = .semester
            } label: {
                Image(systemName: "books.vertical").accessibilityLabel("学期总览")
            }
        }
        ToolbarItem(placement: .principal) {
            if !wide {
                @Bindable var model = model
                Picker("课表视图", selection: $model.mode) {
                    Text("日课表").tag(ScheduleMode.day)
                    Text("周课表").tag(ScheduleMode.week)
                }
                .pickerStyle(.segmented).frame(width: 154)
            } else {
                Text(agenda.term.name).font(.headline)
            }
        }
        #else
        ToolbarItem(placement: .principal) {
            if !wide {
                @Bindable var model = model
                Picker("课表视图", selection: $model.mode) {
                    Text("日课表").tag(ScheduleMode.day)
                    Text("周课表").tag(ScheduleMode.week)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
            }
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            if model.loading { ProgressView().controlSize(.small) }
            #if os(macOS)
            if model.canRefreshSchedule {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await model.refresh() } }.disabled(model.loading)
            }
            #endif
            Button("查找课程", systemImage: "magnifyingglass") { model.modal = .search }
                .accessibilityIdentifier("schedule.search")
            Menu {
                Button("添加课程", systemImage: "book.closed") { model.modal = .course(nil) }
                    .disabled(book.current.term.range != nil)
                Button("添加待办", systemImage: "checkmark.circle") { model.modal = .assignment(nil) }
                Button("添加考试", systemImage: "pencil.and.list.clipboard") { model.modal = .exam(nil) }
                Divider()
                Button("分享周课表", systemImage: "square.and.arrow.up") { model.modal = .shareWeek }
                    .accessibilityIdentifier("schedule.share")
                Button("学期总览", systemImage: "books.vertical") { model.modal = .semester }
                Button("通知与提醒", systemImage: "bell") { model.modal = .reminders }
                if model.canRefreshSchedule {
                    Button("刷新课表", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .disabled(model.loading)
                }
            } label: {
                Label("添加与更多", systemImage: "plus")
            }
            .accessibilityIdentifier("schedule.add")
        }
    }

    private func header(_ wide: Bool) -> some View {
        let date = model.selectedDay
        let target = book.primary.term.closestDay(to: .now)
        let thisWeek = Campus.monday(date) == Campus.monday(target)
        let displayWeek = !wide && model.mode == .week
        return HStack(alignment: .center, spacing: 6) {
            Button {
                model.modal = .dates
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(displayWeek ? agenda.term.label(for: date) : Campus.short(date))
                            .font(.system(size: wide ? 30 : 26, weight: .bold, design: .rounded))
                        Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    let secondary =
                        displayWeek
                        ? "\(Campus.numeric(Campus.monday(date))) – \(Campus.numeric(Campus.adding(6, to: Campus.monday(date))))"
                        : [Campus.weekdayText(date), agenda.term.label(for: date)].joinedNonempty()
                    Text([secondary, book.kind == .demo ? "示例" : "", book.kind == .feed ? "订阅" : ""].joinedNonempty())
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            }.buttonStyle(.plain).accessibilityIdentifier("schedule.date")
            Spacer(minLength: 0)
            if !thisWeek || (!displayWeek && target != date) || book.selectedID != book.primaryID {
                let jump = target != Campus.day(.now) ? "返回" : displayWeek ? "本周" : "今天"
                Button(jump) { goToday() }
                    .font(.callout.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
            HStack(spacing: 2) {
                Button {
                    shift(-1)
                } label: {
                    chevron("left")
                }
                .disabled(!canShift(-1)).accessibilityLabel("上一周").accessibilityIdentifier("schedule.prev")
                Divider().frame(height: 16)
                Button {
                    shift(1)
                } label: {
                    chevron("right")
                }
                .disabled(!canShift(1)).accessibilityLabel("下一周").accessibilityIdentifier("schedule.next")
            }.buttonStyle(.plain).background(Color.panel, in: Capsule())
        }
    }

    private func chevron(_ direction: String) -> some View {
        Image(systemName: "chevron." + direction)
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 39, height: 38).contentShape(Rectangle())
    }

    private var notice: AnyView? {
        if model.requiresLogin {
            return AnyView(
                Button {
                    model.modal = .connect
                } label: {
                    NoteBox(
                        message: model.kind == .feed ? "订阅暂时不可用，请检查原站点登录或更换链接。已保留本机课表。" : "登录已失效，点按重新连接。已保留本机课表。",
                        symbol: "lock", color: .orange
                    ).panel(15, padding: 12)
                }.buttonStyle(.plain))
        }
        if let request = model.missingCalendar {
            return AnyView(MissingCalendarControl(request: request).panel(15, padding: 12))
        }
        if let message = model.syncMessage {
            return AnyView(
                HStack {
                    NoteBox(message: message, symbol: "wifi.exclamationmark", color: .orange)
                    Button("重试") { Task { await model.refresh() } }
                }.panel(15, padding: 12))
        }
        if !book.current.changes.isEmpty {
            return AnyView(
                Button {
                    model.modal = .changes
                } label: {
                    HStack {
                        Label("有 \(book.current.changes.count) 项排课变动", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.foregroundStyle(Color.brand).panel(15, padding: 13)
                }.buttonStyle(.plain))
        }
        return nil
    }

    @ViewBuilder private func dayContent(_ now: Date, wide: Bool) -> some View {
        let day = model.selectedDay
        let list = agenda.on(day)
        let next = agenda.focus(on: day, at: now)
        let exams = book.exams.filter { $0.shows(on: day, at: now) }.sorted { $0.start < $1.start }
        VStack(alignment: .leading, spacing: 18) {
            if wide { DayStrip(agenda: agenda, book: book, date: day, now: now, onSelect: select) }
            CampusCard(next: next, day: day, now: now, agenda: agenda) {
                if let next {
                    if next.day != day { select(next.day) } else { model.modal = .meeting(next) }
                } else {
                    model.modal = .dates
                }
            }
            if !exams.isEmpty {
                ForEach(exams) { exam in
                    Button {
                        model.modal = .examsOn(day)
                    } label: {
                        HStack {
                            IconTile(symbol: "pencil", color: .orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text([exam.phase(at: now) == .active ? "考试中" : exam.kind, exam.name].joinedNonempty()).font(
                                    .headline)
                                Text(
                                    [
                                        Campus.day(exam.start) == Campus.day(exam.end)
                                            ? Campus.interval(exam.start, exam.end) : exam.timeText, exam.detail,
                                    ].joinedNonempty()
                                ).font(
                                    .subheadline)
                            }
                            Spacer()
                        }.panel(16, padding: 14)
                    }.buttonStyle(.plain).accessibilityIdentifier("agenda.exam")
                }
            }
            DayAgenda(meetings: list, day: day, now: now, agenda: agenda, showTeachers: model.prefs.showTeachers)
            DayTasks(book: book, day: day)
        }
    }

    private var footer: some View {
        HStack {
            Button {
                model.modal = .semester
            } label: {
                Label(agenda.term.name, systemImage: "books.vertical").lineLimit(1)
            }.buttonStyle(.plain)
            Spacer()
            if model.canSync {
                Text("更新于 " + Campus.stamp(agenda.term.updated))
            } else if model.demo {
                Button("退出示例") { leavingDemo = true }.buttonStyle(.plain)
                    .accessibilityIdentifier("schedule.exitDemo")
                    .alert("退出并清除示例课表？", isPresented: $leavingDemo) {
                        Button("退出并清除", role: .destructive) {
                            guard model.demo, model.notebook?.id == book.id else { return }
                            model.erase()
                        }
                        Button("先导出备份") { model.modal = .backup }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("自建课程、考试、待办和备注将从本机移除。若要保留，请先导出备份。")
                    }
            } else {
                Text("仅存于本机")
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
    }

    private func select(_ date: Date) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            model.selectedDay = agenda.term.closestDay(to: date)
        }
    }
    private func canShift(_ amount: Int) -> Bool {
        book.current.termBounds.contains(Campus.adding(7 * amount, to: model.selectedDay))
    }
    private func shift(_ amount: Int) {
        if canShift(amount) { select(Campus.adding(7 * amount, to: model.selectedDay)) }
    }
    private func goToday() {
        if book.selectedID != book.primaryID { model.selectCached(book.primaryID) }
        model.selectedDay = book.primary.term.closestDay(to: .now)
    }
}

struct DayStrip: View {
    let agenda: Agenda
    let book: Notebook
    let date: Date
    let now: Date
    let onSelect: (Date) -> Void

    var body: some View {
        let deadlines = Dictionary(grouping: book.assignments.compactMap { $0.done ? nil : $0.day }, by: { $0 }).mapValues(
            \.count)
        HStack(spacing: 4) {
            ForEach(Campus.days(of: date), id: \.self) { day in
                let active = day == date
                let today = day == Campus.day(now)
                let courses = agenda.on(day)
                let due = deadlines[day] ?? 0
                let exam = book.exams.contains { $0.shows(on: day, at: now) }
                Button {
                    onSelect(day)
                } label: {
                    VStack(spacing: 6) {
                        Text(today ? "今" : Campus.weekdays[Campus.weekday(day) - 1])
                            .font(.caption.weight(.medium))
                            .foregroundStyle(active ? Color.white.opacity(0.9) : today ? .brand : .secondary)
                        Text(String(Campus.calendar.component(.day, from: day)))
                            .font(.system(.headline, design: .rounded)).monospacedDigit()
                            .foregroundStyle(active ? .white : today ? Color.brand : Color.primary)
                        HStack(spacing: 3) {
                            if exam {
                                Rectangle().fill(active ? .white : Color.orange).frame(width: 5, height: 5).rotationEffect(
                                    .degrees(45))
                            }
                            if due > 0 { Capsule().fill(active ? .white : Color.teal).frame(width: 8, height: 4) }
                            ForEach(courses.prefix(3)) { item in
                                let done = item.phase(at: now) == .finished
                                Circle().fill(
                                    active
                                        ? Color.white.opacity(done ? 0.45 : 0.9)
                                        : done ? Color.gray : Color(rgb: item.color)
                                ).frame(
                                    width: 4, height: 4)
                            }
                        }.frame(height: 4)
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 68)
                    .background(active ? Color.inkBlue : .clear, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(ScheduleTapStyle(shape: .rect))
                .accessibilityLabel(
                    "\(Campus.short(day))，\(Campus.weekdayText(day))，\(courses.count) 次课" + (due > 0 ? "，\(due) 项待办" : "")
                        + (exam ? "，有考试" : "")
                )
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}
