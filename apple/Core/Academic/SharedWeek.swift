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

    init(_ agenda: Agenda, date: Date, showRooms: Bool, includeCustom: Bool) {
        monday = Campus.monday(date)
        label = agenda.term.label(for: date)
        days = Campus.days(of: date).map { day in
            let rows = agenda.on(day).compactMap { meeting -> Lesson? in
                let c = meeting.course
                guard includeCustom || !c.custom else { return nil }
                return Lesson(
                    name: c.name, time: c.clock.or(c.units).or("时间待定"),
                    room: showRooms ? c.room : "", color: meeting.color)
            }
            return Day(id: day, lessons: rows)
        }
    }

    var count: Int { days.reduce(0) { $0 + $1.lessons.count } }
    var title: String { "周课表 · " + label }
    var filename: String { "南财课表-" + Campus.ymd(monday) }
}
