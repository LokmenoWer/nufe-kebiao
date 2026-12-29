import Foundation

extension Notebook {
    var localTerms: Bool { kind == .manual || kind == .file }
    var availableSemesters: [Semester] {
        localTerms ? semesters.filter { books[$0.id] != nil } : semesters
    }

    mutating func saveTerm(id: Int?, name: String, monday: Date, length: Int, primary: Bool) throws {
        guard localTerms, !name.trimmed.isEmpty, name.trimmed.count <= 80, (1...60).contains(length),
            Campus.weekday(monday) == 1
        else { throw CampusError.invalid("请核对学期名称、周一和周数。") }
        let key: Int
        if let id {
            guard let entry = books[id], entry.term.range == nil else { throw CampusError.invalid("不能修改订阅的日期范围。") }
            let last = (entry.additions + entry.term.courses).flatMap(\.weeks).max() ?? 1
            guard last <= length else { throw CampusError.invalid("第 \(last) 周仍有课程，不能将学期缩短到 \(length) 周。") }
            key = id
        } else {
            guard books.count < 150, let unused = (1...151).first(where: { books[$0] == nil }) else {
                throw CampusError.invalid("本机学期过多，请先清理不再使用的学期。")
            }
            key = unused
        }
        let info = Semester(id: key, name: name.trimmed)
        let term = Term(
            semester: info, firstMonday: Campus.day(monday), weeks: length,
            courses: books[key]?.term.courses ?? [], updated: .now)
        if var prior = books[key] { prior.term = term; books[key] = prior } else { books[key] = TermBook(term: term) }
        selectedID = key
        if primary { primaryID = key }
        reorderLocalTerms()
    }

    mutating func removeTerm(_ id: Int) {
        guard localTerms, books.count > 1, books[id] != nil, id != primaryID else { return }
        books.removeValue(forKey: id)
        unlinkTasks(from: id)
        if selectedID == id { selectedID = primaryID }
        reorderLocalTerms()
    }

    mutating func reorderLocalTerms() {
        semesters = books.values.map(\.term).sorted {
            if $0.firstMonday != $1.firstMonday { return $0.firstMonday > $1.firstMonday }
            return $0.id < $1.id
        }.map(\.semester)
    }
}

extension Notebook {
    /// 新增文件只导入安排，不能替换当前账号。更新时保留自建课程、备注、颜色和课程待办。
    mutating func importLocalTerm(_ incoming: ImportedTerm, replacing: Int? = nil, primary: Bool = false, now: Date = .now)
        throws
    {
        guard localTerms else { throw CampusError.invalid("请先切换到本机课表。") }
        guard student.code.isEmpty || incoming.student.code.isEmpty || student.code == incoming.student.code else {
            throw CampusError.invalid("文件对应另一位同学，未修改当前课表。")
        }
        var entry = incoming.term
        guard entry.range == nil else { throw CampusError.invalid("不能把短期订阅当作完整学期导入。") }
        var result = self
        if let key = replacing {
            guard var existing = books[key], existing.term.range == nil, existing.term.firstMonday == entry.firstMonday
            else {
                throw CampusError.invalid("没有开学日期一致的学期，请选择导入为新学期。")
            }
            entry.semester = Semester(id: key, name: entry.name)
            entry.weeks = max(entry.weeks, existing.additions.flatMap(\.weeks).max() ?? 1)
            _ = try existing.replace(entry, now: now)
            result.books[key] = existing
            result.refreshTaskCourses(in: key)
        } else {
            guard books.count < 150, let unused = (1...151).first(where: { books[$0] == nil }) else {
                throw CampusError.invalid("本机学期数量已达上限。")
            }
            if books[entry.id] != nil { entry.semester = Semester(id: unused, name: entry.name) }
            result.books[entry.id] = TermBook(term: entry)
        }
        result.selectedID = entry.id
        if primary { result.primaryID = entry.id }
        result.reorderLocalTerms()
        try result.validate()
        self = result
    }
}
