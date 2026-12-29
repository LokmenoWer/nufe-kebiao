import Foundation

struct MergeOptions: Equatable, Sendable {
    var tasks = true
    var exams = true
    var courses = true
    var notes = true
    var favorites = true
    var missingTerms = false
    var display: PersonalArchive.Display?
    var target: [Int: Int] = [:]
}

struct MergeReport: Equatable, Sendable {
    var assignments = 0
    var exams = 0
    var additions = 0
    var annotations = 0
    var favorites = 0
    var terms = 0
    var previousDisplay: PersonalArchive.Display?
    var skipped = 0
    var unlinked = 0
    var unresolved: [Int] = []
    var mapping: [Int: Int] = [:]
    var count: Int { assignments + exams + additions + annotations + favorites + terms + (previousDisplay == nil ? 0 : 1) }
}

extension Notebook {
    /// 按开学日期和学期编号优先匹配。一对多、多对一都不能隐式复制或覆盖。
    func targets(for source: Term) -> [Term] {
        books.values.map(\.term).filter { $0.firstMonday == source.firstMonday && $0.range == nil }
            .sorted { $0.id < $1.id }
    }

    func merging(_ archive: Notebook, options: MergeOptions) -> (Notebook, MergeReport) {
        var next = self
        var report = MergeReport()
        var occupied = Set<Int>()
        let entries = archive.books.values.sorted { $0.term.id < $1.term.id }
        let dates = Dictionary(grouping: entries, by: \.term.firstMonday)
        var desired: [Int: Int] = [:]
        for item in entries {
            let key = item.term.id
            let matches = targets(for: item.term)
            if let specified = options.target[key] {
                if matches.contains(where: { $0.id == specified }) { desired[key] = specified }
            } else if matches.contains(where: { $0.id == key }) {
                desired[key] = key
            } else if matches.count == 1 && dates[item.term.firstMonday]?.count == 1 {
                desired[key] = matches[0].id
            }
        }
        let repeated = Dictionary(grouping: desired.values, by: { $0 })
        for source in entries {
            let from = source.term.id
            let target = desired[from]
            let hasMatches = !targets(for: source.term).isEmpty
            if let target, repeated[target]?.count == 1, occupied.insert(target).inserted {
                report.mapping[from] = target
            } else if !hasMatches, source.term.range == nil, localTerms, options.missingTerms, options.courses,
                options.target[from] == nil, next.books.count < 150,
                let unused = (1...151).first(where: { next.books[$0] == nil })
            {
                let newID = next.books[from] == nil ? from : unused
                var term = source.term
                term.semester = Semester(id: newID, name: source.term.name)
                next.books[newID] = TermBook(term: term)
                report.mapping[from] = newID
                occupied.insert(newID)
                report.terms += 1
            }
            guard let to = report.mapping[from], var destination = next.books[to] else {
                report.unresolved.append(from)
                report.skipped +=
                    (options.courses ? source.additions.count : 0)
                    + (options.notes ? source.notes.count + source.colors.count : 0)
                continue
            }
            if options.courses {
                var known = Set((destination.term.courses + destination.additions).map(\.id))
                for course in source.additions {
                    guard (course.weeks.max() ?? 1) <= destination.term.weeks, known.insert(course.id).inserted else {
                        report.skipped += 1
                        continue
                    }
                    destination.additions.append(course)
                    report.additions += 1
                }
            }
            if options.notes {
                let known = Set((destination.term.courses + destination.additions).map(\.identity))
                for (key, note) in source.notes {
                    guard destination.notes[key] == nil, known.contains(key) else { report.skipped += 1; continue }
                    destination.notes[key] = note
                    report.annotations += 1
                }
                for (key, tint) in source.colors {
                    guard destination.colors[key] == nil, known.contains(key) else { report.skipped += 1; continue }
                    destination.colors[key] = tint
                    report.annotations += 1
                }
            }
            next.books[to] = destination
        }
        if report.terms > 0 { next.reorderLocalTerms() }
        if options.tasks {
            var known = Set(assignments.map(\.id))
            known.formUnion((removedTasks ?? []).map(\.task.id))
            for var task in archive.assignments {
                guard taskList?.links[task.id] == nil, known.insert(task.id).inserted else { report.skipped += 1; continue }
                task.remind = false
                if let link = task.course {
                    task.course = nil
                    if let target = report.mapping[link.term], let term = next.books[target],
                        let course = (term.term.courses + term.additions).first(where: { $0.identity == link.identity })
                    {
                        task.course = TaskCourse(course, term: target)
                    } else {
                        report.unlinked += 1
                    }
                }
                next.assignments.append(task)
                report.assignments += 1
            }
        }
        if options.exams {
            var known = Set(exams.map(\.id))
            for exam in archive.exams where exam.custom {
                guard known.insert(exam.id).inserted else { report.skipped += 1; continue }
                next.exams.append(exam)
                report.exams += 1
            }
        }
        if options.favorites {
            for (key, name) in archive.favorites {
                guard next.favorites[key] == nil else { report.skipped += 1; continue }
                next.favorites[key] = name
                report.favorites += 1
            }
        }
        if let display = options.display {
            let original = PersonalArchive.Display(preferences)
            display.apply(to: &next.preferences)
            if original != PersonalArchive.Display(next.preferences) { report.previousDisplay = original }
        }
        return (next, report)
    }

    @discardableResult
    mutating func mergePersonalItems(from archive: Notebook) -> Int {
        let (result, report) = merging(archive, options: MergeOptions())
        self = result
        return report.count
    }
}
