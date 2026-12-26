import SwiftUI

struct SelectionView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        AcademicList(request: .turns) { data in
            let plans = data["plans"].list
            Section("选课批次") {
                RecordRows(data["turns"].list, empty: "暂无开放批次") { turn in
                    let prior = plans.first { $0["turn_id"].int == turn["id"].int }
                    let ended = (turn["end_at"].date ?? .distantFuture) < (data["server_time"].date ?? .now)
                    NavigationLink {
                        if let student = turn["student_id"].int, let id = turn["id"].int {
                            SelectionEditor(turn: turn, previous: prior, student: student, id: id)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(turn["name"].text).font(.headline)
                            Text(turn["start_text"].text.or(turn["start_at"].date.map(Campus.stamp) ?? "开放时间待定"))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let end = turn["end_at"].date {
                                Text(ended ? "已结束" : "截止 " + Campus.stamp(end)).font(.caption).foregroundStyle(.secondary)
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
        }.navigationTitle("选课批次").compactTitle()
    }
}

struct PlansView: View {
    @State private var revision = UUID()
    var body: some View {
        AcademicList(request: .plans) { data in
            Section {
                RecordRows(data["plans"].list, empty: "还没有选课计划") { plan in
                    NavigationLink {
                        PlanDetail(plan: plan) { revision = UUID() }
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
        }.id(revision).navigationTitle("我的计划").compactTitle()
    }
}

private struct PlanDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let plan: JSON
    let changed: () -> Void
    @State private var confirm = false
    @State private var working = false
    @State private var error = ""

    var body: some View {
        List {
            Section {
                Text(plan["turn_name"].text).font(.headline)
                FieldList(pairs: [
                    ("状态", plan.planStatus), ("方式", SelectionMode(rawValue: plan["mode"].text)?.title ?? ""),
                    ("开始", plan["start_at"].date.map(Campus.stamp) ?? ""),
                    ("结束", plan["end_at"].date.map(Campus.stamp) ?? ""),
                    ("已尝试", plan["attempts"].text), ("说明", plan.pick("result_text", "last_error")),
                ])
                if plan.hasPendingSelection { Text("有待学校确认的选课请求。").foregroundStyle(.orange) }
                if plan["monitor_first"].yes { Text(plan["auto_drop"].yes ? "第一志愿监控和自动退课已启用" : "第一志愿监控已启用") }
            }
            Section("志愿顺序") {
                RecordRows(plan["lessons"].list) { row in
                    let selected =
                        plan["selected_lesson_ids"].list.contains(row["id"]) || row["id"] == plan["selected_lesson_id"]
                    SelectionLabel(row: row, picked: selected ? "已选中" : "")
                }
            }
            if !plan["events"].list.isEmpty {
                Section("执行记录") {
                    RecordRows(plan["events"].list) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.pick("message", "stage"))
                            Text([row["time"].date.map(Campus.stamp) ?? "", row["status"].text].joinedNonempty())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if ["scheduled", "monitoring", "failed"].contains(plan["status"].text) && !plan.hasPendingSelection {
                Section {
                    Button("取消计划", role: .destructive) { confirm = true }.disabled(working)
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                }
            }
        }
        .navigationTitle("计划详情").compactTitle()
        .confirmationDialog("停止这项计划后，已选中的课程仍会保留。", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认取消计划", role: .destructive) { Task { await cancel() } }
            Button("返回", role: .cancel) {}
        }
    }

    private func cancel() async {
        guard let web = model.web, let id = plan["id"].int else { return }
        working = true
        defer { working = false }
        do {
            let current = try await web.academic(.plans)["plans"].list.first { $0["id"].int == id }
            guard current == plan, web === model.web else { throw CampusError.invalid("计划状态已变化，请返回刷新。") }
            let result = try await web.call("/api/course-selection/plans/\(id)/cancel", body: [:])
            guard result["ok"].yes else { throw CampusError.invalid("请返回核实计划状态。") }
            dismiss()
            changed()
        } catch { self.error = error.localizedDescription }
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
                    Text("\(count)/\(limit)").font(.subheadline.monospacedDigit())
                        .foregroundStyle(count >= limit ? Color.orange : .secondary)
                }
            }
            Text([row["code"].text, row["teachers"].strings.joinedNonempty("、"), row["campus"].text].joinedNonempty())
                .font(.subheadline).foregroundStyle(.secondary)
            if !row["time"].text.isEmpty { Text(row["time"].text).font(.footnote) }
        }.interactiveArea().padding(.vertical, 5)
    }
}
