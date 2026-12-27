import Foundation

struct ScheduleChange: Hashable, Codable, Identifiable, Sendable {
    var day: Date
    var name: String
    var before: String
    var after: String
    // 显示文案可能包含教师和私人备注，不能直接交给桌面。旧归档缺少这两个字段仍可解码。
    var original: Placement?
    var destination: Placement?

    struct Placement: Hashable, Codable, Sendable {
        var day: Date
        var room: String
        var start: Int?
        var end: Int?
        var units: ClosedRange<Int>?

        init(day: Date, room: String, start: Int?, end: Int?, units: ClosedRange<Int>? = nil) {
            self.day = day
            self.room = room
            self.start = start
            self.end = end
            self.units = units
        }

        init(_ meeting: Meeting) {
            let course = meeting.course
            self.init(
                day: meeting.day, room: course.room, start: course.startMinute, end: course.endMinute,
                units: course.periods)
        }
    }
    var id: String { [Campus.ymd(day), name, before, after].joined(separator: "|") }
    var kind: String { before.isEmpty ? "新增" : after.isEmpty ? "停课" : "调课" }
    var detail: String { [before, after].joinedNonempty(" → ") }

    private struct Slot: Hashable {
        var day: Date
        var subject: String
        var time: String
        var location: String
        var teacher: String
        var remark: String
        var name: String
        var placement: Placement

        init(_ meeting: Meeting) {
            day = meeting.day
            subject = meeting.course.identity
            name = meeting.course.name
            time = meeting.course.clock.or(meeting.course.units)
            location = meeting.course.location
            teacher = meeting.course.teachers
            remark = meeting.course.remark
            placement = Placement(meeting)
        }
        var description: String { [Campus.numeric(day), time, location].joinedNonempty(" ") }
    }

    /// 比较真正落到某天的课次，避免拆分周次、换行和重新生成的 UUID 造成假调课。
    static func compare(_ old: Term, _ new: Term, after date: Date) -> [ScheduleChange] {
        guard old.id == new.id, old.range == nil, new.range == nil else { return [] }
        let from = Campus.day(date)
        let original = Set(Agenda(old).meetings.filter { $0.day >= from }.map(Slot.init))
        let current = Set(Agenda(new).meetings.filter { $0.day >= from }.map(Slot.init))
        let removed = original.subtracting(current).sorted { ($0.day, $0.time, $0.name) < ($1.day, $1.time, $1.name) }
        var added = Dictionary(grouping: current.subtracting(original), by: \.subject)
        var changes: [ScheduleChange] = []
        for row in removed {
            let candidates = added[row.subject] ?? []
            // 同一天的调时 / 调教室优先，其次同一教学班最近的移动。
            let replacement = candidates.min { a, b in
                (abs(a.day.timeIntervalSince(row.day)), a.time, a.location) < (
                    abs(b.day.timeIntervalSince(row.day)), b.time, b.location
                )
            }
            if let target = replacement {
                added[row.subject]?.removeAll { $0 == target }
                let teacher = row.teacher != target.teacher
                let remark = row.remark != target.remark
                func describe(_ value: Slot) -> String {
                    [value.description, teacher ? value.teacher : "", remark ? value.remark.or("无备注") : ""].joinedNonempty()
                }
                changes.append(
                    Self(
                        day: target.day, name: target.name, before: describe(row), after: describe(target),
                        original: row.placement, destination: target.placement))
            } else {
                changes.append(
                    Self(day: row.day, name: row.name, before: row.description, after: "", original: row.placement))
            }
        }
        for row in added.values.joined() {
            changes.append(
                Self(day: row.day, name: row.name, before: "", after: row.description, destination: row.placement))
        }
        return changes.sorted { $0.id < $1.id }
    }
}
