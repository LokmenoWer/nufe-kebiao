import Foundation

/// 只读课表沿用当前学期校历，隔离颜色和课程标识，避免读写个人备注。
struct ReferenceSchedule: Sendable {
    let agenda: Agenda
    let initialWeek: Int
    let partial: Bool

    init(_ result: JSON, base: Term, now: Date = .now) throws {
        var term = base
        term.courses = try TimetableImport.courses(result["activities"])
        term.weeks = max(term.weeks, term.courses.flatMap(\.weeks).max() ?? 1)
        let preferred = result["current_week"].int ?? term.week(now)
        initialWeek = (1...term.weeks).contains(preferred) ? preferred : term.courses.flatMap(\.weeks).min() ?? 1
        let missing = result["lessons"].list.contains { lesson in
            if let id = lesson["id"].int, term.courses.contains(where: { $0.lessonID != nil }) {
                return !term.courses.contains { $0.lessonID == id }
            }
            return !term.courses.contains { $0.name == lesson["course_name"].text }
        }
        partial = result["partial"].yes || missing || term.courses.count < result["activities"].list.count
        agenda = Agenda(term)
    }

    /// 仅对有排课依据的周表计算空档。节次与钟点都参与比较，避免漏掉自定时间和跨午夜的考试。
    func unoccupied(
        _ day: Date, comparing other: Agenda? = nil, exams: [Exam] = [],
        periods: [CampusPeriod] = CampusPeriod.list(options: nil)
    ) -> [Int]? {
        guard !partial, !agenda.meetings.isEmpty, agenda.term.closestDay(to: day) == Campus.day(day),
            !periods.isEmpty
        else { return nil }
        if let other, other.term.id != agenda.term.id || other.term.closestDay(to: day) != Campus.day(day) { return nil }
        let occupied = agenda.on(day) + (other?.on(day) ?? [])
        guard occupied.allSatisfy({ $0.course.periods != nil || ($0.start != nil && $0.end != nil) }) else { return nil }
        return periods.compactMap { period in
            let start = Campus.at(period.start, on: day), end = Campus.at(period.end, on: day)
            if exams.contains(where: { $0.start < end && start < $0.end }) { return nil }
            for item in occupied {
                if item.course.periods?.contains(period.id) == true { return nil }
                if let a = item.start, let b = item.end, a < end && start < b { return nil }
            }
            return period.id
        }
    }
}
