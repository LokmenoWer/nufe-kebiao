import Foundation

enum CourseColors {
    // 和 app/widget.py、网页按课程名分配相同的首选色。
    static let palette: [UInt32] = [
        0x4b63e0, 0x0f8b8d, 0x2f9e44, 0xe8590c, 0xae3ec9, 0x1971c2, 0xc2255c,
        0x5c940d, 0xe67700, 0x6741d9, 0x0b7285, 0xd9480f, 0x087f5b, 0xa61e4d,
        0x3b5bdb, 0x1098ad, 0x74b816, 0xf08c00, 0x9c36b5, 0x495057,
    ]

    static let names = [
        "靛蓝", "青绿", "草绿", "橘红", "兰紫", "湖蓝", "玫红",
        "橄榄绿", "橙黄", "紫罗兰", "孔雀蓝", "朱红", "松绿", "酒红",
        "宝蓝", "青蓝", "黄绿", "琥珀", "葡萄紫", "石墨灰",
    ]

    static func name(_ value: UInt32) -> String {
        if let index = palette.firstIndex(of: value), index < names.count { return names[index] }
        return String(format: "#%06X", value & 0xffffff)
    }

    static func rgb(_ red: Float, _ green: Float, _ blue: Float) -> UInt32 {
        func byte(_ channel: Float) -> UInt32 {
            guard channel.isFinite else { return 0 }
            return UInt32((min(1, max(0, channel)) * 255).rounded())
        }
        return (byte(red) << 16) | (byte(green) << 8) | byte(blue)
    }

    /// 实色底上按相对亮度选择对比度较高的黑字或白字。课表使用用户选色，包含白色和浅黄。
    static func darkText(on value: UInt32) -> Bool {
        func intensity(_ shift: Int) -> Double {
            let c = Double((value >> shift) & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let light = 0.2126 * intensity(16) + 0.7152 * intensity(8) + 0.0722 * intensity(0)
        return (light + 0.05) / 0.05 > 1.05 / (light + 0.05)
    }

    static func map(_ names: [String]) -> [String: UInt32] {
        var result: [String: UInt32] = [:]
        var taken = Set<Int>()
        for name in Set(names).sorted() {
            let hash = name.unicodeScalars.reduce(UInt32(2166136261)) { ($0 ^ $1.value) &* 16777619 }
            var index = Int(hash) % palette.count
            if taken.count < palette.count {
                while taken.contains(index) { index = (index + 1) % palette.count }
            }
            result[name] = palette[index]
            taken.insert(index)
        }
        return result
    }
}

struct Semester: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let name: String
}

struct Course: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var teachers = ""
    var room = ""
    var campus = ""
    var weekday: Int
    var weeks: [Int]
    var startUnit: Int
    var endUnit: Int
    var startMinute: Int?
    var endMinute: Int?
    var lessonID: Int?
    var code = ""
    var studentCount: Int?
    var credits = ""
    var remark = ""
    var custom = false
    var tint: UInt32?
    var waitingSource: UnscheduledCourse?

    var periods: ClosedRange<Int>? {
        startUnit > 0 && endUnit >= startUnit ? startUnit...endUnit : nil
    }

    var units: String {
        guard startUnit > 0 else { return "" }
        return startUnit == endUnit ? "第 \(startUnit) 节" : "第 \(startUnit)–\(endUnit) 节"
    }
    var clock: String {
        guard let startMinute, let endMinute, endMinute > startMinute else { return "" }
        return "\(Campus.clock(startMinute))–\(Campus.clock(endMinute))"
    }
    var identity: String {
        if custom { return "local-\(id)" }
        if let lessonID { return "lesson-\(lessonID)" }
        return [name, code].joinedNonempty()
    }
    var summary: String { [room, teachers].joinedNonempty() }
    var location: String { [campus, room].joinedNonempty(" ") }

    static func weekText(_ weeks: [Int]) -> String {
        let values = Set(weeks).sorted()
        var ranges: [String] = []
        var start = 0
        while start < values.count {
            var end = start
            while end + 1 < values.count, values[end + 1] == values[end] + 1 { end += 1 }
            ranges.append(start == end ? "\(values[start])" : "\(values[start])–\(values[end])")
            start = end + 1
        }
        return ranges.joined(separator: "、")
    }
}

/// 教务或文件提供了课程，但还没有可定位的周次或节次。
struct UnscheduledCourse: Codable, Hashable, Sendable {
    var name: String
    var code: String
    var teachers: String
    var lessonID: Int?
    var reason: String
    var weekday: Int?
    var weeks: [Int]?
    var startUnit: Int?
    var endUnit: Int?
    var startMinute: Int?
    var endMinute: Int?
    var location: String?
}

struct Term: Codable, Hashable, Sendable, Identifiable {
    var semester: Semester
    var firstMonday: Date
    var weeks: Int
    var courses: [Course]
    var updated: Date
    var range: ClosedRange<Date>?  // 两周订阅只在服务器明确返回的日期内显示
    var unscheduled: [UnscheduledCourse]?
    var waiting: [UnscheduledCourse] { unscheduled ?? [] }
    var id: Int { semester.id }
    var name: String { semester.name }
    var lastDay: Date { Campus.adding(weeks * 7 - 1, to: firstMonday) }
    func week(_ day: Date) -> Int { Campus.week(day, since: firstMonday) }
    func monday(_ week: Int) -> Date { Campus.adding((week - 1) * 7, to: firstMonday) }

    func label(for date: Date) -> String {
        let n = week(date)
        if n < 1 { return "开学前" }
        if n > weeks { return "学期结束" }
        return "第 \(n) 周"
    }

    func closestDay(to date: Date) -> Date {
        let bounds = range ?? firstMonday...lastDay
        return min(max(Campus.day(date), bounds.lowerBound), bounds.upperBound)
    }
}

struct Meeting: Identifiable, Hashable, Sendable {
    var course: Course
    var day: Date
    var color: UInt32
    var start: Date? { course.startMinute.map { Campus.at($0, on: day) } }
    var end: Date? { course.endMinute.map { Campus.at($0, on: day) } }
    var hasTime: Bool { !course.clock.isEmpty }
    var id: String { "\(course.id)-\(Int(day.timeIntervalSince1970))" }

    func isCurrent(_ date: Date) -> Bool {
        phase(at: date) == .active
    }
    func overlaps(_ other: Meeting) -> Bool {
        guard day == other.day, id != other.id else { return false }
        if let start, let end, let b = other.start, let e = other.end { return start < e && b < end }
        return course.startUnit > 0 && other.course.startUnit > 0 && course.startUnit <= other.course.endUnit
            && other.course.startUnit <= course.endUnit
    }
}

struct Exam: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var start: Date
    var end: Date
    var room = ""
    var seat = ""
    var kind = "考试"
    var custom = false

    var detail: String { [room, seat.isEmpty ? "" : "\(seat) 号座"].joinedNonempty() }
}

struct Assignment: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var due: Date
    var note = ""
    var done = false
    var remind = false
    var dateMode: TaskDateMode?
    var priorityValue: TaskPriority?
    var course: TaskCourse?
}

struct Agenda: Sendable {
    let term: Term
    let meetings: [Meeting]
    let byDay: [Date: [Meeting]]
    let colors: [String: UInt32]

    init(_ term: Term, additions: [Course] = [], tints: [String: UInt32] = [:]) {
        self.term = term
        let all = term.courses + additions
        let colors = CourseColors.map(all.map(\.name))
        self.colors = colors
        var rows: [Meeting] = []
        for course in all {
            let tint = tints[course.identity] ?? course.tint ?? colors[course.name] ?? CourseColors.palette[0]
            let covered = course.coveredWeeks(in: term)
            for week in course.weeks where !covered.contains(week) {
                let date = Campus.adding((week - 1) * 7 + course.weekday - 1, to: term.firstMonday)
                let row = Meeting(course: course, day: date, color: tint)
                rows.append(row)
            }
        }
        meetings = rows.sorted { a, b in
            if a.day != b.day { return a.day < b.day }
            // 缺钟点时只用节次作为排序线索，不给提醒或小组件虚构上课时间。
            let m = a.course.startMinute ?? (420 + a.course.startUnit * 60)
            let n = b.course.startMinute ?? (420 + b.course.startUnit * 60)
            if m != n { return m < n }
            if a.course.startUnit != b.course.startUnit { return a.course.startUnit < b.course.startUnit }
            return a.course.name < b.course.name
        }
        byDay = Dictionary(grouping: meetings, by: \.day)
    }

    func on(_ date: Date) -> [Meeting] { byDay[Campus.day(date)] ?? [] }
    func week(of date: Date) -> [Meeting] { Campus.days(of: date).flatMap(on) }
    func next(after date: Date) -> Meeting? {
        let today = Campus.day(date)
        return meetings.first { $0.day >= today && $0.hasTime && ($0.end ?? .distantPast) > date }
    }
    func focus(on day: Date, at now: Date) -> Meeting? {
        let today = Campus.day(now)
        let local = on(day)
        guard Campus.day(day) == today else { return local.first }
        if let current = local.first(where: { $0.isCurrent(now) }) { return current }
        if let later = local.first(where: { $0.hasTime && ($0.start ?? .distantPast) > now }) { return later }
        if let untimed = local.first(where: { !$0.hasTime }) { return untimed }
        return next(after: now)
    }

    func conflicts(with row: Meeting) -> [Meeting] { on(row.day).filter(row.overlaps) }
    var names: [String] { colors.keys.sorted() }
}
