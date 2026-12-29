import SwiftUI

struct AcademicList<Content: View, Controls: View>: View {
    @Environment(AppModel.self) var model
    let request: AcademicRequest
    var onValue: ((JSON) -> Void)? = nil
    @ViewBuilder var content: (JSON) -> Content
    let controls: Controls

    init(
        request: AcademicRequest, onValue: ((JSON) -> Void)? = nil,
        @ViewBuilder controls: () -> Controls = { EmptyView() },
        @ViewBuilder content: @escaping (JSON) -> Content
    ) {
        self.request = request
        self.onValue = onValue
        self.controls = controls()
        self.content = content
    }

    @State private var value: JSON?
    @State private var loading = false
    @State private var error = ""
    @State private var revision = UUID()
    @State private var displayedRequest: AcademicRequest?

    var body: some View {
        List {
            controls
            if loading && value == nil {
                ProgressView("正在查询…").frame(maxWidth: .infinity).padding(.vertical, 24)
                    .listRowBackground(Color.clear)
            }
            if !error.isEmpty {
                Section {
                    NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange)
                    Button("重试", systemImage: "arrow.clockwise") { Task { await load(force: true) } }
                }
            }
            if let value, displayedRequest == request {
                if request.isSelectionList && value["stale"].yes {
                    let stamp = value["preview_time"].date.map { " · " + Campus.stamp($0) } ?? ""
                    NoteBox(message: "只读预览" + stamp + "。余量和状态可能已变化，无法在这里提交或替换计划。", color: .orange)
                        .accessibilityIdentifier("selection.readonly")
                } else if value["stale"].yes {
                    NoteBox(message: "未能从教务系统更新，当前是服务缓存。请联网后重试。", color: .orange)
                }
                content(value)
                if let cached = model.cached(request) {
                    Section {
                        Text(
                            model.demo
                                ? "离线示例数据"
                                : (cached.value["cached"].yes ? "服务记录更新于 " : "数据更新于 ") + Campus.stamp(cached.sourceDate)
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                    }.listRowBackground(Color.clear)
                }
            }
        }
        .overlay(alignment: .top) {
            if loading && value != nil { ProgressView().progressViewStyle(.linear) }
        }
        .task(id: request) { await load() }
        .onChange(of: value) { _, value in if let value { onValue?(value) } }
        .onChange(of: model.cached(request)?.value) { _, cached in
            if let cached, displayedRequest == request { value = cached }
        }
        .refreshable { await load(force: true) }
        .toolbar {
            if !model.demo {
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await load(force: true) } }
                        .disabled(loading)
                }
            }
        }
    }

    private func load(force: Bool = false) async {
        let token = UUID()
        revision = token
        loading = true
        error = ""
        if displayedRequest != request {
            displayedRequest = request
            value = model.cached(request)?.value
        }
        defer { if revision == token { loading = false } }
        do {
            let result = try await model.academic(request, force: force)
            guard revision == token, !Task.isCancelled else { return }
            value = result
        } catch {
            guard revision == token, !Task.isCancelled else { return }
            if request.isSelectionList {
                value = model.notebook?.selectionFallback(for: request)
            }
            self.error = error.localizedDescription + (value == nil ? "" : " 正在显示上次查询结果。")
        }
    }
}

struct Metric: View {
    var title: String
    var value: String
    var color: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(value.or("—")).font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RecordRows<Content: View>: View {
    let rows: [JSON]
    let empty: String
    var onValue: ((JSON) -> Void)? = nil
    @ViewBuilder var content: (JSON) -> Content
    init(_ rows: [JSON], empty: String = "暂无记录", @ViewBuilder content: @escaping (JSON) -> Content) {
        self.rows = rows
        self.empty = empty
        self.content = content
    }
    var body: some View {
        if rows.isEmpty { Text(empty).foregroundStyle(.secondary) }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in content(row) }
    }
}

struct FieldList: View {
    let pairs: [(String, String)]
    var body: some View {
        ForEach(Array(pairs.enumerated()), id: \.offset) { _, row in
            if !row.1.isEmpty {
                LabeledContent(row.0) { Text(row.1).multilineTextAlignment(.trailing).textSelection(.enabled) }
            }
        }
    }
}

extension JSON {
    func contains(_ query: String, keys: [String]) -> Bool {
        query.trimmed.isEmpty || keys.contains { self[$0].text.localizedCaseInsensitiveContains(query.trimmed) }
    }
}

extension Double {
    var display: String {
        formatted(.number.locale(Locale(identifier: "zh_CN")).precision(.fractionLength(0...3)))
    }
}
