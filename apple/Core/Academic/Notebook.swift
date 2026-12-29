import Foundation

enum SourceKind: String, Codable, Sendable {
    case school = "学校直连"
    case web = "南财课表服务"
    case feed = "小组件订阅"
    case manual = "本机课表"
    case file = "文件导入"
    case demo = "示例课表"

    var syncs: Bool { self == .web || self == .school || self == .feed }
}

enum Connection: Codable, Sendable {
    case school(SchoolCredentials)
    case web(ServiceCredentials)
    case feed(URL)
    case manual, file, demo

    var kind: SourceKind {
        switch self {
        case .school: .school
        case .web: .web
        case .feed: .feed
        case .manual: .manual
        case .file: .file
        case .demo: .demo
        }
    }
}

struct TermBook: Codable, Sendable {
    var term: Term
    var additions: [Course] = []
    var notes: [String: String] = [:]
    var colors: [String: UInt32] = [:]
    var changes: [ScheduleChange] = []
    var changedAt: Date?
    var recentChanges: [ChangeEntry]?
    private(set) var lastSubscriptionChanges: Set<String>?
    var agenda: Agenda { Agenda(term, additions: additions, tints: colors) }

    /// 订阅会反复返回最近的变动。已读条目保持已读，新条目只提醒一次。
    @discardableResult
    mutating func importChanges(_ incoming: [ScheduleChange], now: Date) -> [ScheduleChange] {
        let unread = Set(changes.map(\.id))
        let prior = lastSubscriptionChanges ?? unread
        var seen = Set<String>()
        let rows = incoming.filter { seen.insert($0.id).inserted }
        registerChanges(rows.filter { !prior.contains($0.id) }, now: now)
        let retained = Set((recentChanges ?? []).map(\.id))
        changes = rows.filter { (unread.contains($0.id) && retained.contains($0.id)) || !prior.contains($0.id) }
        lastSubscriptionChanges = seen
        return rows.filter { $0.day >= Campus.day(now) && !prior.contains($0.id) }
    }

    mutating func replace(_ incoming: Term, now: Date) throws -> [ScheduleChange] {
        guard incoming.id == term.id else { throw CampusError.invalid("学期不一致。") }
        if term.range == nil && !term.courses.isEmpty && incoming.courses.isEmpty {
            throw CampusError.invalid("教务返回了空课表，已保留原有安排。")
        }
        guard term.studentSafeDate(incoming) else {
            throw CampusError.invalid("本次取得的课表比本机记录更早，已保留原有安排。")
        }
        let diff = ScheduleChange.compare(term, incoming, after: now)
        registerChanges(diff, now: now)
        let retained = Set((recentChanges ?? []).map(\.id))
        let perCourse = Dictionary(grouping: diff, by: \.name)
        changes = changes.filter { old in
            retained.contains(old.id) && !(perCourse[old.name] ?? []).contains(where: { $0.replaces(old) })
        }
        var existing = Set(changes.map(\.id))
        changes.append(contentsOf: diff.filter { existing.insert($0.id).inserted })
        term = incoming
        includeAddedWeeks()
        return diff
    }

    /// 新课表按实际开课周数返回时，学期末仍可能有用户补充的课程。
    mutating func includeAddedWeeks() {
        guard term.range == nil, let last = additions.flatMap(\.weeks).max() else { return }
        term.weeks = max(term.weeks, last)
    }
}

private extension Term {
    func studentSafeDate(_ other: Term) -> Bool {
        range != nil || other.updated >= updated.addingTimeInterval(-2)
    }
}

struct AcademicCache: Codable, Sendable {
    var value: JSON
    var date: Date
}

struct Preferences: Codable, Equatable, Sendable {
    var appearance = "系统"
    var weekFirst = false
    var showTeachers = true
    var hideWeekend = false
    var widget = true
    var widgetDisplay: WidgetDisplay?
    private var includeTeacherNames: Bool?
    var widgetTeachers: Bool {
        get { includeTeacherNames == true }
        set { includeTeacherNames = newValue }
    }
    private var includeExamSeats: Bool?
    var widgetExamSeats: Bool {
        get { includeExamSeats == true }
        set { includeExamSeats = newValue }
    }
    private var includeTasks: Bool?
    var widgetTasks: Bool {
        get { includeTasks == true }
        set { includeTasks = newValue }
    }
    private var keepSelection: Bool?
    var selectionOffline: Bool {
        get { keepSelection != false }
        set { keepSelection = newValue }
    }
    var redactScores = true
    var reminders = Reminders()
    var background = true
}

struct Notebook: Codable, Sendable {
    var id = UUID()
    var connection: Connection
    var student: Student
    var primaryID: Int
    /// 在线课表默认跟随学校。只有用户明确固定后，刷新常用学期才传入具体编号。
    var fixedSemester: Bool?
    var selectedID: Int
    var semesters: [Semester]
    var books: [Int: TermBook]
    var preferences = Preferences()
    var status = "ok"
    var lastCheck = Date()
    var cache: [String: AcademicCache] = [:]
    var selectionPreview: SelectionPreview?
    var selectionCheck: SelectionCheck?
    var exams: [Exam] = []
    var assignments: [Assignment] = []
    var taskList: ReminderConnection?
    var courseCalendar: CalendarConnection?
    var removedTasks: [RemovedTask]?
    var localNoticeReads: Set<String>?
    var favorites: [Int: String] = [:]
    var kind: SourceKind { connection.kind }
    var current: TermBook {
        get { books[selectedID]! }
        set { books[selectedID] = newValue }
    }
    var primary: TermBook { books[primaryID]! }
    var canPinSemester: Bool { kind == .school || kind == .web }
    var semesterPinned: Bool { canPinSemester && fixedSemester == true }

    func requestedSemester(_ id: Int, followingSchool: Bool = false) -> Int? {
        if id != primaryID { return id }
        return semesterPinned && !followingSchool ? id : nil
    }

    mutating func useSelectedSemester() {
        guard canPinSemester, books[selectedID] != nil else { return }
        primaryID = selectedID
        fixedSemester = true
        lastCheck = .distantPast
    }

    func widgetSnapshot(expired: Bool, now: Date = .now) -> WidgetSnapshot {
        var snapshot = WidgetSnapshot(
            agenda: primary.agenda, exams: exams, expired: expired, now: now, changes: primary.changes,
            teachers: preferences.widget && preferences.widgetTeachers,
            examSeats: preferences.widget && preferences.widgetExamSeats, synced: kind.syncs,
            failed: status == "error")
        if preferences.widget && preferences.widgetTasks { snapshot.tasks = WidgetTasks(assignments) }
        if preferences.widget { snapshot.style = preferences.widgetDisplay }
        return snapshot
    }

    init(_ imported: ImportedTerm, connection: Connection) {
        self.connection = connection
        student = imported.student
        primaryID = imported.term.id
        selectedID = primaryID
        books = [primaryID: TermBook(term: imported.term)]
        semesters = imported.semesters
        if !semesters.contains(where: { $0.id == primaryID }) { semesters.insert(imported.term.semester, at: 0) }
    }

    func validate() throws {
        guard books[selectedID] != nil, books[primaryID] != nil,
            books.allSatisfy({
                $0.key == $0.value.term.id && Campus.weekday($0.value.term.firstMonday) == 1
                    && (1...61).contains($0.value.term.weeks)
            })
        else {
            throw CampusError.invalid("本机课表校验失败，未覆盖原文件。")
        }
        try validateScheduleValues()
    }

    mutating func merge(_ value: ImportedTerm, primary: Bool, now: Date, followingSchool: Bool = false) throws
        -> [ScheduleChange]
    {
        if !student.code.isEmpty && !value.student.code.isEmpty && student.code != value.student.code {
            throw CampusError.invalid("返回的课表与当前账号不一致，已保留本机数据。请核对账号或更新登录会话。")
        }
        let id = value.term.id
        var changes: [ScheduleChange] = []
        if var book = books[id] {
            changes = try book.replace(value.term, now: now)
            books[id] = book
        } else {
            books[id] = TermBook(term: value.term)
        }
        refreshTaskCourses(in: id)
        if !value.semesters.isEmpty { semesters = value.semesters }
        for book in books.values where !semesters.contains(where: { $0.id == book.term.id }) {
            semesters.append(book.term.semester)
        }
        if primary && (!semesterPinned || followingSchool || primaryID == id) {
            if followingSchool { fixedSemester = nil }
            if selectedID == primaryID || followingSchool { selectedID = id }
            primaryID = id
            lastCheck = now
        }
        if !value.student.name.isEmpty { student.name = value.student.name }
        if !value.student.code.isEmpty { student.code = value.student.code }
        return changes
    }

    mutating func store(_ result: JSON, for request: AcademicRequest, now: Date = .now) throws {
        try request.validate(result)
        guard let key = request.cacheKey else { return }
        if let prior = cache[key] {
            if result["stale"].yes {
                throw CampusError.invalid("服务暂时未能从学校更新，正在使用本机记录。")
            }
            if let source = result["fetched_at"].date, let old = prior.value["fetched_at"].date, source < old {
                throw CampusError.invalid("返回的记录早于本机版本，已保留较新的数据。")
            }
        }
        if request == .notices, localNoticeReads != nil {
            localNoticeReads?.formIntersection(result["notices"].list.compactMap(Self.noticeKey))
        }
        if case .exams = request {
            guard result["exams"].isArray else { throw CampusError.invalid("考试数据格式异常。") }
            var index: [String: Exam] = [:]
            for row in result["exams"].list.compactMap(Exam.parse) {
                guard index[row.id] == nil || index[row.id] == row else {
                    throw CampusError.invalid("考试编号重复且场次不一致，已保留原记录。")
                }
                index[row.id] = row
            }
            let updated = Array(index.values)
            if updated.isEmpty && !result["exams"].list.isEmpty && exams.contains(where: { !$0.custom && $0.end > now }) {
                throw CampusError.invalid("未能确认新考试时间，暂时保留原提醒。")
            }
            exams = (exams.filter(\.custom) + updated).sorted { $0.start < $1.start }
        }
        cache[key] = AcademicCache(value: result, date: now)
    }

    var reminderPlan: [ReminderPlan] { Array(allReminders(at: .now).prefix(ReminderPlan.capacity)) }
    func allReminders(at now: Date) -> [ReminderPlan] {
        ReminderPlan.build(
            now: now, agenda: primary.agenda, exams: exams, tasks: locallyNotifiedTasks,
            preferences: preferences.reminders, limit: Int.max)
    }
    var needsNotifications: Bool {
        let settings = preferences.reminders
        return settings.classes || settings.exams || (settings.changes && kind.syncs)
            || ((settings.academics || settings.watchSelection) && (kind == .school || kind == .web))
            || !locallyNotifiedTasks.isEmpty
    }

    func supports(_ request: AcademicRequest) -> Bool {
        switch kind {
        case .school: request.schoolSupported
        case .web: true
        case .demo: request.cacheKey.map { cache[$0] != nil } ?? false
        default: false
        }
    }
}

extension TermBook {
    var termBounds: ClosedRange<Date> { term.range ?? (term.firstMonday...term.lastDay) }
}
