import Charts
import SwiftUI
import UniformTypeIdentifiers

struct GradesView: View {
    @Environment(AppModel.self) private var model
    @State private var semester: Int
    @State private var visible: Bool
    @State private var query = ""
    @State private var filter: GradeScope = .all
    @State private var sort: GradeOrder = .original
    @State private var exporting = false
    @State private var exportFile = ExportFile(data: Data())
    @State private var error = ""

    init(book: Notebook) {
        _semester = State(initialValue: book.selectedID)
        _visible = State(initialValue: !book.preferences.redactScores)
    }

    var body: some View {
        AcademicList(
            request: .grades(semester),
            controls: {
                if let options = model.notebook?.semesters, options.count > 1 {
                    Section {
                        Picker("学期", selection: $semester) {
                            ForEach(options) { term in Text(term.name).tag(term.id) }
                        }
                    }
                }
            }
        ) { data in
            let sheet = GradeSheet(data, semester: semester, query: query, scope: filter, order: sort, revealed: visible)
            let all = sheet.all
            let stats = sheet.stats
            Section {
                HStack(spacing: 12) {
                    Metric(
                        title: "加权绩点", value: visible ? stats["weighted_grade_point"].text.or("—") : "•••", color: .brand)
                    Metric(title: "通过学分", value: visible ? stats["passed_credits"].text : "•••")
                    Metric(title: "已出成绩", value: "\(stats["published"].text)/\(all.count)")
                }.padding(.vertical, 10)
                if visible {
                    LabeledContent("通过 / 未通过", value: stats["passed_count"].text + " / " + stats["failed_count"].text)
                }
                if !all.isEmpty || model.web != nil || model.kind == .school {
                    NavigationLink {
                        GradeTrend(semester: $semester, visible: $visible)
                    } label: {
                        Label(visible ? "学期趋势" : "显示成绩后查看学期趋势", systemImage: "chart.xyaxis.line")
                    }
                }
            } footer: {
                Text("绩点按已发布且有绩点的课程学分加权，仅供参考。")
            }
            Section("课程成绩") {
                if !all.isEmpty {
                    Picker("范围 · \(sheet.shown.count) 门", selection: $filter) {
                        ForEach(GradeScope.allCases.filter { visible || $0 != .failed }, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    Picker("排序", selection: $sort) {
                        ForEach(GradeOrder.allCases.filter { visible || ($0 != .points && $0 != .score) }, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                }
                RecordRows(sheet.shown, empty: all.isEmpty ? "本学期暂无成绩" : "未找到符合条件的课程") { row in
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
                                    .foregroundStyle(
                                        !visible || row["passed"] == .null
                                            ? Color.secondary : row["passed"].yes ? .green : .red)
                            } else {
                                Text("待发布").font(.callout).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 5)
                    }
                }
            }
            Section {
                Button("导出本学期成绩 CSV", systemImage: "square.and.arrow.up") {
                    error = ""
                    exportFile = ExportFile(data: ScheduleExport.grades(all))
                    exporting = true
                }.disabled(all.isEmpty || !visible)
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            } footer: {
                Text(visible ? "导出本学期所有课程，仅含已发布的分数和绩点。文件含隐私信息，请妥善保管。" : "显示成绩后可以导出本学期成绩。")
            }
        }
        .searchable(text: $query, prompt: "课程名称或代码")
        .navigationTitle("成绩中心").compactTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(visible ? "隐藏成绩" : "显示成绩", systemImage: visible ? "eye.slash" : "eye") { visible.toggle() }
            }
        }
        .onChange(of: visible) { _, show in
            if !show { filter = .all; sort = .original; exportFile = ExportFile(data: Data()) }
        }
        .fileExporter(
            isPresented: $exporting, document: exportFile,
            contentType: .commaSeparatedText, defaultFilename: "南财成绩-\(semester).csv"
        ) { result in
            exportFile = ExportFile(data: Data())
            if case .failure(let problem) = result { error = problem.localizedDescription }
        }
        .modifier(ScorePrivacy(visible: $visible))
    }
}

private struct ScorePrivacy: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Binding var visible: Bool
    var requireVisible = false

    func body(content: Content) -> some View {
        Group {
            if requireVisible && !visible {
                Button {
                    visible = true
                } label: {
                    VStack(spacing: 16) {
                        Image(systemName: "eye.slash").font(.largeTitle).foregroundStyle(.secondary)
                        Text("成绩已隐藏").font(.title3.weight(.semibold))
                        Text("显示成绩").font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 24).padding(.vertical, 13)
                            .background(Color.inkBlue, in: Capsule())
                    }.padding().contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("成绩已隐藏，显示成绩")
                .accessibilityIdentifier("grade.resume")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: phase) { _, state in
            if state == .background && model.prefs.redactScores { visible = false }
        }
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
                    ("英文名", row["course_name_en"].text), ("教学班", row["lesson_name"].text), ("类型", row["course_type"].text),
                    ("辅修课程", [row["minor_course_code"].text, row["minor_course_name"].text].joinedNonempty()),
                    ("学分", row["credits"].text),
                    ("总评", row["published"].yes ? (visible ? row["grade"].text.or("已发布") : "•••") : "待发布"),
                    ("绩点", visible && row["published"].yes ? row["grade_point"].text : ""),
                    (
                        "修读状态",
                        visible && row["published"].yes && row["passed"] != .null ? (row["passed"].yes ? "通过" : "未通过") : ""
                    ),
                ])
            }
            if row["process_available"].yes, let lesson = row["process_lesson_id"].int,
                let type = row["process_grade_type_id"].int
            {
                NavigationLink("过程性成绩") {
                    AcademicList(request: .process(lesson, type)) { data in
                        if visible {
                            if !data["lesson"].text.isEmpty { Text(data["lesson"].text).font(.headline) }
                            RecordRows(data["rows"].list, empty: "学校未发布成绩明细") { item in
                                Section { FieldList(pairs: GradeSheet.processFields(row: item, titles: data["titles"])) }
                            }
                        }
                    }
                    .modifier(ScorePrivacy(visible: $visible, requireVisible: true))
                    .navigationTitle("过程性成绩").compactTitle()
                }
            }
        }.navigationTitle("成绩明细").compactTitle().modifier(ScorePrivacy(visible: $visible))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(visible ? "隐藏成绩" : "显示成绩", systemImage: visible ? "eye.slash" : "eye") { visible.toggle() }
                }
            }
    }
}

private struct GradeTrend: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var semester: Int
    @Binding var visible: Bool
    @State private var job: Task<Void, Never>?
    @State private var progress = 0
    @State private var total = 0
    @State private var errors: [String] = []
    @State private var confirmAll = false

    private var cachedRows: [JSON] {
        (model.notebook?.semesters ?? []).compactMap { term in
            guard let entry = model.cached(.grades(term.id)) else { return nil }
            let grades = GradeSheet(entry.value, semester: term.id)
            var summary = grades.stats.fields
            summary["semester_name"] = .string(term.name)
            summary["semester_id"] = .int(term.id)
            summary["count"] = .int(grades.all.count)
            summary["source"] = .string(Campus.stamp(entry.sourceDate) + (entry.stale ? " · 旧记录" : ""))
            return .object(summary)
        }
    }

    var body: some View {
        Group {
            if model.web != nil {
                AcademicList(request: .trend) { data in if visible { content(data["trend"].list) } }
            } else {
                List {
                    if visible && model.kind == .school {
                        let terms = model.notebook?.gradeHistory ?? []
                        let missing = terms.filter { model.cached(.grades($0.id)) == nil }
                        Section {
                            if job != nil {
                                ProgressView(
                                    "已查询 \(progress) / \(total) 个学期", value: Double(progress), total: Double(max(1, total)))
                                Button("停止查询", role: .cancel) { job?.cancel() }
                            } else {
                                if !missing.isEmpty {
                                    Button("补查未查询的 \(missing.count) 个学期", systemImage: "arrow.down.circle") {
                                        update(missing)
                                    }
                                }
                                Button("重新查询近期学期", systemImage: "arrow.clockwise") { confirmAll = true }.disabled(
                                    terms.isEmpty
                                )
                                .confirmationDialog(
                                    "逐一查询 \(terms.count) 个学期？", isPresented: $confirmAll, titleVisibility: .visible
                                ) {
                                    Button("查询成绩") { update(terms) }
                                }
                            }
                            ForEach(errors.indices, id: \.self) {
                                Text(errors[$0]).font(.footnote).foregroundStyle(.orange)
                            }
                        } footer: {
                            Text("趋势基于本机记录。一次最多查询最近 12 个学期，离开此页会停止，请勿频繁刷新。")
                        }
                    }
                    if visible { content(cachedRows) }
                }
            }
        }.modifier(ScorePrivacy(visible: $visible, requireVisible: true))
            .navigationTitle("学期趋势").compactTitle()
            .onChange(of: visible) { _, show in if !show { job?.cancel() } }
            .onDisappear { job?.cancel() }
    }

    private func update(_ terms: [Semester]) {
        guard !terms.isEmpty, job == nil, let id = model.notebook?.id else { return }
        total = terms.count
        progress = 0
        errors = []
        job = Task {
            defer { job = nil }
            for term in terms {
                guard !Task.isCancelled, model.notebook?.id == id else { break }
                do {
                    if progress > 0 { try await Task.sleep(for: .milliseconds(850)) }
                    guard model.notebook?.id == id else { break }
                    _ = try await model.academic(.grades(term.id), force: true)
                    progress += 1
                } catch {
                    if Task.isCancelled || error is CancellationError { break }
                    errors.append(term.name + " · " + error.localizedDescription)
                    progress += 1
                    if let failure = error as? CampusError {
                        if failure.requiresLogin { break }
                        if case .responseCode(let code) = failure, code == 429 || code >= 500 { break }
                        if case .server(let status, _) = failure, status == 429 || status == 403 || status >= 500 { break }
                    }
                    if error is URLError || errors.count >= 2 { break }
                }
            }
        }
    }

    @ViewBuilder private func content(_ values: [JSON]) -> some View {
        let ordered = values.sorted {
            $0["semester_name"].text.localizedStandardCompare($1["semester_name"].text) == .orderedAscending
        }
        let points = ordered.filter { $0["weighted_grade_point"].academicNumber != nil }
        if points.count > 1 {
            Section("加权绩点") {
                Chart {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, row in
                        let x = row["semester_name"].text
                        let y = row["weighted_grade_point"].double ?? 0
                        LineMark(x: .value("学期", x), y: .value("绩点", y))
                            .symbol(.circle).foregroundStyle(Color.inkBlue)
                    }
                }.frame(height: 200).padding(.vertical)
            }
        }
        Section {
            RecordRows(Array(ordered.reversed()), empty: "尚无学期记录") { row in
                let id = row["semester_id"].int
                let opens = model.notebook?.semesters.contains(where: { $0.id == id }) == true
                Button {
                    if let id, opens { semester = id; dismiss() }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row["semester_name"].text).font(.headline)
                            Spacer()
                            Text(row["weighted_grade_point"].text.or("暂无绩点")).monospacedDigit().foregroundStyle(Color.brand)
                            if opens { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(
                            "已发布 \(row["published"].text.or("—")) 门 · 通过 \(row["passed_credits"].text.or("—")) 学分 · 未通过 \(row["failed_count"].text.or("—")) 门"
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                        if !row["source"].text.isEmpty {
                            Text("更新于 " + row["source"].text).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 3).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!opens)
            }
        } header: {
            Text("各学期成绩")
        } footer: {
            Text("点按带箭头的学期查看成绩。学期绩点依据已发布且有绩点的课程按学分加权，最终结果以学校为准。")
        }
    }
}
