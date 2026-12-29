import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct ConnectionLog: View {
    @Environment(AppModel.self) private var model
    @State private var issuesOnly = false
    @State private var copied = false
    @State private var confirm = false

    var body: some View {
        let log = model.connections
        let issues = log.problems
        let rows = issuesOnly ? issues : log.entries
        List {
            Section {
                if let source = model.kind {
                    LabeledContent("来源", value: source.rawValue)
                }
                LabeledContent("有异常的请求", value: "\(issues.count) / \(log.entries.count)")
                Toggle("只看异常", isOn: $issuesOnly).accessibilityIdentifier("connections.issues")
                if !issues.isEmpty, let kind = model.kind {
                    Button(copied ? "已复制故障摘要" : "复制故障摘要", systemImage: "doc.on.doc") {
                        let summary = log.summary(for: kind)
                        #if os(iOS)
                        UIPasteboard.general.string = summary
                        #else
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                        #endif
                        copied = true
                    }.accessibilityIdentifier("connections.copy")
                }
            } footer: {
                Text("记录本次运行中最近 \(ConnectionHistory.limit) 次课表与学业请求。仅在内存保留时间、功能名和结果，不含账号、地址或查询内容。读本机缓存不计入，更新会话或退出后清空。")
            }

            if let book = model.notebook, book.supports(.turns) {
                Section {
                    Toggle(
                        "保留选课只读预览",
                        isOn: Binding(
                            get: { model.prefs.selectionOffline },
                            set: { enabled in
                                model.change(
                                    { value in
                                        value.preferences.selectionOffline = enabled
                                        if !enabled { value.selectionPreview = nil }
                                    }, schedule: false)
                            })
                    ).accessibilityIdentifier("selection.keep")
                    if let count = book.selectionPreview?.count, count > 0 {
                        Button("清除 \(count) 份预览", role: .destructive) {
                            model.change({ $0.selectionPreview = nil }, schedule: false)
                        }.accessibilityIdentifier("selection.erase")
                    }
                } footer: {
                    Text("刷新失败时可查看本机加密保留的批次（7 天）和最近 6 份课程目录（24 小时）。预览只供核对，不保存选课计划和提交参数。关闭会清空预览。")
                }
            }
            Section("按完成时间 · 北京时间") {
                if rows.isEmpty {
                    Text(issuesOnly ? "没有异常记录。" : "还没有连接记录。").foregroundStyle(.secondary)
                }
                ForEach(rows) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent {
                            Text(entry.result.label).foregroundStyle(entry.result.failed ? Color.orange : Color.secondary)
                        } label: {
                            Text(entry.feature).font(.headline)
                        }
                        Text(Campus.stamp(entry.time)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        if !entry.result.advice.isEmpty {
                            Text(entry.result.advice).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 3)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(entry.line)
                        .accessibilityIdentifier("connections.row")
                }
            }
        }
        .navigationTitle("本机连接记录").compactTitle().privacySensitive()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("清空", systemImage: "trash") { confirm = true }
                    .accessibilityIdentifier("connections.clear").disabled(log.entries.isEmpty)
            }
        }
        .alert("清空本次连接记录？", isPresented: $confirm) {
            Button("清空记录", role: .destructive) { model.connections = ConnectionHistory() }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: log.entries.first?.id) { _, _ in copied = false }
    }
}
