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
            if let id = lesson["id"].int, term.courses.contains(where: { $0.lessonID == id }) { return false }
            return !term.courses.contains { $0.name == lesson["course_name"].text }
        }
        partial = result["partial"].yes || missing || term.courses.count < result["activities"].list.count
        agenda = Agenda(term)
    }

    func unoccupied(_ day: Date, comparing other: Agenda? = nil) -> [Int]? {
        let occupied = agenda.on(day) + (other?.on(day) ?? [])
        guard !partial, occupied.allSatisfy({ $0.course.startUnit > 0 }) else { return nil }
        return (1...13).filter { unit in
            !occupied.contains { $0.course.startUnit <= unit && unit <= $0.course.endUnit }
        }
    }
}
