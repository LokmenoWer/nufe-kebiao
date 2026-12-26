import Foundation

/// 教学周、日期、提醒和导出的绝对时间一律按南京时间计算，与设备所在时区无关。
enum Campus {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = zone
        value.locale = Locale(identifier: "zh_CN")
        value.firstWeekday = 2
        return value
    }()
    static let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    static func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
    static func weekday(_ date: Date) -> Int { (calendar.component(.weekday, from: date) + 5) % 7 + 1 }
    static func weekdayText(_ date: Date) -> String { "周" + weekdays[weekday(date) - 1] }
    static func monday(_ date: Date) -> Date { adding(1 - weekday(date), to: day(date)) }
    static func adding(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }
    static func distance(_ from: Date, _ to: Date) -> Int {
        calendar.dateComponents([.day], from: day(from), to: day(to)).day ?? 0
    }
    static func week(_ date: Date, since first: Date) -> Int {
        distance(monday(first), monday(date)) / 7 + 1
    }
    static func days(of date: Date) -> [Date] {
        let start = monday(date)
        return (0..<7).map { adding($0, to: start) }
    }

    static func date(_ value: String) -> Date? {
        let fields = value.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0].count == 4,
            let y = Int(fields[0]), let m = Int(fields[1]), let d = Int(fields[2]),
            (1900...2199).contains(y), (1...12).contains(m), (1...31).contains(d),
            let result = calendar.date(from: DateComponents(year: y, month: m, day: d)),
            calendar.component(.day, from: result) == d
        else { return nil }
        return result
    }
    static func ymd(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    static func short(_ date: Date) -> String {
        "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
    }
    static func numeric(_ date: Date) -> String {
        "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
    }
    static func relative(_ date: Date, now: Date = .now) -> String {
        switch distance(now, date) {
        case -1: "昨天"
        case 0: "今天"
        case 1: "明天"
        case 2: "后天"
        default: short(date)
        }
    }

    static func minute(_ value: String) -> Int? {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count),
            let h = Int(fields[0]), let m = Int(fields[1]),
            (0..<24).contains(h), (0..<60).contains(m)
        else { return nil }
        if fields.count == 3, !(0..<60).contains(Int(fields[2]) ?? -1) { return nil }
        return h * 60 + m
    }
    static func minute(_ date: Date) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }
    static func at(_ minute: Int, on date: Date) -> Date {
        day(date).addingTimeInterval(Double(minute) * 60)
    }
    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    static func clock(_ date: Date) -> String { clock(minute(date)) }
    static func interval(_ start: Date, _ end: Date) -> String { "\(clock(start))–\(clock(end))" }
    static func stamp(_ date: Date) -> String { "\(numeric(date)) \(clock(date))" }

    static func remaining(to date: Date, now: Date) -> String {
        let minutes = max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
        if minutes < 60 { return "\(minutes) 分钟" }
        if minutes >= 24 * 60 { return "\(distance(now, date)) 天" }
        return "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func or(_ fallback: String) -> String { isEmpty ? fallback : self }
}

extension Collection where Element == String {
    func joinedNonempty(_ separator: String = " · ") -> String {
        filter { !$0.isEmpty }.joined(separator: separator)
    }
}
