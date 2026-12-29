import Foundation

/// 菜单栏默认看今天与接下来的安排。切换日期后只看该天，避免把另一日的考试或待办放在所选日期下。
struct MenuDay {
    let date: Date
    let today: Bool
    let lessons: [Meeting]
    let next: Meeting?
    let exams: [Exam]
    let tasks: [Assignment]
    let totalPending: Int

    init(_ book: Notebook, selection: Date?, now: Date) {
        let date = Campus.day(selection ?? now)
        let current = date == Campus.day(now)
        let agenda = book.primary.agenda
        let future = current ? agenda.next(after: now) : nil
        let exams = book.exams.pending(at: now)
        let onDay = exams.filter { $0.shows(on: date, at: now) }
        let pending = book.assignments.pendingTasks()
        self.date = date
        today = current
        lessons = agenda.on(date)
        next = future?.day == date ? nil : future
        self.exams = current && onDay.isEmpty ? Array(exams.prefix(1)) : onDay
        totalPending = pending.count
        tasks = current ? pending : pending.filter { $0.day == date }
    }
}
