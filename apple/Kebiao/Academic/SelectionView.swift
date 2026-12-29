import SwiftUI

struct SelectionView: View {
    @Environment(AppModel.self) private var model
    @State private var updated: [Int: JSON] = [:]
    @State private var serverOffset: TimeInterval = 0
    var body: some View {
        TimelineView(.everyMinute) { clock in
            turns(at: clock.date.addingTimeInterval(serverOffset))
        }.navigationTitle("选课批次").compactTitle()
    }

    private func turns(at now: Date) -> some View {
        AcademicList(
            request: .turns,
            onValue: { result in
                updated = [:]
                serverOffset = result["server_time"].date?.timeIntervalSinceNow ?? 0
            }
        ) { data in
            let plans = data["plans"].list
            Section("选课批次") {
                RecordRows(data["turns"].list, empty: "暂无开放批次") { turn in
                    let prior =
                        turn["id"].int.flatMap { updated[$0] } ?? plans.first { $0["turn_id"].int == turn["id"].int }
                    let window = SelectionWindow(turn)
                    let ended = (window.closes ?? .distantFuture) <= now
                    NavigationLink {
                        if let student = turn["student_id"].int, let id = turn["id"].int {
                            SelectionEditor(
                                turn: turn, previous: prior, student: student, id: id, previewOnly: data["stale"].yes
                            ) { updated[id] = $0 }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(window.name).font(.headline)
                            Text(window.status(at: now)).font(.caption.bold()).foregroundStyle(
                                ended ? Color.secondary : Color.inkBlue)
                            Text(turn["start_text"].text.or(turn["start_at"].date.map(Campus.stamp) ?? "开放时间待定"))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let end = turn["end_at"].date {
                                Text("截止 " + Campus.stamp(end)).font(.caption).foregroundStyle(.secondary)
                            }
                            if let prior { Label(prior.planStatus, systemImage: "bookmark.fill").font(.footnote) }
                        }.padding(.vertical, 6)
                    }.disabled(ended || turn["student_id"].int == nil || turn["id"].int == nil)
                }
            }
            Section {
                NoteBox(
                    message: model.web == nil
                        ? "学校直连可查看课程与余量。需要选课时请使用学校官方选课系统。" : "提交后的计划由所选南财课表服务执行。请遵守学校选课规定，并到教务系统核实最终结果。",
                    symbol: "info.circle")
            }.listRowBackground(Color.clear)
        }
    }
}

struct PlansView: View {
    @State private var edits: [Int: JSON] = [:]
    var body: some View {
        AcademicList(request: .plans, onValue: { _ in edits = [:] }) { data in
            Section {
                RecordRows(data["plans"].list, empty: "还没有选课计划") { saved in
                    let plan = saved["id"].int.flatMap { edits[$0] } ?? saved
                    NavigationLink {
                        PlanDetail(plan: plan) { result in
                            if let id = result["id"].int { edits[id] = result }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(plan["turn_name"].text.or("选课计划")).font(.headline)
                            let titles = plan["lessons"].list.map { $0["name"].text }.joinedNonempty("、")
                            Text([plan.planStatus, titles].joinedNonempty()).font(.subheadline).foregroundStyle(.secondary)
                            if let time = plan["start_at"].date {
                                Text(Campus.stamp(time)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 5)
                    }
                }
            } footer: {
                Text("可下拉刷新执行结果。如有待学校确认的请求，请勿重复提交。")
            }
        }.navigationTitle("我的计划").compactTitle()
    }
}

private struct PlanDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State var plan: JSON
    let changed: (JSON) -> Void
    @State private var serverOffset = 0.0
    @State private var lastCheck: Date?
    @State private var confirming = false
    @State private var action = ServiceClient.PlanAction.cancel
    @State private var working = false
    @State private var error = ""
    @State private var refreshNeeded = false
    @State private var editTurn: JSON?
    @State private var editing = false

    var body: some View {
        List {
            summary
            if !error.isEmpty {
                Section {
                    NoteBox(message: error, color: .orange)
                    Button("重新核对计划", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(working)
                }
            }
            Section("志愿顺序") {
                RecordRows(plan["lessons"].list) { row in
                    let selected =
                        plan["selected_lesson_ids"].list.contains(row["id"]) || row["id"] == plan["selected_lesson_id"]
                    let pending =
                        plan["pending_lesson_ids"].list.contains(row["id"]) || row["id"] == plan["pending_lesson_id"]
                    SelectionLabel(row: row, picked: selected ? "已选中" : pending ? "待确认" : "")
                }
            }
            events
            if lastCheck != nil && !refreshNeeded {
                actions
            }
            if working { ProgressView("正在核对计划…") }
        }
        .navigationTitle("计划详情").compactTitle()
        .interactiveDismissDisabled(working)
        .refreshable { await refresh() }
        .task { await refresh() }
        .onChange(of: phase) { _, phase in
            if phase == .active && !editing && !confirming { Task { await refresh() } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("更新计划状态", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(working)
            }
        }
        .navigationDestination(isPresented: $editing) {
            if let turn = editTurn, let student = turn["student_id"].int, let id = turn["id"].int {
                SelectionEditor(turn: turn, previous: plan, student: student, id: id) { result in
                    plan = result
                    changed(result)
                }
            }
        }
        .confirmationDialog(
            action == .cancel ? "停止这项计划？" : "现在向服务提交执行请求？", isPresented: $confirming, titleVisibility: .visible
        ) {
            Button(action == .cancel ? "确认取消计划" : "确认立即执行", role: .destructive) { Task { await perform() } }
            Button("返回检查", role: .cancel) {}
        } message: {
            let choices = plan["lessons"].list.map { $0.pick("name", "code") }.joinedNonempty("、")
            Text(
                action == .cancel
                    ? "已选中的课程仍会保留。"
                    : plan["turn_name"].text + "\n" + choices + "\n"
                        + (SelectionMode(rawValue: plan["mode"].text)?.detail ?? "") + " 可能立即生效，请先核对学校最新结果。")
        }
    }

    private var summary: some View {
        Section {
            Text(plan["turn_name"].text.or("选课计划")).font(.headline)
            FieldList(pairs: [
                ("状态", plan.planStatus), ("方式", SelectionMode(rawValue: plan["mode"].text)?.title ?? ""),
                ("开始", plan["start_at"].date.map(Campus.stamp) ?? ""), ("结束", plan["end_at"].date.map(Campus.stamp) ?? ""),
                ("限选门数", plan["limit_count"].text), ("已尝试", plan["attempts"].text),
                ("最近变更", plan["updated_at"].date.map(Campus.stamp) ?? ""),
                ("下次尝试", plan["next_attempt_at"].date.map(Campus.stamp) ?? ""),
                ("结果", plan["result_text"].text), ("最近错误", plan["last_error"].text),
            ])
            if plan.hasPendingSelection { Text("有待学校确认的请求，请核对结果，勿重复提交。").foregroundStyle(.orange) }
            if plan["monitor_first"].yes {
                Text(plan["auto_drop"].yes ? "第一志愿监控和自动退课已启用" : "第一志愿监控已启用")
            }
        } footer: {
            if let lastCheck { Text("上次核对 " + Campus.stamp(lastCheck) + "，最终结果请到学校选课系统确认。") }
        }
    }

    @ViewBuilder private var events: some View {
        if !plan["events"].list.isEmpty {
            Section("执行记录 · 最新在前") {
                RecordRows(Array(plan["events"].list.reversed())) { row in
                    let name = plan["lessons"].list.first { $0["id"] == row["lesson_id"] }?["name"].text ?? ""
                    VStack(alignment: .leading, spacing: 5) {
                        Text([name, row.pick("message", "stage")].joinedNonempty())
                        Text([row["time"].date.map(Campus.stamp) ?? "", row["status"].text].joinedNonempty())
                            .font(.caption).foregroundStyle(.secondary)
                    }.textSelection(.enabled)
                }
            }
        }
    }

    private var actions: some View {
        Section {
            let now = Date.now.addingTimeInterval(serverOffset)
            if !plan.planLocked, let end = plan["end_at"].date, end > now {
                Button("编辑志愿和顺序", systemImage: "pencil") { Task { await edit() } }
            }
            if plan.canRunSelection(at: now) {
                Button("立即执行计划", systemImage: "play") {
                    action = .run; confirming = true
                }
            }
            if plan.canCancelSelection {
                Button("取消计划", role: .destructive) {
                    action = .cancel; confirming = true
                }
            }
        }.disabled(working)
    }

    private func refresh() async {
        guard !working, let id = plan["id"].int else { return }
        working = true
        defer { working = false }
        do {
            let latest = try await model.academic(.plans, force: true)
            guard !Task.isCancelled else { return }
            guard !latest["stale"].yes, let row = latest["plans"].list.first(where: { $0["id"].int == id }) else {
                throw CampusError.invalid("无法确认当前计划，暂时显示上次记录。")
            }
            serverOffset = latest["server_time"].date?.timeIntervalSinceNow ?? 0
            plan = row
            lastCheck = .now
            refreshNeeded = false
            error = ""
            changed(row)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            refreshNeeded = true
        }
    }

    private func edit() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let data = try await model.academic(.turns, force: true)
            guard !data["stale"].yes, let turn = data["turns"].list.first(where: { plan.matchesTurn($0) }),
                data["plans"].list.first(where: { $0["id"] == plan["id"] }) == plan
            else {
                throw CampusError.invalid("计划或批次状态已变化，请先刷新。")
            }
            editTurn = turn
            editing = true
        } catch { self.error = error.localizedDescription }
    }

    private func perform() async {
        guard let web = model.web, !working, !refreshNeeded else { return }
        working = true
        defer { working = false }
        do {
            let updated = try await web.changePlan(plan, action: action)
            guard web === model.web else { return }
            model.connections.add(.selection, .success)
            plan = updated
            lastCheck = .now
            error = ""
            changed(updated)
        } catch {
            guard web === model.web else { return }
            model.connections.add(.selection, .failure(error))
            refreshNeeded = true
            self.error = error.localizedDescription + " 请刷新核实，避免重复操作。"
        }
    }
}

struct SelectionLabel: View {
    let row: JSON
    var picked: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.pick("name", "course_name")).font(.headline)
                if !picked.isEmpty { Text(picked).font(.caption.bold()).foregroundStyle(Color.brand) }
                Spacer()
                if let limit = row["limit_count"].int, let count = row["selected_count"].int {
                    Text(row.remainingPlaces.map { "余 \($0) · \(count)/\(limit)" } ?? "\(count)/\(limit)").font(
                        .subheadline.monospacedDigit()
                    )
                    .foregroundStyle(count >= limit ? Color.orange : .secondary)
                }
            }
            Text(
                [
                    row["code"].text, row["teachers"].strings.joinedNonempty("、"), row["campus"].text,
                    row["credits"].text.isEmpty ? "" : row["credits"].text + " 学分",
                ].joinedNonempty()
            )
            .font(.subheadline).foregroundStyle(.secondary)
            if !row["time"].text.isEmpty { Text(row["time"].text).font(.footnote) }
        }.interactiveArea().padding(.vertical, 5)
    }
}
