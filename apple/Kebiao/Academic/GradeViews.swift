import Charts
import SwiftUI
import UniformTypeIdentifiers

struct GradesView: View {
    @Environment(AppModel.self) private var model
    @State private var semester: Int
    @State private var visible: Bool
    @State private var query = ""
    @State private var exporting = false
    @State private var exportFile = ExportFile(data: Data())
    @State private var error = ""

    init(book: Notebook) {
        _semester = State(initialValue: book.selectedID)
        _visible = State(initialValue: !book.preferences.redactScores)
    }

    var body: some View {
        AcademicList(request: .grades(semester)) { data in
            let all = data["grades"].list.filter { $0["semester_id"].int == nil || $0["semester_id"].int == semester }
            let stats = AcademicParser.gradeStats(all)
            let shown = all.filter {
                $0.contains(query, keys: ["course_name", "course_code", "lesson_code", "course_property"])
            }
            Section {
                if let options = model.notebook?.semesters, options.count > 1 {
                    Picker("学期", selection: $semester) {
                        ForEach(options) { term in Text(term.name).tag(term.id) }
                    }
                }
                HStack(spacing: 12) {
                    Metric(title: "加权绩点", value: visible ? stats["weighted_grade_point"].text : "•••", color: .brand)
                    Metric(title: "通过学分", value: visible ? stats["passed_credits"].text : "•••")
                    Metric(title: "已出成绩", value: "\(stats["published"].text)/\(all.count)")
                }.padding(.vertical, 10)
                if model.web != nil || model.kind == .school {
                    NavigationLink {
                        GradeTrend()
                    } label: {
                        Label(visible ? "学期趋势" : "显示成绩后查看学期趋势", systemImage: "chart.xyaxis.line")
                    }.disabled(!visible)
                }
            } footer: {
                Text("绩点按已发布且有绩点的课程学分加权，仅供参考。")
            }
            Section("课程成绩") {
                RecordRows(shown, empty: query.isEmpty ? "本学期暂无成绩" : "未找到相关课程") { row in
                    NavigationLink {
                        GradeDetail(row: row, visible: $visible)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row["course_name"].text).font(.headline)
                                let credits = row["credits"].text
                                Text(
                                    [
                                        row["course_property"].text, credits.isEmpty ? "" : credits + " 学分",
                                        row["course_code"].text,
                                    ].joinedNonempty()
                                )
                                .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if row["published"].yes {
                                Text(visible ? row["grade"].text.or("已发布") : "•••")
                                    .font(.system(.title3, design: .rounded, weight: .semibold))
                                    .foregroundStyle(!visible ? Color.secondary : row["passed"].yes ? .green : .red)
                            } else {
                                Text("待发布").font(.callout).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 5)
                    }
                }
            }
            Section {
                Button("导出本学期成绩 CSV", systemImage: "square.and.arrow.up") {
                    exportFile = ExportFile(data: ScheduleExport.grades(all))
                    exporting = true
                }.disabled(all.isEmpty)
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            } footer: {
                Text("导出的文件包含分数，请妥善保管。")
            }
        }
        .searchable(text: $query, prompt: "课程名称或代码")
        .navigationTitle("成绩中心").compactTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(visible ? "隐藏成绩" : "显示成绩", systemImage: visible ? "eye.slash" : "eye") { visible.toggle() }
            }
        }
        .fileExporter(
            isPresented: $exporting, document: exportFile,
            contentType: .commaSeparatedText, defaultFilename: "南财成绩-\(semester).csv"
        ) { result in
            if case .failure(let problem) = result { error = problem.localizedDescription }
        }
        .privacySensitive()
    }
}

private struct GradeDetail: View {
    let row: JSON
    @Binding var visible: Bool
    var body: some View {
        List {
            Section {
                FieldList(pairs: [
                    ("课程", row["course_name"].text), ("代码", row["course_code"].text), ("学期", row["semester_name"].text),
                    ("教学班号", row["lesson_code"].text), ("课程性质", row["course_property"].text),
                    ("学分", row["credits"].text),
                    ("总评", row["published"].yes ? (visible ? row["grade"].text.or("已发布") : "•••") : "待发布"),
                    ("绩点", visible && row["published"].yes ? row["grade_point"].text : ""),
                    ("修读状态", visible && row["published"].yes ? (row["passed"].yes ? "通过" : "未通过") : ""),
                ])
            }
            if visible, row["process_available"].yes, let lesson = row["process_lesson_id"].int,
                let type = row["process_grade_type_id"].int
            {
                NavigationLink("过程性成绩") {
                    AcademicList(request: .process(lesson, type)) { data in
                        let names = data["titles"].strings
                        RecordRows(data["rows"].list, empty: "学校未发布成绩明细") { item in
                            Section { FieldList(pairs: Array(zip(names, item.list.map(\.text)))) }
                        }
                    }
                    .navigationTitle("过程性成绩").compactTitle()
                }
            }
        }.navigationTitle("成绩明细").compactTitle().privacySensitive()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(visible ? "隐藏成绩" : "显示成绩", systemImage: visible ? "eye.slash" : "eye") { visible.toggle() }
                }
            }
    }
}

private struct GradeTrend: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.web != nil {
                AcademicList(request: .trend) { data in content(data["trend"].list) }
            } else {
                let rows = (model.notebook?.semesters ?? []).compactMap { term -> JSON? in
                    guard let grades = model.cached(.grades(term.id))?.value["grades"].list else { return nil }
                    var summary = AcademicParser.gradeStats(grades).fields
                    summary["semester_name"] = .string(term.name)
                    return .object(summary)
                }
                List { Section("已在本机查询过的学期") { content(rows) } }
            }
        }.navigationTitle("学期趋势").compactTitle().privacySensitive()
    }

    @ViewBuilder private func content(_ values: [JSON]) -> some View {
        let sorted = values.filter { $0["weighted_grade_point"].double != nil }
            .sorted { $0["semester_name"].text < $1["semester_name"].text }
        if !sorted.isEmpty {
            Chart {
                ForEach(Array(sorted.enumerated()), id: \.offset) { _, row in
                    let x = row["semester_name"].text
                    let y = row["weighted_grade_point"].double ?? 0
                    LineMark(x: .value("学期", x), y: .value("绩点", y))
                        .symbol(.circle).foregroundStyle(Color.inkBlue)
                }
            }.frame(height: 210).padding(.vertical)
        }
        RecordRows(sorted.reversed(), empty: "尚无学期绩点") { row in
            LabeledContent(row["semester_name"].text, value: row["weighted_grade_point"].text)
        }
    }
}

struct ProgramView: View {
    @State private var filter = ""
    @State private var query = ""
    @Environment(AppModel.self) private var model

    private let labels = ["PASSED": "已完成", "TAKING": "在修", "UNREPAIRED": "未修", "FAILED": "未通过"]

    var body: some View {
        AcademicList(request: .program) { data in
            let total = Graduation(data)
            Section {
                HStack {
                    Metric(title: "通过学分", value: total.earned.display, color: .green)
                    Metric(title: "在修学分", value: total.taking.display, color: .brand)
                    if let required = total.required {
                        Metric(title: total.estimate ? "估算总学分" : "要求学分", value: required.display)
                    }
                }.padding(.vertical, 8)
                if let required = total.required {
                    ProgressView(value: min(1, total.earned / required)).tint(.green)
                    Text("尚差 \(max(0, required - total.earned).display) 学分" + (total.estimate ? "（估算）" : ""))
                        .font(.subheadline)
                }
                Picker("状态", selection: $filter) {
                    Text("全部").tag("")
                    ForEach(["PASSED", "TAKING", "UNREPAIRED", "FAILED"], id: \.self) { Text(labels[$0] ?? $0).tag($0) }
                }.pickerStyle(.menu)
            } footer: {
                Text("修读状态以教务结果为准。学分汇总不代表毕业审核结论。")
            }

            RecordRows(data["modules"].list, empty: "尚无培养方案") { module in
                let courses = module["courses"].list.filter { course in
                    let status = course.pick("final_result", "result", "system_result")
                    return (filter.isEmpty || status == filter)
                        && (module["name"].text.localizedCaseInsensitiveContains(query)
                            || course.contains(query, keys: ["name", "code"]))
                }
                if !courses.isEmpty {
                    Section {
                        DisclosureGroup(module["name"].text.or("其他课程") + " · \(courses.count) 门") {
                            RecordRows(courses) { row in
                                let status = row.pick("final_result", "result", "system_result")
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(row["name"].text).font(.body.weight(.medium))
                                        Text(
                                            [
                                                row["code"].text, row["credits"].text.or("—") + " 学分",
                                                model.prefs.redactScores ? "" : row["grade"].text,
                                            ].joinedNonempty()
                                        )
                                        .font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(labels[status] ?? "待确认").font(.callout.weight(.medium))
                                        .foregroundStyle(
                                            status == "PASSED"
                                                ? Color.green
                                                : status == "TAKING" ? .brand : status == "FAILED" ? .orange : .secondary)
                                }
                            }
                        }
                    }
                }
            }
        }.searchable(text: $query, prompt: "课程、代码或模块").navigationTitle("毕业进度").compactTitle()
    }
}
