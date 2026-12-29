import Foundation

/// 查询默认使用常用学期。快捷指令不会读取学号、成绩、考试座位、教师或个人备注。
enum QuickLookups {
    case nextLesson, nextExam, today, tomorrow, day(Date), thisWeek, changes, pendingTasks

    func describe(_ book: Notebook?, at now: Date = .now) -> String {
        guard let book else { return "请先在南财课表中导入课表。" }
        let agenda = book.primary.agenda
        let prefix = book.kind == .demo ? "示例课表。" : ""
        let reminder =
            switch book.status {
            case "expired", "needs_rebind", "captcha": book.kind == .feed ? "当前为离线记录，请检查订阅。" : "当前为离线记录，请重新登录。"
            case "error": "上次刷新失败，结果来自本机记录。"
            default: ""
            }
        func daily(_ date: Date) -> String {
            let day = Campus.relative(date, now: now)
            guard book.primary.termBounds.contains(Campus.day(date)) else { return day + "不在常用学期的课表范围内。" }
            let list = agenda.on(date).map { item in
                let course = item.course
                return [course.clock.or(course.units).or("时间待定"), course.name, course.location].joinedNonempty("，")
            }
            return list.isEmpty ? day + "没有排课。" : day + "有 \(list.count) 次课。" + list.joined(separator: "。") + "。"
        }
        var result: String
        switch self {
        case .nextLesson:
            if let lesson = agenda.next(after: now), let start = lesson.start, let end = lesson.end {
                let day = Campus.relative(lesson.day, now: now)
                let time = lesson.isCurrent(now) ? "正在上课，\(Campus.clock(end)) 下课" : day + Campus.clock(start)
                result = [lesson.course.name, time, lesson.course.location].joinedNonempty("，") + "。"
            } else {
                result = "当前课表中没有接下来已定时间的课程。"
            }
            let untimed = agenda.on(now).filter { !$0.hasTime }.map(\.course.name)
            if !untimed.isEmpty { result += "今天时间待定的课有" + untimed.joined(separator: "、") + "。" }
        case .nextExam:
            if let exam = book.exams.pending(at: now).first {
                let time =
                    exam.phase(at: now) == .active
                    ? "正在考试，\(Campus.clock(exam.end)) 结束" : Campus.relative(exam.start, now: now) + Campus.clock(exam.start)
                result = [exam.name, time, exam.room].joinedNonempty("，") + "。"
            } else {
                result = "本机没有即将进行的考试。"
            }
        case .pendingTasks:
            let tasks = book.assignments.pendingTasks()
            let overdue = tasks.filter { $0.isOverdue(at: now) }.count
            let details = tasks.prefix(3).map { [$0.title, $0.dueText(at: now)].joinedNonempty("，") }
            let count = overdue == 0 ? "还有 \(tasks.count) 项待办。" : "还有 \(tasks.count) 项待办，\(overdue) 项逾期。"
            return prefix + (tasks.isEmpty ? "没有待完成的事项。" : count + details.joined(separator: "。") + "。")
        case .today: result = daily(now)
        case .tomorrow: result = daily(Campus.adding(1, to: now))
        case .day(let date): result = daily(date)
        case .thisWeek:
            let days = Campus.days(of: now).filter { book.primary.termBounds.contains($0) }
            guard !days.isEmpty else { return prefix + "本周不在常用学期的课表范围内。" + reminder }
            let counts = days.compactMap { day -> String? in
                let rows = agenda.on(day)
                return rows.isEmpty ? nil : "\(Campus.weekdayText(day)) \(rows.count) 次"
            }
            result = days.count == 7 ? "本周" : "本周已导入的 \(days.count) 天"
            result += counts.isEmpty ? "没有排课。" : "共 \(agenda.week(of:now).count) 次课，" + counts.joined(separator: "，") + "。"
        case .changes:
            var term = book.primary
            term.expireChanges(at: now)
            let unread = term.changes.sorted { $0.day < $1.day }
            let details = unread.prefix(3).map { row in
                let day = row.destination?.day ?? row.day
                let start = (row.destination ?? row.original)?.start.map { Campus.clock($0) } ?? ""
                return [Campus.relative(day, now: now) + start, row.name, row.kind, row.destination?.room ?? ""]
                    .joinedNonempty("，")
            }
            result = unread.isEmpty ? "常用学期没有未读的课表变动。" : "有 \(unread.count) 项未读课表变动。" + details.joined(separator: "。") + "。"
        }
        return prefix + result + reminder
    }
}

extension Assignment {
    static func shortcut(title: String, note: String?, due: Date?, remind: Bool, now: Date = .now) throws -> Assignment {
        let name = title.trimmed
        guard !name.isEmpty else { throw CampusError.invalid("请提供待办标题。") }
        let minute = due.map { Campus.at(Campus.minute($0), on: $0) }
        guard !remind || minute.map({ $0 > now }) == true else { throw CampusError.invalid("要在到期时提醒，请提供将来的截止时间。") }
        return Assignment(
            title: name, due: minute ?? Campus.day(now), note: note?.trimmed ?? "", remind: remind,
            dateMode: due == nil ? .undated : .timed)
    }
}
