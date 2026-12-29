import SwiftUI

struct CourseEditor: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let value: Course?
    let agenda: Agenda
    var saved: (() -> Void)?
    var suggestion: Course?
    @FocusState private var editingRoom: Bool
    @State private var name = ""
    @State private var teacher = ""
    @State private var room = ""
    @State private var remark = ""
    @State private var day = 1
    @State private var units = 1...2
    @State private var start = Campus.at(500, on: .now)
    @State private var end = Campus.at(585, on: .now)
    @State private var weeks = Set<Int>()
    @State private var conflict = ""
    @State private var pending: Course?
    @State private var initialized = false

    // 移动教务的作息只用于新建时预填，手动修改后以用户输入的时间为准。
    private static let periods = MobileRecords.periods

    var body: some View {
        Form {
            Section("课程") {
                TextField("课程名称", text: $name).autocorrectionDisabled()
                    .submitLabel(.next).onSubmit { editingRoom = true }
                    .accessibilityIdentifier("course.name")
                TextField("教室或地点", text: $room).autocorrectionDisabled()
                    .focused($editingRoom).submitLabel(.done).onSubmit { editingRoom = false }
                    .accessibilityIdentifier("course.room")
                TextField("授课教师", text: $teacher)
                TextField("排课备注", text: $remark, axis: .vertical).lineLimit(1...4)
            }
            Section {
                Picker("星期", selection: $day) {
                    ForEach(1...7, id: \.self) { Text("周" + Campus.weekdays[$0 - 1]).tag($0) }
                }.pickerStyle(.menu)
                HStack {
                    Picker(
                        "从",
                        selection: Binding(get: { units.lowerBound }, set: { updateUnits($0, max($0, units.upperBound)) })
                    ) {
                        ForEach(1...13, id: \.self) { Text("第 \($0) 节").tag($0) }
                    }
                    Picker("到", selection: Binding(get: { units.upperBound }, set: { updateUnits(units.lowerBound, $0) })) {
                        ForEach(units.lowerBound...13, id: \.self) { Text("第 \($0) 节").tag($0) }
                    }
                }.pickerStyle(.menu)
                DatePicker("上课", selection: $start, displayedComponents: .hourAndMinute)
                DatePicker("下课", selection: $end, displayedComponents: .hourAndMinute)
                if Campus.minute(start) >= Campus.minute(end) {
                    NoteBox(message: "下课时间应晚于上课时间。", color: .orange)
                }
            } header: {
                Text("时间")
            } footer: {
                Text("节次会填入参考时间，请按实际作息核对。")
            }
            Section {
                HStack {
                    Button("全选") { weeks = Set(1...agenda.term.weeks) }
                    Spacer()
                    Button("单周") { weeks = Set((1...agenda.term.weeks).filter { $0 % 2 == 1 }) }
                    Spacer()
                    Button("双周") { weeks = Set((1...agenda.term.weeks).filter { $0 % 2 == 0 }) }
                    Spacer()
                    Button("清空") { weeks = [] }
                }.buttonStyle(.borderless)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 8)], spacing: 9) {
                    ForEach(1...agenda.term.weeks, id: \.self) { week in
                        Button {
                            if weeks.contains(week) { weeks.remove(week) } else { weeks.insert(week) }
                        } label: {
                            Text(String(week)).font(.body.monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .foregroundStyle(weeks.contains(week) ? Color.white : .primary)
                                .background(
                                    weeks.contains(week) ? Color.inkBlue : .secondary.opacity(0.09),
                                    in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityLabel("第 \(week) 周")
                            .accessibilityAddTraits(weeks.contains(week) ? .isSelected : [])
                    }
                }
            } header: {
                Text("上课周次 · 已选 \(weeks.count) 周")
            } footer: {
                Text("自建课程保留在本机，不会改动教务系统。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(value == nil ? "添加课程" : "编辑课程").compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { submit() }.accessibilityIdentifier("course.save")
                    .disabled(name.trimmed.isEmpty || weeks.isEmpty || Campus.minute(start) >= Campus.minute(end))
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            let value = value ?? suggestion
            day = value?.weekday ?? Campus.weekday(model.selectedDay)
            name = value?.name ?? ""
            teacher = value?.teachers ?? ""
            room = value?.location ?? ""
            remark = value?.remark ?? ""
            if let value {
                units = value.startUnit...value.endUnit
                start = Campus.at(value.startMinute ?? 500, on: .now)
                end = Campus.at(value.endMinute ?? 585, on: .now)
                weeks = Set(value.weeks)
            } else {
                weeks = [min(agenda.term.weeks, max(1, agenda.term.week(model.selectedDay)))]
            }
        }
        .confirmationDialog(
            "与 \(conflict) 时间冲突",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending
        ) { item in
            Button("仍然保存") { save(item) }
            Button("取消", role: .cancel) {}
        }
    }

    private func updateUnits(_ first: Int, _ last: Int) {
        units = first...last
        start = Campus.at(Self.periods[first - 1].0, on: .now)
        end = Campus.at(Self.periods[last - 1].1, on: .now)
    }

    private func submit() {
        let course = Course(
            id: value?.id ?? UUID(), name: name.trimmed, teachers: teacher.trimmed, room: room.trimmed,
            weekday: day, weeks: weeks.sorted(), startUnit: units.lowerBound, endUnit: units.upperBound,
            startMinute: Campus.minute(start), endMinute: Campus.minute(end), code: value?.code ?? suggestion?.code ?? "",
            credits: value?.credits ?? suggestion?.credits ?? "", remark: remark.trimmed, custom: true)
        let conflicts = weeks.flatMap { week in
            let date = Campus.adding(day - 1, to: agenda.term.monday(week))
            return agenda.conflicts(with: Meeting(course: course, day: date, color: 0))
        }
        let examConflicts = weeks.flatMap { week -> [String] in
            let date = Campus.adding(day - 1, to: agenda.term.monday(week))
            let from = Campus.at(Campus.minute(start), on: date), to = Campus.at(Campus.minute(end), on: date)
            return (model.notebook?.exams ?? []).filter { $0.start < to && from < $0.end }.map { "考试 · " + $0.name }
        }
        let names = Set(conflicts.map(\.course.name) + examConflicts)
        if names.isEmpty { save(course) } else { conflict = names.sorted().joined(separator: "、"); pending = course }
    }

    private func save(_ course: Course) {
        if model.change({ book in
            book.current.additions.removeAll { $0.id == course.id }
            book.current.additions.append(course)
            book.refreshTaskCourses(in: book.selectedID)
        }) {
            let selected = agenda.term.week(model.selectedDay)
            let week = weeks.contains(selected) ? selected : weeks.min() ?? 1
            model.selectedDay = Campus.adding(day - 1, to: agenda.term.monday(week))
            dismiss()
            saved?()
        }
    }
}
