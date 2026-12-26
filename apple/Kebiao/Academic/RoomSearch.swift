import SwiftUI

struct RoomSearch: View {
    @Environment(AppModel.self) var model
    let semester: Semester
    @State private var query = ""

    var body: some View {
        AcademicList(request: .roomOptions) { options in
            if model.web != nil || model.school != nil {
                Section("按名称查课表 · " + semester.name) {
                    TextField("教室名或编号，如 Z3", text: $query).autocorrectionDisabled()
                    NavigationLink("查找教室") {
                        RoomResults(semester: semester, text: query.trimmed)
                    }.disabled(!(1...80).contains(query.trimmed.count))
                }
            }
            FreeRoomForm(semester: semester, options: options)
        }.navigationTitle("教室查询").compactTitle()
    }
}

private struct FreeRoomForm: View {
    let semester: Semester
    let options: JSON
    @State private var campus: Int
    @State private var type = 0
    @State private var seats = 0
    @State private var date = Date.now
    @State private var units: Set<Int> = []

    init(semester: Semester, options: JSON) {
        self.semester = semester
        self.options = options
        let campus = options["campuses"].list.first(where: { $0["name"].text.contains("仙林") })
        _campus = State(initialValue: campus?["id"].int ?? options["campuses"][0]["id"].int ?? 0)
    }

    var body: some View {
        let slots = options["units"].list.filter { (1...13).contains($0["value"].int ?? 0) }
        let available = Set(slots.compactMap { $0["value"].int })
        let selected = units.intersection(available).sorted()
        Section("按时间查空教室") {
            DatePicker("日期", selection: $date, displayedComponents: .date)
            Picker("校区", selection: $campus) {
                ForEach(options["campuses"].list, id: \.idText) { item in
                    if let id = item["id"].int { Text(item["name"].text).tag(id) }
                }
            }
            Picker("教室类型", selection: $type) {
                Text("不限").tag(0)
                ForEach(options["room_types"].list, id: \.idText) { item in
                    if let id = item["id"].int, id > 0 { Text(item["name"].text).tag(id) }
                }
            }
            Stepper(seats == 0 ? "座位不限" : "至少 \(seats) 个座位", value: $seats, in: 0...1000, step: 10)
        }
        Section {
            if slots.isEmpty {
                Text("尚未获得节次，请刷新后重试。").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 66))], spacing: 9) {
                    ForEach(Array(slots.enumerated()), id: \.offset) { _, item in
                        if let n = item["value"].int {
                            let active = units.contains(n)
                            Button {
                                if active { units.remove(n) } else { units.insert(n) }
                            } label: {
                                VStack(spacing: 3) {
                                    Text("第 \(n) 节").font(.callout.weight(.medium))
                                    if let time = item["time"].text.split(separator: "-").first {
                                        Text(String(time)).font(.caption2).minimumScaleFactor(0.72)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(
                                    active ? Color.inkBlue : Color.secondary.opacity(0.09),
                                    in: RoundedRectangle(cornerRadius: 11)
                                )
                                .foregroundStyle(active ? Color.white : .primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("room.unit.\(n)")
                        }
                    }
                }.padding(.vertical, 6)
            }
            NavigationLink {
                let params = AcademicRequest.FreeQuery(
                    date: Campus.ymd(date), units: selected, campus: campus,
                    seats: seats, type: type == 0 ? nil : type)
                RoomResults(semester: semester, free: params)
            } label: {
                Label("查询空教室", systemImage: "magnifyingglass").foregroundStyle(Color.brand)
            }.disabled(selected.isEmpty || campus <= 0)
        } header: {
            HStack {
                Text("选择节次")
                Spacer()
                Button(units == available ? "清空" : "全选") { units = units == available ? [] : available }
            }
        } footer: {
            Text("可多选节次，结果以教务系统排课为准，教室开放情况请现场确认。")
        }
    }
}

private struct RoomResults: View {
    @Environment(AppModel.self) var model
    let semester: Semester
    var text = ""
    var free: AcademicRequest.FreeQuery?
    @State private var page = 1
    @State private var filter = ""
    @State private var smallestFirst = false

    var body: some View {
        let request = free.map(AcademicRequest.free) ?? .rooms(text, semester.id, page)
        AcademicList(request: request) { data in
            let rows = data["rooms"].list.filter { $0.contains(filter, keys: ["name", "building", "campus"]) }
            let ordered = smallestFirst ? rows.sorted { ($0["seats"].int ?? 10001) < ($1["seats"].int ?? 10001) } : rows
            Section {
                if let free {
                    Text("\(free.date) · 第 \(Course.weekText(free.units)) 节")
                } else {
                    Text("「\(text)」 · 第 \(page) 页")
                }
                Toggle("按座位数从少到多", isOn: $smallestFirst)
            }
            Section("找到 \(ordered.count) 间教室") {
                RecordRows(ordered, empty: "没有符合条件的教室") { room in
                    if model.web != nil || model.school != nil, let id = room["id"].int {
                        NavigationLink {
                            ReferenceTable(request: .roomTable(semester.id, id), name: room["name"].text)
                        } label: {
                            roomInfo(room)
                        }
                    } else {
                        roomInfo(room)
                    }
                }
                if free == nil && (page > 1 || data["has_more"].yes) {
                    HStack {
                        Button("上一页") { page -= 1 }.disabled(page <= 1)
                        Spacer()
                        Button("下一页") { page += 1 }.disabled(!data["has_more"].yes || page >= 1000)
                    }.buttonStyle(.borderless)
                }
            }
        }.navigationTitle(free == nil ? "教室列表" : "可用教室").compactTitle()
            .searchable(text: $filter, prompt: "在本页筛选楼宇和教室")
    }

    private func roomInfo(_ room: JSON) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(room["name"].text.or("未命名教室")).font(.headline)
                Text([room["campus"].text, room["building"].text, room["type"].text].joinedNonempty())
                    .font(.footnote).foregroundStyle(.secondary)
                if !room["remark"].text.isEmpty { Text(room["remark"].text).font(.caption) }
            }
            Spacer()
            if let seats = room["seats"].int { Text("\(seats) 座").font(.subheadline).foregroundStyle(.secondary) }
        }.padding(.vertical, 5)
    }
}

private extension JSON {
    var idText: String { self["id"].text }
}
