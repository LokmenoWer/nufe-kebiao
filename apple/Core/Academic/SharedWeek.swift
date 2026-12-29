import Foundation

/// 分享预览仅使用这里挑选的字段，不把原始课表或账号交给分享扩展。
struct SharedWeek: Equatable, Sendable {
    struct Lesson: Equatable, Sendable {
        let name: String
        let time: String
        let room: String
        let color: UInt32
    }

    struct Day: Equatable, Sendable, Identifiable {
        let id: Date
        let lessons: [Lesson]
    }

    let label: String
    let monday: Date
    let days: [Day]
    let includesExams: Bool

    init(_ agenda: Agenda, date: Date, showRooms: Bool, includeCustom: Bool, exams: [Exam] = [], now: Date = .now) {
        let eligible = exams.pending(at: now).filter { Campus.monday($0.start) == Campus.monday(date) }
        includesExams = !eligible.isEmpty
        monday = Campus.monday(date)
        label = agenda.term.label(for: date)
        days = Campus.days(of: date).map { day in
            var rows = agenda.on(day).compactMap { meeting -> (Int, Lesson)? in
                let c = meeting.course
                guard includeCustom || !c.custom else { return nil }
                return (
                    c.startMinute ?? c.startUnit * 60,
                    Lesson(
                        name: c.name, time: c.clock.or(c.units).or("时间待定"),
                        room: showRooms ? c.room : "", color: meeting.color)
                )
            }
            for exam in eligible where Campus.day(exam.start) == day {
                let time =
                    Campus.clock(exam.start) + "–" + (Campus.day(exam.end) == day ? "" : "次日") + Campus.clock(exam.end)
                rows.append(
                    (
                        Campus.minute(exam.start),
                        Lesson(name: "考试 · " + exam.name, time: time, room: showRooms ? exam.room : "", color: 0xca5545)
                    ))
            }
            return Day(id: day, lessons: rows.sorted { $0.0 < $1.0 }.map { $0.1 })
        }
    }

    var count: Int { days.reduce(0) { $0 + $1.lessons.count } }
    var title: String { "周课表 · " + label }
    var filename: String { "南财课表-" + Campus.ymd(monday) }
}
