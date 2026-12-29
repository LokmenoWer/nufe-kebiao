import Foundation

extension AcademicRequest.FreeQuery {
    func validate() throws {
        guard let day = Campus.date(date), Campus.ymd(day) == date, campus > 0, (0...10000).contains(seats),
            (type ?? 1) > 0
        else { throw CampusError.invalid("请检查日期、校区、教室类型与人数。") }
        guard weeks.count <= 60, weekdays.count <= 7, weeks.allSatisfy({ (1...60).contains($0) }),
            weekdays.allSatisfy({ (1...7).contains($0) }), weeks.isEmpty == weekdays.isEmpty
        else {
            throw CampusError.invalid("按周次查询时请选择有效周次和星期。")
        }
        if start != nil || end != nil {
            guard let start, let end, start >= 0, end < 1440, start < end, units.isEmpty else {
                throw CampusError.invalid("请在同一天内选择起止时间，结束时间须晚于开始时间。")
            }
        } else {
            guard (1...13).contains(units.count), units.allSatisfy({ (1...13).contains($0) }) else {
                throw CampusError.invalid("请选择有效节次。")
            }
        }
    }

    var summary: String {
        let days =
            weeks.isEmpty
            ? date
            : "第 \(Course.weekText(weeks)) 周 · "
                + weekdays.filter { (1...7).contains($0) }
                .map { "周" + Campus.weekdays[$0 - 1] }.joined(separator: "、")
        if let start, let end { return days + " · " + Campus.clock(start) + "–" + Campus.clock(end) }
        return days + " · 第 \(Course.weekText(units)) 节"
    }

    var schoolPayload: JSON {
        var segment: [String: JSON] = [
            "startTime": .string(start.map(Campus.clock) ?? ""), "endTime": .string(end.map(Campus.clock) ?? ""),
            "units": .array(units.map { .string(String($0)) }),
        ]
        if weeks.isEmpty {
            segment["startDateTime"] = .string(date)
            segment["endDateTime"] = .string(date)
        } else {
            segment["weeks"] = .array(weeks.map { .string(String($0)) })
            segment["weekdays"] = .array(weekdays.map(JSON.int))
        }
        var body: [String: JSON] = [
            "buildingId": "", "campusId": .int(campus), "roomId": "", "hasDataPermission": false,
            "seatsForLessonGte": seats > 0 ? .int(seats) : "", "dateTimeSegmentCmd": .object(segment),
        ]
        if let type { body["roomType"] = .int(type) }
        return .object(body)
    }
}

struct CampusPeriod: Identifiable, Equatable, Sendable {
    let id: Int
    let start: Int
    let end: Int
    let estimated: Bool
    var clock: String { Campus.clock(start) + "–" + Campus.clock(end) }
    static func list(options: JSON?, courses: [Course] = []) -> [Self] {
        let items = options?["units"].list ?? []
        var byID: [Int: JSON] = [:]
        for item in items {
            guard let id = item["value"].int, (1...13).contains(id) else { continue }
            byID[id] = item
        }
        let ids = byID.isEmpty ? Array(1...13) : byID.keys.sorted()
        return ids.compactMap { id in
            if let text = byID[id]?["time"].text,
                let match = text.matches(#"(\d{1,2}:\d\d)\s*[~～至—–-]\s*(\d{1,2}:\d\d)"#, limit: 1).first,
                let start = Campus.minute(match[1]), let end = Campus.minute(match[2]), end > start
            {
                return CampusPeriod(id: id, start: start, end: end, estimated: false)
            }
            let first = courses.first { !$0.custom && $0.startUnit == id && $0.startMinute != nil }?.startMinute
            let last = courses.first { !$0.custom && $0.endUnit == id && $0.endMinute != nil }?.endMinute
            let baseline = MobileRecords.periods[id - 1]
            if let first, let last, last > first { return CampusPeriod(id: id, start: first, end: last, estimated: false) }
            return CampusPeriod(id: id, start: baseline.0, end: baseline.1, estimated: true)
        }
    }
}
