import Foundation

extension Notebook {
    /// 以学期和课程身份关联，课次调动、教务刷新和自建课程改名都不依赖标题前缀。
    mutating func refreshTaskCourses(in termID: Int) {
        guard let term = books[termID] else { return }
        let courses = term.term.courses + term.additions
        let names = Dictionary(courses.map { ($0.identity, $0.name) }, uniquingKeysWith: { first, _ in first })
        updateLinks { link in
            guard link.term == termID, let name = names[link.identity] else { return link }
            var updated = link
            updated.name = name
            return updated
        }
    }

    mutating func removeCustomCourse(_ course: Course) {
        guard course.custom, current.additions.contains(where: { $0.id == course.id }) else { return }
        current.additions.removeAll { $0.id == course.id }
        current.notes[course.identity] = nil
        current.colors[course.identity] = nil
        let term = selectedID
        updateLinks { link in link.term == term && link.identity == course.identity ? nil : link }
    }

    /// 删除同一课程的一个课次保留稳定标识，最后一次才按整门课清理。
    @discardableResult
    mutating func removeOccurrence(_ meeting: Meeting, term: Int) -> Bool {
        guard term == selectedID, meeting.course.custom,
            let index = current.additions.firstIndex(where: { $0.id == meeting.course.id })
        else { return false }
        let week = current.term.week(meeting.day)
        let course = current.additions[index]
        guard course.weekday == Campus.weekday(meeting.day), course.weeks.contains(week) else { return false }
        if course.weeks.count == 1 {
            removeCustomCourse(course)
        } else {
            current.additions[index].weeks.removeAll { $0 == week }
        }
        return true
    }

    /// 仅在用户确认后移除补排，迁移个人数据；已有教务配色和备注优先。
    @discardableResult
    mutating func adoptPublished(_ local: Course, term: Int, expected: [Course]) -> Bool {
        guard selectedID == term, local.custom, current.additions.contains(local),
            let source = local.waitingSource, let official = expected.first,
            source.published(in: current.term) == expected
        else { return false }
        let old = local.identity
        let new = official.identity
        if let original = current.notes[old], !original.isEmpty {
            let existing = current.notes[new] ?? ""
            if existing != original { current.notes[new] = [existing, original].joinedNonempty("\n") }
        }
        if current.colors[new] == nil { current.colors[new] = current.colors[old] ?? local.tint }
        let target = TaskCourse(official, term: term)
        updateLinks { $0.term == term && $0.identity == old ? target : $0 }
        removeCustomCourse(local)
        return true
    }

    mutating func unlinkTasks(from term: Int) {
        updateLinks { $0.term == term ? nil : $0 }
    }

    private mutating func updateLinks(_ transform: (TaskCourse) -> TaskCourse?) {
        for index in assignments.indices {
            if let link = assignments[index].course { assignments[index].course = transform(link) }
        }
        if let removedTasks {
            for (i, entry) in removedTasks.enumerated() {
                if let link = entry.task.course { self.removedTasks?[i].task.course = transform(link) }
            }
        }
    }

    func nextMeeting(for course: TaskCourse, at now: Date) -> Meeting? {
        guard let entry = books[course.term] else { return nil }
        let local = entry.additions.first { $0.identity == course.identity }
        let published = local?.waitingSource?.published(in: entry.term).first
        let covered = local?.coveredWeeks(in: entry.term) ?? []
        return entry.agenda.meetings.first { row in
            guard (row.start ?? row.day) > now else { return false }
            if row.course.identity == course.identity { return true }
            guard let local, row.course.identity == published?.identity else { return false }
            return row.course.weekday == local.weekday && row.course.startMinute == local.startMinute
                && row.course.endMinute == local.endMinute && covered.contains(entry.term.week(row.day))
        }
    }
}

struct TaskScope: Equatable, Sendable {
    var courseID: String?
    var priority: TaskPriority?
    var timing: TaskDateMode?
    var active: Bool { courseID != nil || priority != nil || timing != nil }

    func includes(_ item: Assignment, matching needle: String) -> Bool {
        if let priority, item.priority != priority { return false }
        if let timing, item.timing != timing { return false }
        if let courseID, (item.course?.id ?? "") != courseID { return false }
        return needle.isEmpty
            || [item.title, item.note, item.course?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}
