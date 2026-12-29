import SwiftUI

struct ReferenceTable: View {
    @Environment(AppModel.self) private var model
    let request: AcademicRequest
    let name: String
    var initialDay: Date?
    @State private var compareRoom = false
    @State private var selected: Date = Campus.day(.now)
    @State private var meeting: Meeting?
    @State private var reference: ReferenceSchedule?
    @State private var error = ""

    var body: some View {
        AcademicList(request: request, onValue: parse) { data in
            if let reference {
                let agenda = reference.agenda
                let term = agenda.term
                let week = term.week(selected)
                Section {
                    HStack {
                        Button("上一周", systemImage: "chevron.left") { selected = Campus.adding(-7, to: selected) }
                            .disabled(week <= 1).labelStyle(.iconOnly)
                        Spacer()
                        Menu {
                            ForEach(1...term.weeks, id: \.self) { n in
                                Button("第 \(n) 周 · \(Campus.short(term.monday(n)))") { selected = term.monday(n) }
                            }
                        } label: {
                            Text("第 \(week) 周 · \(Campus.short(term.monday(week)))").font(.headline)
                        }
                        Spacer()
                        Button("下一周", systemImage: "chevron.right") { selected = Campus.adding(7, to: selected) }
                            .disabled(week >= term.weeks).labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).padding(.vertical, 5)
                    if reference.partial {
                        NoteBox(message: "部分课程没有完整的排课信息，请核对下方课程原文。", symbol: "exclamationmark.circle", color: .orange)
                    }
                    if agenda.week(of: selected).isEmpty {
                        Text("本周暂未查到排课。").foregroundStyle(.secondary)
                    } else {
                        WeekGrid(
                            agenda: agenda, selected: selected, now: .now, hideWeekend: false, rowHeight: 54,
                            dayAction: { selected = $0 }, open: { meeting = $0 }, readOnly: true
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 2, bottom: 10, trailing: 2))
                    }
                }
                let isClass: Bool = {
                    if case .classTable = request { return true }; return false
                }()
                let compare = isClass || compareRoom
                if !reference.partial, !agenda.meetings.isEmpty {
                    let slots = CampusPeriod.list(options: model.cached(.roomOptions)?.value, courses: term.courses)
                    Section {
                        if !isClass { Toggle("同时避开我的课程和考试", isOn: $compareRoom) }
                        ForEach(Campus.days(of: selected), id: \.self) { date in
                            let free =
                                compare && model.agenda == nil
                                ? nil
                                : reference.unoccupied(
                                    date, comparing: compare ? model.agenda : nil,
                                    exams: compare ? (model.notebook?.exams ?? []) : [], periods: slots)
                            let label = free.map { $0.isEmpty ? "无" : "第 " + Course.weekText($0) + " 节" }
                            LabeledContent(Campus.weekdayText(date) + " " + Campus.short(date), value: label ?? "时间不明")
                        }
                    } header: {
                        Text(compare ? "与我的课表共同空闲" : "未排课的节次")
                    } footer: {
                        Text(
                            "按第 \(Course.weekText(slots.map(\.id))) 节计算。"
                                + (compare ? "已排除个人课表中的课程、手动安排和考试。" : "仅反映已知排课，不代表教室开放。")
                                + (slots.contains(where: \.estimated) ? "部分节次按常规作息估算。" : ""))
                    }
                }
            } else if !error.isEmpty {
                NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange)
            }
            if !data["lessons"].list.isEmpty {
                Section("课程原文") {
                    RecordRows(data["lessons"].list) { LessonRecord(row: $0) }
                }
            }
        }
        .navigationTitle(name).compactTitle()
        .sheet(item: $meeting) { item in
            NavigationStack { PublicCourse(meeting: item).toolbar { CloseSheet() } }.modalSize()
        }
    }

    private func parse(_ data: JSON) {
        guard let term = model.notebook?.current.term else { return }
        do {
            let result = try ReferenceSchedule(data, base: term)
            if reference == nil {
                if let initialDay, term.closestDay(to: initialDay) == Campus.day(initialDay) {
                    selected = initialDay
                } else {
                    selected = Campus.adding(Campus.weekday(.now) - 1, to: term.monday(result.initialWeek))
                }
            } else {
                selected = result.agenda.term.closestDay(to: selected)
            }
            reference = result
            error = ""
        } catch {
            reference = nil
            self.error = error.localizedDescription
        }
    }
}

struct PublicCourse: View {
    let meeting: Meeting
    var body: some View {
        let c = meeting.course
        List {
            Section {
                Text(c.name).font(.title2.bold()).textSelection(.enabled)
                FieldList(pairs: [
                    ("日期", Campus.ymd(meeting.day) + " " + Campus.weekdayText(meeting.day)),
                    ("时间", [c.units, c.clock].joinedNonempty()), ("教学周", Course.weekText(c.weeks)),
                    ("地点", c.location), ("教师", c.teachers), ("课号", c.code), ("备注", c.remark),
                ])
            }
        }.navigationTitle("排课信息").compactTitle()
    }
}
