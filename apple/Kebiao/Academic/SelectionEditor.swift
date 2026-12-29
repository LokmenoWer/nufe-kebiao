import SwiftUI

struct SelectionEditor: View {
    @Environment(AppModel.self) private var model
    let turn: JSON
    let previous: JSON?
    let student: Int
    let id: Int
    let previewOnly: Bool
    @State private var stale = false
    @State private var milestone: SelectionMilestone?
    @State private var draft = SelectionDraft()
    @State private var query = ""
    @State private var available = false
    @State private var scope = ""
    @State private var confirm = false
    @State private var working = false
    @State private var receipt: JSON?
    @State private var issue = ""
    @State private var counted: [Int: Int] = [:]
    @State private var countTime: Date?
    @State private var countError = ""
    @State private var counting = false
    @State private var liveTurn: JSON?
    @State private var needsCheck = false
    @State private var countRevision = UUID()
    var onSaved: ((JSON) -> Void)?

    init(turn: JSON, previous: JSON?, student: Int, id: Int, previewOnly: Bool = false, onSaved: ((JSON) -> Void)? = nil) {
        self.turn = turn
        self.previous = previous
        self.student = student
        self.id = id
        self.previewOnly = previewOnly
        self.onSaved = onSaved
        _draft = State(initialValue: SelectionDraft(previous: previous))
    }

    private func published(_ row: JSON) -> JSON {
        guard countTime != nil, let id = row["id"].int else { return row }
        var fields = row.fields
        fields["selected_count"] = counted[id].map(JSON.int) ?? .null
        return .object(fields)
    }

    private func received(_ data: JSON) {
        countRevision = UUID()
        counting = false
        countTime = nil
        counted = [:]
        countError = ""
        stale = data["stale"].yes
        if stale || previewOnly {
            liveTurn = nil
            confirm = false
            return
        }
        if data["turn"]["id"].int == id, data["turn"]["student_id"].int == student {
            liveTurn = data["turn"]
        }
        draft.reconcile(data["lessons"].list, scope: scope)
    }

    private var locked: Bool {
        previewOnly || stale || model.web == nil || (liveTurn ?? turn)["virtual_wallet"].yes || previous?.planLocked == true
            || previous?.matchesTurn(turn) == false || receipt != nil
    }
    var body: some View {
        AcademicList(
            request: .catalog(student, id, scope), onValue: received,
            controls: {
                if !scope.isEmpty {
                    Button("回到推荐范围", systemImage: "arrow.uturn.backward") { scope = "" }.disabled(working)
                }
            }
        ) { data in
            let turn = data["turn"]["id"].int == id ? data["turn"] : self.turn
            Section {
                Text(turn["name"].text).font(.headline)
                if !data["semester_name"].text.isEmpty {
                    Text(data["semester_name"].text).font(.subheadline).foregroundStyle(.secondary)
                }
                if !data["selected_lesson_ids"].list.isEmpty {
                    LabeledContent("本范围已选", value: "\(data["selected_lesson_ids"].list.count) 门")
                }
                if let start = turn["start_at"].date, let end = turn["end_at"].date {
                    Text(Campus.stamp(start) + " 至 " + Campus.stamp(end)).font(.footnote).foregroundStyle(.secondary)
                }
                if let count = turn["limit_count"].int, turn["limit_count_known"] != .bool(false) {
                    LabeledContent("批次限选", value: "\(count) 门")
                }
                ForEach(Array(turn["rules"].strings.enumerated()), id: \.offset) { _, rule in Text(rule).font(.subheadline)
                }
                if !data["stale"].yes && !previewOnly {
                    TimelineView(.everyMinute) { clock in
                        let milestones = SelectionWindow(turn).milestones(after: clock.date)
                        if !milestones.isEmpty {
                            HStack(spacing: 20) {
                                ForEach(milestones) { event in
                                    Button(event.opening ? "开选待办" : "截止待办", systemImage: "checklist") {
                                        milestone = event
                                    }
                                    .accessibilityIdentifier(event.opening ? "selection.begin" : "selection.deadline")
                                    .accessibilityValue(Campus.stamp(event.date))
                                }
                            }.buttonStyle(.borderless).font(.subheadline.weight(.medium)).frame(minHeight: 38)
                        }
                    }
                } else if previewOnly && !data["stale"].yes {
                    NoteBox(message: "批次列表仍是旧记录，请先返回更新批次。当前页面只供核对。", color: .orange)
                }
                if model.web == nil {
                    NoteBox(message: "直连可查课程与人数，请在学校系统提交。")
                }
                if let receipt {
                    Label("计划已保存 · " + receipt.planStatus, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    NavigationLink("查看我的计划") { PlansView() }
                } else if turn["virtual_wallet"].yes {
                    NoteBox(message: "本批次需使用积分竞价，请在学校选课系统操作。", symbol: "info.circle")
                } else if let previous {
                    let notice =
                        previous.planLocked
                        ? "此计划正在执行、已有结果或启用了特殊设置，请先在原服务核对。"
                        : "此批次已有计划。提交新志愿会替换原计划和执行记录。"
                    NoteBox(message: notice, symbol: "exclamationmark.triangle", color: .orange)
                    let rows = previous["lessons"].list.map { $0.pick("name", "code") }
                    Text([previous.planStatus, rows.joinedNonempty("、")].joinedNonempty()).font(.subheadline)
                }
            }
            if !locked {
                if data["stale"].yes {
                    NoteBox(message: "当前为旧记录，请刷新后再提交。", color: .orange)
                } else {
                    editor
                }
            }
            catalog(data)
        }
        .navigationTitle(model.web == nil ? "批次课程" : "选课志愿").compactTitle()
        .searchable(text: $query, prompt: "课程、教师、课号或时间")
        .sheet(item: $milestone) { item in
            NavigationStack {
                TaskEditor(
                    value: nil, suggestedTitle: item.title + " · " + item.name,
                    suggestedNote: "请在学校选课系统核对批次与选课结果。此待办不会执行选课。",
                    suggestedDue: item.date)
            }.modalSize()
        }
        .interactiveDismissDisabled(working)
        #if os(iOS)
        .navigationBarBackButtonHidden(working)
        #endif
        .onChange(of: scope) { _, _ in
            countRevision = UUID()
            counting = false
            countError = ""
            counted = [:]
            countTime = nil
        }
        .alert(
            previous == nil ? "将志愿提交给课表服务？" : "替换原计划和执行记录？",
            isPresented: $confirm
        ) {
            Button("确认提交计划", role: previous == nil ? nil : .destructive) { Task { await save() } }
            Button("返回检查", role: .cancel) {}.keyboardShortcut(.cancelAction)
        } message: {
            let names = draft.choices.enumerated().map { "\($0.offset + 1). " + $0.element.pick("name", "course_name") }
            Text(
                turn["name"].text + "\n" + names.joined(separator: "\n") + "\n" + draft.mode.detail
                    + " 服务会在开放期间代你提交，可能立即生效。")
        }
    }

    private var editor: some View {
        Section {
            Picker("执行方式", selection: $draft.mode) {
                ForEach(SelectionMode.allCases, id: \.rawValue) { option in Text(option.title).tag(option) }
            }
            Text(draft.mode.detail).font(.footnote).foregroundStyle(draft.mode == .race ? Color.orange : .secondary)
            ForEach(Array(draft.choices.enumerated()), id: \.offset) { index, row in
                HStack {
                    Text(String(index + 1)).font(.body.bold()).foregroundStyle(Color.brand).frame(minWidth: 18)
                    SelectionLabel(row: published(row))
                    Button("上移", systemImage: "arrow.up") { draft.move(index, by: -1) }.disabled(index == 0)
                    Button("下移", systemImage: "arrow.down") { draft.move(index, by: 1) }
                        .disabled(index + 1 == draft.choices.count)
                    Button("移除志愿", systemImage: "minus.circle", role: .destructive) { draft.toggle(row) }
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if let validation = draft.issue { Text(validation).font(.footnote).foregroundStyle(.secondary) }
            if !issue.isEmpty {
                NoteBox(message: issue, symbol: "exclamationmark.circle", color: .orange)
                NavigationLink("核对我的计划") { PlansView() }
            }
            if !draft.choices.isEmpty && !needsCheck {
                PrimaryAction(
                    title: previous == nil ? "检查并提交计划" : "检查并替换计划",
                    symbol: "checklist", busy: working
                ) { confirm = true }
                .disabled(draft.issue != nil).accessibilityIdentifier("selection.review")
            }
        } header: {
            Text("我的志愿 · \(draft.choices.count)/\(SelectionDraft.limit)")
        } footer: {
            Text("按优先顺序排列，未提交的志愿在退出本页时清除。")
        }
        .disabled(working)
    }

    @ViewBuilder
    private func catalog(_ data: JSON) -> some View {
        let readOnly = locked || data["stale"].yes
        let all = data["stale"].yes ? data["lessons"].list : data["lessons"].list.map(published)
        let rows = all.filter { row in
            let hasSpace = (row.remainingPlaces ?? 0) > 0
            let matches =
                row.contains(query, keys: ["name", "course_name", "code", "time", "campus"])
                || row["teachers"].strings.contains { $0.localizedCaseInsensitiveContains(query.trimmed) }
            return (!available || hasSpace)
                && matches
        }
        Section("课程 · \(rows.count)") {
            if !data["tabs"].list.isEmpty {
                Picker("范围", selection: Binding(get: { scope.or(data["active_scope"].text) }, set: { scope = $0 })) {
                    if data["active_scope"].text == "default" { Text("推荐范围").tag("default") }
                    ForEach(data["tabs"].list, id: \.scopeID) { tab in Text(tab["label"].text).tag(tab.scopeID) }
                }
            }
            Toggle("只看有余量", isOn: $available)
            if model.web != nil, !previewOnly, !data["stale"].yes, !all.isEmpty {
                Button {
                    Task { await counts(all) }
                } label: {
                    Label(counting ? "正在核对人数…" : "更新课程人数", systemImage: "person.2.badge.gearshape")
                }.disabled(counting || working)
            }
            if let countTime { Text("人数更新于 " + Campus.stamp(countTime)).font(.caption).foregroundStyle(.secondary) }
            if !countError.isEmpty { Text(countError).font(.footnote).foregroundStyle(.orange) }
            if all.contains(where: { $0.remainingPlaces == nil }) {
                Text("部分课程人数或容量未知，未计入有余量的课程。").font(.footnote).foregroundStyle(.secondary)
            }
            if data["truncated"].yes { Text("服务只返回了部分课程，请切换范围查找。").font(.footnote).foregroundStyle(.orange) }
            RecordRows(rows, empty: "未找到相关课程") { row in
                let index = row["id"].int.flatMap { draft.ids.firstIndex(of: $0) }
                let label = row["selected"].yes ? "已选" : row.isCoursePack ? "课程包" : index.map { "志愿 \($0 + 1)" } ?? ""
                if readOnly || row["selected"].yes || row.isCoursePack || row["id"].int == nil {
                    SelectionLabel(row: row, picked: label)
                } else {
                    Button {
                        draft.toggle(row, scope: scope)
                    } label: {
                        HStack {
                            SelectionLabel(row: row, picked: label)
                            if !locked && !row["selected"].yes && !row.isCoursePack {
                                Image(systemName: index == nil ? "plus.circle" : "checkmark.circle.fill").foregroundStyle(
                                    Color.brand)
                            }
                        }
                    }.buttonStyle(.plain)
                        .disabled(
                            locked || working || row["selected"].yes || row.isCoursePack
                                || (index == nil && draft.choices.count >= SelectionDraft.limit)
                        )
                        .accessibilityIdentifier("selection.course." + row["id"].text)
                }
            }
        }
    }

    private func counts(_ rows: [JSON]) async {
        guard let web = model.web, !counting else { return }
        let revision = UUID()
        countRevision = revision
        counting = true
        countError = ""
        defer { if revision == countRevision { counting = false } }
        let ids = Set(rows.compactMap { $0["id"].int } + draft.ids).sorted()
        do {
            let result = try await web.lessonCounts(ids)
            guard revision == countRevision, web === model.web else { return }
            model.connections.add(.counts, .success)
            counted = result.counts
            countTime = result.date
        } catch {
            guard revision == countRevision, web === model.web else { return }
            model.connections.add(.counts, .failure(error))
            countError = error.localizedDescription + " 人数未更新。"
        }
    }

    private func save() async {
        guard let web = model.web, !working, !locked, !needsCheck else { return }
        working = true
        issue = ""
        defer { working = false }
        do {
            let result = try await web.saveSelection(turn: liveTurn ?? turn, draft: draft, replacing: previous)
            guard web === model.web else { return }
            model.connections.add(.selection, .success)
            receipt = result
            onSaved?(result)
        } catch {
            guard web === model.web else { return }
            let unconfirmed = error as? UnconfirmedPlan
            model.connections.add(.selection, .failure(unconfirmed?.cause ?? error) ?? .unavailable)
            needsCheck = unconfirmed != nil
            issue = error.localizedDescription + (needsCheck ? " 请先核对「我的计划」再重新打开批次，避免重复提交。" : "")
        }
    }
}

private extension JSON {
    var scopeID: String { self["id"].text }
}
