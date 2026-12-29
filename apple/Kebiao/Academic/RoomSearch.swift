import SwiftUI

struct RoomSearch: View {
    @Environment(AppModel.self) var model
    let semester: Semester
    @State private var query = ""

    var body: some View {
        AcademicList(
            request: .roomOptions,
            controls: {
                if model.web != nil || model.school != nil {
                    Section("按名称查课表 · " + semester.name) {
                        TextField("教室名或编号，如 Z3", text: $query).autocorrectionDisabled()
                        NavigationLink("查找教室") {
                            RoomResults(semester: semester, text: query.trimmed)
                        }.disabled(!(1...80).contains(query.trimmed.count))
                    }
                }
            }
        ) { options in
            FreeRoomForm(semester: semester, options: options)
        }.navigationTitle("教室查询").compactTitle()
    }
}

private struct FreeRoomForm: View {
    let semester: Semester
    let options: JSON
    @Environment(AppModel.self) private var model
    @State private var campus: Int
    @State private var byWeeks = false
    @State private var byTime = false
    @State private var weeks = Set<Int>()
    @State private var weekdays = Set<Int>()
    @State private var start = Campus.at(500, on: .now)
    @State private var end = Campus.at(585, on: .now)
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

    private var term: Term? { model.notebook?.current.term }
    private var activeTerm: Bool { semester.id == model.notebook?.primaryID }

    var body: some View {
        let slots = options["units"].list.filter { (1...13).contains($0["value"].int ?? 0) }
        let available = Set(slots.compactMap { $0["value"].int })
        let selected = units.intersection(available).sorted()
        let periods = CampusPeriod.list(options: options, courses: term?.courses ?? [])
        let params = AcademicRequest.FreeQuery(
            date: Campus.ymd(date), units: byTime ? [] : selected, campus: campus,
            seats: seats, type: type == 0 ? nil : type, weeks: byWeeks ? weeks.sorted() : [],
            weekdays: byWeeks ? weekdays.sorted() : [],
            start: byTime ? Campus.minute(start) : nil, end: byTime ? Campus.minute(end) : nil)
        Section("按时间查空教室") {
            if activeTerm {
                Picker("查询范围", selection: $byWeeks) {
                    Text("指定日期").tag(false)
                    Text("教学周").tag(true)
                }.pickerStyle(.segmented)
            }
            if byWeeks {
                if let term { weekControls(term) }
            } else {
                DatePicker("日期", selection: $date, displayedComponents: .date)
            }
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
            if byTime {
                DatePicker("开始时间", selection: $start, displayedComponents: .hourAndMinute)
                DatePicker("结束时间", selection: $end, displayedComponents: .hourAndMinute)
                if Campus.minute(end) <= Campus.minute(start) {
                    NoteBox(message: "结束时间应在开始时间之后。", color: .orange)
                }
            } else if slots.isEmpty {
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
                                    if let slot = periods.first(where: { $0.id == n }) {
                                        Text(Campus.clock(slot.start)).font(.caption2).minimumScaleFactor(0.72)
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
                RoomResults(semester: semester, free: params)
            } label: {
                Label("查询空教室", systemImage: "magnifyingglass").foregroundStyle(Color.brand)
            }.disabled(
                (try? params.validate()) == nil || (byWeeks && (weeks.isEmpty || weekdays.isEmpty))
                    || !options["campuses"].list.contains { $0["id"].int == campus })
        } header: {
            HStack {
                Picker("筛选时间", selection: $byTime) {
                    Text("按节次").tag(false)
                    Text("按时间").tag(true)
                }.pickerStyle(.menu)
                Spacer()
                if !byTime {
                    Button(selected.count == available.count ? "清空" : "全选") {
                        units = selected.count == available.count ? [] : available
                    }
                }
            }
        } footer: {
            Text(
                (byWeeks ? "按当前教学学期查询选中周次和星期。" : "")
                    + (!byTime && periods.contains(where: \.estimated) ? "部分开始时间按常规作息估算。" : "") + "结果以教务排课为准，开放情况请现场确认。")
        }
        .onChange(of: options) { _, new in
            if !new["campuses"].list.contains(where: { $0["id"].int == campus }) {
                campus = new["campuses"][0]["id"].int ?? 0
            }
            if !new["room_types"].list.contains(where: { $0["id"].int == type }) { type = 0 }
            units = units.intersection(available)
        }
    }

    @ViewBuilder private func weekControls(_ term: Term) -> some View {
        DisclosureGroup(weeks.isEmpty ? "选择教学周" : "第 \(Course.weekText(weeks.sorted())) 周") {
            HStack {
                Button("本周") { weeks = [term.week(.now)] }.disabled(!(1...term.weeks).contains(term.week(.now)))
                Spacer()
                Button(weeks.count == term.weeks ? "清空" : "全选") {
                    weeks = weeks.count == term.weeks ? [] : Set(1...term.weeks)
                }
            }.buttonStyle(.borderless)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 40))]) {
                ForEach(1...term.weeks, id: \.self) { n in
                    multi("\(n)", selection: $weeks, id: n).accessibilityLabel("第 \(n) 周")
                }
            }
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)) {
            ForEach(1...7, id: \.self) { n in
                multi(Campus.weekdays[n - 1], selection: $weekdays, id: n).accessibilityLabel("周" + Campus.weekdays[n - 1])
            }
        }
    }

    private func multi(_ label: String, selection: Binding<Set<Int>>, id: Int) -> some View {
        let active = selection.wrappedValue.contains(id)
        return Button {
            if active { selection.wrappedValue.remove(id) } else { selection.wrappedValue.insert(id) }
        } label: {
            Text(label).frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? Color.inkBlue : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(active ? Color.white : .primary)
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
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
        AcademicList(
            request: request,
            controls: {
                if page > 1 {
                    Button("返回上一页", systemImage: "chevron.backward") { page -= 1 }
                }
            }
        ) { data in
            let rows = data["rooms"].list.filter { $0.contains(filter, keys: ["name", "building", "campus"]) }
            let ordered = smallestFirst ? rows.sorted { ($0["seats"].int ?? 10001) < ($1["seats"].int ?? 10001) } : rows
            Section {
                if let free {
                    Text(free.summary)
                    if !free.weeks.isEmpty { Text("当前学期 · \(semester.name)").font(.footnote).foregroundStyle(.secondary) }
                } else {
                    Text("「\(text)」 · 第 \(page) 页")
                }
                Toggle("按座位数从少到多", isOn: $smallestFirst)
            }
            Section("找到 \(ordered.count) 间教室") {
                RecordRows(ordered, empty: "没有符合条件的教室") { room in
                    if model.web != nil || model.school != nil, let id = room["id"].int {
                        NavigationLink {
                            ReferenceTable(
                                request: .roomTable(semester.id, id), name: room["name"].text, initialDay: referenceDay)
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

    private var referenceDay: Date? {
        guard let free else { return nil }
        if let week = free.weeks.first, let day = free.weekdays.first, let term = model.notebook?.current.term {
            return Campus.adding(day - 1, to: term.monday(week))
        }
        return Campus.date(free.date)
    }

    private func roomInfo(_ room: JSON) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(room["name"].text.or("未命名教室")).font(.headline)
                Text(
                    [
                        room["campus"].text, room["building"].text,
                        room["floor"].text.isEmpty ? "" : room["floor"].text + " 层", room["type"].text,
                    ].joinedNonempty()
                )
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
