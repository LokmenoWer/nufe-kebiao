import SwiftUI
import UniformTypeIdentifiers

struct CalendarExportView: View {
    @Environment(AppModel.self) private var model
    private enum Scope: String, CaseIterable { case term = "整个学期", upcoming = "未结束的安排", week = "选中周", custom = "自选日期" }
    @State private var scope: Scope = .term
    @State private var options = CalendarExportOptions()
    @State private var start = Campus.day(.now)
    @State private var end = Campus.day(.now)
    @State private var alert = false
    @State private var minutes = 15
    @State private var file: ExportFile?
    @State private var exporting = false
    @State private var notice = ""
    @State private var issue = ""
    @State private var semesterID: Int?

    var body: some View {
        Group {
            if let book = model.notebook {
                TimelineView(.everyMinute) { context in
                    let plan = plan(book, now: context.date)
                    Form {
                        range(book.current)
                        fields(book)
                        summary(plan)
                    }.formStyle(.grouped)
                }.onChange(of: book.selectedID, initial: true) { _, id in
                    guard semesterID != id else { return }
                    semesterID = id
                    start = book.current.termBounds.lowerBound
                    end = book.current.termBounds.upperBound
                    if end < Campus.day(.now) { scope = .term }
                }
                .fileExporter(
                    isPresented: $exporting, document: file, contentType: .calendarEvent,
                    defaultFilename: "南财课表-" + Campus.ymd(book.current.termBounds.lowerBound) + ".ics"
                ) { result in
                    file = nil
                    switch result {
                    case .success: notice = "日历文件已保存。"
                    case .failure(let problem): issue = problem.localizedDescription
                    }
                }
            }
        }
        .navigationTitle("导出日历文件").compactTitle().privacySensitive()
    }

    private func plan(_ book: Notebook, now: Date) -> CalendarExport {
        var config = options
        config.upcomingOnly = scope == .upcoming
        switch scope {
        case .term: config.range = book.current.termBounds
        case .week:
            let monday = Campus.monday(model.selectedDay)
            config.range = monday...Campus.adding(6, to: monday)
        case .custom: config.range = min(start, end)...max(start, end)
        case .upcoming: config.range = nil
        }
        config.reminderMinutes = alert ? minutes : nil
        return CalendarExport(agenda: book.current.agenda, exams: book.exams, options: config, now: now)
    }

    private func range(_ entry: TermBook) -> some View {
        Section {
            LabeledContent("正在查看", value: entry.term.name)
            Picker("日期范围", selection: $scope) {
                ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
            }
            if scope == .custom {
                DatePicker("开始日期", selection: $start, displayedComponents: .date)
                    .onChange(of: start) { _, value in
                        start = Campus.day(value); end = max(end, start)
                    }
                DatePicker("结束日期", selection: $end, in: start..., displayedComponents: .date).onChange(of: end) {
                    _, value in end = Campus.day(value)
                }
            } else if scope == .week {
                let first = Campus.monday(model.selectedDay)
                Text(Campus.ymd(first) + " 至 " + Campus.ymd(Campus.adding(6, to: first)))
            } else if scope == .term {
                Text(Campus.ymd(entry.termBounds.lowerBound) + " 至 " + Campus.ymd(entry.termBounds.upperBound))
            }
        } footer: {
            Text(scope == .upcoming ? "包括当前所选课表未结束的课程和所有未结束的考试。" : "只导出范围内的课程和未结束的考试。日期和时间按北京时间确定。")
        }
    }

    private func fields(_ book: Notebook) -> some View {
        Group {
            Section {
                Toggle("导出课程", isOn: $options.classes).accessibilityIdentifier("ics.classes")
                if options.classes {
                    if !book.current.additions.isEmpty { Toggle("包含自建课程", isOn: $options.custom) }
                    Toggle("包含教师", isOn: $options.teachers)
                    Toggle("包含教务备注", isOn: $options.remarks)
                }
                Toggle("导出考试", isOn: $options.exams)
                if options.exams { Toggle("包含座位号", isOn: $options.seats) }
                Toggle("包含上课和考试地点", isOn: $options.locations)
            } header: {
                Text("文件内容")
            } footer: {
                Text("ICS 文件没有加密。文件不包含学号、姓名、个人笔记、待办或登录信息。")
            }
            Section {
                Toggle("在日历文件中加入提醒", isOn: $alert)
                if alert { Stepper("提前 \(minutes) 分钟", value: $minutes, in: 1...120) }
            } footer: {
                Text("仅为提醒时间尚未到达的日程添加提醒。导出的文件不会自动更新，如已连接系统日历，请避免重复导入。")
            }
        }
    }

    private func summary(_ plan: CalendarExport) -> some View {
        Section {
            LabeledContent("将导出", value: "\(plan.events.count - plan.exams) 次课 · \(plan.exams) 场考试")
            if plan.skipped > 0 { Text("\(plan.skipped) 次课缺少具体时间，未加入文件。").foregroundStyle(.orange) }
            if !plan.events.isEmpty {
                NavigationLink("预览日程") { CalendarExportPreview(plan: plan) }.accessibilityIdentifier("ics.preview")
            } else {
                Text("所选范围没有可导出的日程。").foregroundStyle(.secondary)
            }
            Button("存储为 ICS 文件", systemImage: "square.and.arrow.down") {
                notice = ""; issue = ""
                file = ExportFile(data: ScheduleExport.calendar(plan))
                exporting = true
            }.disabled(plan.events.isEmpty).accessibilityIdentifier("ics.save")
            if !notice.isEmpty { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green) }
            if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
        }
    }
}

private struct CalendarExportPreview: View {
    let plan: CalendarExport
    var body: some View {
        List(plan.events) { row in
            VStack(alignment: .leading, spacing: 6) {
                Text(row.title).font(.headline)
                Text(Campus.ymd(row.start) + " " + Campus.interval(row.start, row.end)).monospacedDigit()
                if !row.location.isEmpty { Label(row.location, systemImage: "mappin.and.ellipse") }
                if !row.note.isEmpty { Text(row.note).font(.callout).foregroundStyle(.secondary) }
                if let lead = row.alert {
                    Label("提前 \(lead) 分钟", systemImage: "bell").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
        }.navigationTitle("日程预览").compactTitle().privacySensitive()
    }
}
