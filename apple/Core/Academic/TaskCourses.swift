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
        books[course.term]?.agenda.meetings.first {
            $0.course.identity == course.identity && ($0.start ?? $0.day) > now
        }
    }
}
