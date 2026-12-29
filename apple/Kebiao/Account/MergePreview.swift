import SwiftUI

struct MergePreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let preview: RestorePreview
    let onMerge: (MergeReport) -> Void
    @State private var options = MergeOptions()
    @State private var confirm: MergeReport?
    @State private var error = ""

    private var archive: Notebook { preview.archive }

    var body: some View {
        Group {
            if let book = model.notebook, book.id == preview.owner {
                let report = book.merging(archive, options: options).1
                Form {
                    Section {
                        Toggle("自建课程", isOn: $options.courses)
                        Toggle("备注和颜色", isOn: $options.notes)
                        Toggle("待办事项", isOn: $options.tasks)
                        Toggle("手动考试", isOn: $options.exams)
                        Toggle("收藏教室", isOn: $options.favorites)
                    } header: {
                        Text("选择要合并的内容")
                    }
                    if options.courses || options.notes || options.tasks {
                        Section {
                            if options.courses && book.localTerms {
                                Toggle("导入本机缺少的完整学期", isOn: $options.missingTerms)
                            }
                            ForEach(archive.availableSemesters) { term in
                                if let from = archive.books[term.id] {
                                    association(from.term, book: book, report: report)
                                }
                            }
                        } header: {
                            Text("学期匹配")
                        } footer: {
                            Text("只在开学日期相同的学期间合并。每个学期只能匹配一次。未匹配的课程、备注和配色不会写入，相关待办保留为独立事项。")
                        }
                    }
                    summary(report)
                    if !error.isEmpty { NoteBox(message: error, color: .orange) }
                }
                .formStyle(.grouped)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("合并 \(report.count) 项") { confirm = report }.disabled(report.count == 0)
                            .accessibilityIdentifier("backup.apply")
                    }
                }
                .confirmationDialog(
                    "确认将 \(confirm?.count ?? 0) 项内容写入当前课表？",
                    isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                    titleVisibility: .visible, presenting: confirm
                ) { expected in
                    Button("确认合并") { commit(expected: expected) }
                    Button("取消", role: .cancel) {}
                } message: { _ in
                    if book.hasSystemSync || (model.hasGroup && model.prefs.widget) {
                        Text("新安排会按当前设置同步到已连接的系统清单、日历或小组件。请确认备份属于你本人。")
                    } else {
                        Text("同名且编号相同的记录会保留本机版本。不会覆盖当前登录或设置。")
                    }
                }
            } else {
                ContentUnavailableView("账号已改变，请重新选择备份", systemImage: "arrow.triangle.2.circlepath")
            }
        }.navigationTitle("合并前预览").compactTitle().privacySensitive()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }

    @ViewBuilder private func association(_ term: Term, book: Notebook, report: MergeReport) -> some View {
        let list = book.targets(for: term)
        VStack(alignment: .leading, spacing: 5) {
            Text(term.name).font(.headline)
            Text("开学 " + Campus.ymd(term.firstMonday)).font(.caption).foregroundStyle(.secondary)
            if list.isEmpty {
                Text(report.mapping[term.id] == nil ? "无可匹配的本机学期" : "将新增此学期及课表").foregroundStyle(.secondary)
            } else {
                let selected = Binding<Int>(
                    get: { options.target[term.id] ?? report.mapping[term.id] ?? 0 }, set: { options.target[term.id] = $0 })
                Picker("合并到", selection: selected) {
                    Text("跳过此学期").tag(0)
                    ForEach(list) { other in
                        Text(other.name + (list.count > 1 ? "（\(other.id)）" : "")).tag(other.id)
                    }
                }.pickerStyle(.menu)
                if report.unresolved.contains(term.id) && selected.wrappedValue != 0 {
                    Text("多个来源选中了同一个学期，请分别选择。").foregroundStyle(.orange)
                }
            }
        }
    }

    private func summary(_ report: MergeReport) -> some View {
        Section {
            LabeledContent("新增完整学期", value: "\(report.terms)")
            LabeledContent("自建课程", value: "\(report.additions)")
            LabeledContent("备注和颜色", value: "\(report.annotations)")
            LabeledContent("个人待办", value: "\(report.assignments)")
            LabeledContent("手动考试", value: "\(report.exams)")
            LabeledContent("收藏教室", value: "\(report.favorites)")
            if report.unlinked > 0 { Text("\(report.unlinked) 项待办无法关联到课程，会保留为独立事项。").foregroundStyle(.orange) }
            if report.skipped > 0 { Text("跳过 \(report.skipped) 项已存在、最近删除或无法匹配的内容。").foregroundStyle(.secondary) }
            if report.count == 0 { Text("没有可新增的安排。").foregroundStyle(.secondary) }
        } header: {
            Text("预计新增 \(report.count) 项")
        } footer: {
            Text("本机已有的内容优先。不会合并远端考试、已删除事项、到期提醒或账号与系统联动设置。")
        }
    }

    private func commit(expected: MergeReport) {
        guard let book = model.notebook, book.id == preview.owner else { return }
        let (updated, summary) = book.merging(archive, options: options)
        guard summary == expected, summary.count > 0 else { error = "本机安排刚刚更新，请重新核对预览。"; return }
        if model.change({ $0 = updated }) { onMerge(summary); dismiss() } else { error = model.alert ?? "合并没有完成，请检查存储空间。" }
    }
}
