import Foundation

/// 快捷指令只从现有课表读取结果。无需网络，不返回学号、成绩、考试座位或个人备注。
enum QuickLookups {
    case nextLesson, nextExam, today, pendingTasks

    func describe(_ book: Notebook?, at now: Date = .now) -> String {
        guard let book else { return "请先在南财课表中导入课表。" }
        let agenda = book.primary.agenda
        let prefix = book.kind == .demo ? "示例课表。" : ""
        let reminder = ["expired", "needs_rebind", "captcha"].contains(book.status) ? "当前为离线记录，请重新登录。" : ""
        let result: String
        switch self {
        case .nextLesson:
            if let lesson = agenda.next(after: now), let start = lesson.start, let end = lesson.end {
                let day = Campus.relative(lesson.day, now: now)
                let time = lesson.isCurrent(now) ? "正在上课，\(Campus.clock(end)) 下课" : day + Campus.clock(start)
                result = [lesson.course.name, time, lesson.course.location].joinedNonempty("，") + "。"
            } else {
                result = "当前课表中没有接下来已定时间的课程。"
            }
        case .nextExam:
            let future = book.exams.pending(at: now).first
            if let exam = future {
                let time =
                    exam.phase(at: now) == .active
                    ? "正在考试" : Campus.relative(exam.start, now: now) + Campus.clock(exam.start)
                result = [exam.name, time, exam.room].joinedNonempty("，") + "。"
            } else {
                result = "本机没有即将进行的考试。"
            }
        case .pendingTasks:
            let tasks = book.assignments.pendingTasks()
            let overdue = tasks.filter { $0.isOverdue(at: now) }.count
            let details = tasks.prefix(3).map { [$0.title, $0.dueText(at: now)].joinedNonempty("，") }
            let count = overdue == 0 ? "还有 \(tasks.count) 项待办。" : "还有 \(tasks.count) 项待办，\(overdue) 项逾期。"
            result = tasks.isEmpty ? "没有待完成的事项。" : count + details.joined(separator: "。") + "。"
        case .today:
            if !book.primary.termBounds.contains(Campus.day(now)) { return prefix + "今天不在已导入的课表范围内。" }
            let rows = agenda.on(now)
            let list = rows.map {
                [$0.course.clock.or($0.course.units), $0.course.name, $0.course.location].joinedNonempty("，")
            }
            result = list.isEmpty ? "今天没有排课。" : "今天有 \(list.count) 次课。" + list.joined(separator: "。") + "。"
        }
        return prefix + result + reminder
    }
}
