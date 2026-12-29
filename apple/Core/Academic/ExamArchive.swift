import Foundation

/// 不根据月份猜测学期。优先用教务明确分组和校历，不能确定时保留在单独的分区。
struct ExamArchive {
    struct Group: Identifiable {
        let id: Int?
        let name: String
        let exams: [Exam]
    }
    let groups: [Group]
    let undated: [JSON]

    init(book: Notebook, all: Bool, query: String = "", day: Date? = nil, now: Date) {
        let data = book.cache["exams"]?.value ?? .null
        let q = query.trimmed
        let start = day.map(Campus.day)
        let range = start.map { $0..<Campus.adding(1, to: $0) }
        func matches(_ fields: [String]) -> Bool {
            q.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(q) }
        }
        let rows = (all ? book.exams.sorted { $0.start > $1.start } : book.exams.pending(at: now))
            .filter { exam in range.map { exam.start < $0.upperBound && exam.end > $0.lowerBound } ?? true }
            .filter { matches([$0.name, $0.kind, $0.room, $0.seat, Campus.ymd($0.start)]) }
        undated = data["exams"].list.filter { row in
            guard Exam.parse(row) == nil,
                matches([row["course"].text, row["type"].text, row["time"].text, row["room"].text])
            else { return false }
            let raw = row["date"].text.or(String(row["time"].text.prefix(10)))
            if let start, Campus.date(raw) != start { return false }
            if all { return true }
            if let day = Campus.date(raw), day < Campus.day(now) { return false }
            return !row["finished"].yes
        }
        guard all else {
            groups = rows.isEmpty ? [] : [Group(id: nil, name: "近期考试", exams: rows)]
            return
        }
        var names = Dictionary(book.semesters.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var spans = book.books.mapValues(\.termBounds)
        var specified: [String: Int] = [:]
        for term in book.semesters {
            if let dates = book.cache["academic/calendar.\(term.id)"]?.value,
                let a = Campus.date(dates["start"].text), let b = Campus.date(dates["end"].text), b >= a
            {
                spans[term.id] = a...b
            }
        }
        for group in data["semester_groups"].list {
            guard let id = group["semester_id"].int else { continue }
            names[id] = group["semester_name"].text.or(names[id] ?? "学期 \(id)")
            if let a = Campus.date(group["start_date"].text), let b = Campus.date(group["end_date"].text), b >= a {
                spans[id] = a...b
            }
            for exam in group["exams"].list.compactMap(Exam.parse) { specified[exam.id] = id }
        }
        let unmatched = Set(data["ungrouped_exams"].list.compactMap { Exam.parse($0)?.id })
        let records = Dictionary(grouping: rows) { exam -> Int? in
            if !exam.custom {
                if let id = specified[exam.id] { return id }
                if unmatched.contains(exam.id) { return nil }
            }
            let valid = spans.filter { $0.value.contains(Campus.day(exam.start)) }
            return valid.count == 1 ? valid.first?.key : nil
        }
        groups = records.map { key, exams in
            Group(id: key, name: key.flatMap { names[$0] } ?? "未匹配学期", exams: exams)
        }.sorted {
            if $0.id == nil || $1.id == nil { return $0.id != nil }
            return ($0.exams.first?.start ?? .distantPast) > ($1.exams.first?.start ?? .distantPast)
        }
    }
}

extension Exam {
    var timeText: String {
        let endClock = Campus.day(end) == Campus.day(start) ? Campus.clock(end) : Campus.ymd(end) + " " + Campus.clock(end)
        return [Campus.ymd(start), Campus.weekdayText(start), Campus.clock(start) + "–" + endClock].joinedNonempty(" ")
    }

    func course(in book: Notebook) -> TaskCourse? {
        let term = book.current
        guard term.termBounds.contains(Campus.day(start)) else { return nil }
        let matches = (term.term.courses + term.additions).filter { $0.name == name }
        guard let first = matches.first, Set(matches.map(\.identity)).count == 1 else { return nil }
        return TaskCourse(first, term: book.selectedID)
    }

    func conflicts(in book: Notebook) -> [String] {
        var found = book.exams.filter { $0.id != id && $0.start < end && start < $0.end }
            .map { "考试 · " + $0.name }
        let term = book.primary.termBounds.contains(Campus.day(start)) ? book.primary : book.current
        guard term.termBounds.contains(Campus.day(start)) else { return found }
        let agenda = term.agenda
        for day in Set([Campus.day(start), Campus.day(end)]).sorted() {
            for row in agenda.on(day) {
                guard let a = row.start, let b = row.end, a < end, start < b else { continue }
                found.append([row.course.name, row.course.clock].joinedNonempty())
            }
        }
        return found
    }

    /// 使用考试安排的最早实际开始时间倒推复习时间，不能把已过的时间设成新闹钟。
    func preparationTime(at now: Date) -> Date {
        let previous = Campus.at(20 * 60, on: Campus.adding(-1, to: start))
        if previous > now { return previous }
        return max(Campus.at(Campus.minute(now) + 1, on: now), start.addingTimeInterval(-3600))
    }
}
