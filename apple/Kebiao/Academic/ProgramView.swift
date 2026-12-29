import SwiftUI

struct ProgramView: View {
    @State private var filter = ""
    @State private var query = ""
    @Environment(AppModel.self) private var model
    private let labels = ["PASSED": "已完成", "TAKING": "在修", "UNREPAIRED": "未修", "FAILED": "未通过"]

    var body: some View {
        AcademicList(request: .program) { data in
            let modules = StudyModule.matching(data, status: filter, query: query)
            let gaps = MissingModule.items(data["incomplete"])
            overview(Graduation(data))
            if !gaps.isEmpty && filter.isEmpty && query.trimmed.isEmpty {
                Section("教务未完成项") {
                    ForEach(gaps) { row in
                        let title = row.title + (row.credits.map { " · 差 \($0.display) 学分" } ?? "")
                        if row.courses.isEmpty {
                            Text(title)
                        } else {
                            DisclosureGroup(title) {
                                RecordRows(row.courses) { course in
                                    Text(
                                        [course["name"].text, course["code"].text, course["credits"].text.or("—") + " 学分"]
                                            .joinedNonempty())
                                }
                            }
                        }
                    }
                }
            }
            if modules.isEmpty {
                if data["modules"].list.isEmpty {
                    Text("学校尚未提供培养方案明细").foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView("未找到符合条件的课程", systemImage: "magnifyingglass")
                    Button("清除筛选") {
                        query = ""; filter = ""
                    }
                }
            }
            ForEach(modules) { module in
                Section {
                    if !query.trimmed.isEmpty || !filter.isEmpty {
                        moduleLabel(module)
                        rows(module)
                    } else {
                        DisclosureGroup {
                            rows(module)
                        } label: {
                            moduleLabel(module)
                        }
                    }
                }
            }
        }.searchable(text: $query, prompt: "课程、代码、替代课程或模块")
            .navigationTitle("毕业进度").compactTitle().privacySensitive()
    }

    private func overview(_ total: Graduation) -> some View {
        Section {
            HStack {
                Metric(title: "通过学分", value: total.knowsEarned ? total.earned.display : "—", color: .green)
                Metric(title: "在修学分", value: total.knowsTaking ? total.taking.display : "—", color: .brand)
                if let required = total.required {
                    Metric(title: total.estimate ? "估算总学分" : "要求学分", value: required.display)
                }
            }.padding(.vertical, 8)
            if let required = total.required, total.knowsEarned {
                ProgressView(value: min(1, total.earned / required)).tint(.green)
                Text("尚差 \(max(0,required-total.earned).display) 学分" + (total.estimate ? "（估算）" : ""))
                    .font(.subheadline)
            } else {
                Text("缺少要求学分或通过学分，无法计算总进度。").font(.footnote).foregroundStyle(.secondary)
            }
            Picker("状态", selection: $filter) {
                Text("全部").tag("")
                ForEach(["PASSED", "TAKING", "UNREPAIRED", "FAILED"], id: \.self) { Text(labels[$0] ?? $0).tag($0) }
            }.pickerStyle(.menu)
        } footer: {
            Text("汇总采用教务结果。模块明细按所列课程统计，可能含选修项和重复课程，不能直接相加。毕业资格以学校审核为准。")
        }
    }

    private func moduleLabel(_ module: StudyModule) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(module.name).font(.headline)
            Text("已完成 \(module.passed)/\(module.count) 门 · 通过 \(module.earned.display) 学分 · 在修 \(module.taking.display) 学分")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }

    private func rows(_ module: StudyModule) -> some View {
        RecordRows(module.courses, empty: "暂无课程明细") { row in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row["name"].text.or("未命名课程")).font(.body.weight(.medium))
                    Spacer()
                    Text(row.studyLabel).font(.callout.weight(.medium))
                        .foregroundStyle(
                            row.studyStatus == "PASSED"
                                ? Color.green
                                : row.studyStatus == "TAKING" ? .brand : row.studyStatus == "FAILED" ? .orange : .secondary)
                }
                Text(
                    [
                        row["code"].text, row["credits"].text.or("—") + " 学分", row["compulsory"].yes ? "必修" : "",
                        row.recommendedTerm,
                        model.prefs.redactScores ? "" : row["grade"].text,
                    ].joinedNonempty()
                )
                .font(.footnote).foregroundStyle(.secondary)
                if !row["substitutes"].list.isEmpty {
                    ForEach(Array(row["substitutes"].list.enumerated()), id: \.offset) { _, item in
                        Label(
                            ["替代课程", item["name"].text, item["code"].text, item["credits"].text.or("—") + " 学分"]
                                .joinedNonempty(),
                            systemImage: "arrow.triangle.swap"
                        ).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }.textSelection(.enabled).padding(.vertical, 4)
        }
    }
}
