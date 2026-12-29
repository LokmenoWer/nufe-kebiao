import Foundation

enum GradeScope: String, CaseIterable {
    case all = "全部", published = "已发布", pending = "待发布", failed = "未通过"
}
enum GradeOrder: String, CaseIterable {
    case original = "教务顺序", credits = "学分由高到低", points = "绩点由高到低", score = "分数由高到低"
}

struct GradeSheet {
    let all: [JSON], shown: [JSON]
    let stats: JSON

    init(
        _ data: JSON, semester: Int, query: String = "", scope: GradeScope = .all, order: GradeOrder = .original,
        revealed: Bool = true
    ) {
        all = data["grades"].list.filter { $0["semester_id"].int == nil || $0["semester_id"].int == semester }
        stats = AcademicParser.gradeStats(all)
        let match: GradeScope = !revealed && scope == .failed ? .all : scope
        let sort = !revealed && (order == .points || order == .score) ? .original : order
        var rows = all.filter { row -> Bool in
            let keys = [
                "course_name", "course_name_en", "course_code", "lesson_code", "course_property", "course_type",
                "lesson_name",
            ]
            guard
                query.trimmed.isEmpty
                    || keys.contains(where: { row[$0].text.localizedCaseInsensitiveContains(query.trimmed) })
            else { return false }
            return switch match {
            case .all: true
            case .pending: !row["published"].yes
            case .published: row["published"].yes
            case .failed: row["published"].yes && row["passed"] != .null && !row["passed"].yes
            }
        }
        if sort != .original {
            func value(_ row: JSON) -> Double {
                if sort == .credits { return row["credits"].academicNumber ?? -1 }
                guard row["published"].yes else { return -1 }
                return row[sort == .points ? "grade_point" : "grade"].academicNumber ?? -1
            }
            rows.sort { value($0) > value($1) }
        }
        shown = rows
    }

    static func processFields(row: JSON, titles: JSON) -> [(String, String)] {
        if !row.fields.isEmpty {
            return row.fields.keys.sorted().map { ($0, row[$0].text.or("—")) }
        }
        let cells = row.isArray ? row.list : [row]
        return (0..<max(cells.count, titles.list.count)).map { index in
            (titles[index].text.or("第 \(index+1) 项"), index < cells.count ? cells[index].text.or("—") : "—")
        }
    }
}

extension Notebook {
    /// 学期编号不保证连续，用教务学期名称排序。没有明确先后关系的学期仍能单独查询。
    var gradeHistory: [Semester] {
        guard let primary = semesters.first(where: { $0.id == primaryID }) else { return [] }
        let valid = semesters.filter {
            $0.id == primaryID
                || ($0.name.prefix(4).allSatisfy(\.isNumber) && $0.name.count >= 4
                    && primary.name.prefix(4).allSatisfy(\.isNumber)
                    && $0.name.localizedStandardCompare(primary.name) == .orderedAscending)
        }
        return Array(valid.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }.prefix(12))
    }
}

extension JSON {
    var studyStatus: String { pick("final_result", "result", "system_result").uppercased() }
    var studyLabel: String {
        switch studyStatus {
        case "PASSED": "已完成"
        case "TAKING": "在修"
        case "UNREPAIRED": "未修"
        case "FAILED": "未通过"
        default: studyStatus.or("待确认")
        }
    }
    var recommendedTerm: String {
        let raw = self["term"].text
        guard raw.hasPrefix("TERM_"), let value = Int(raw.dropFirst(5)), (1...30).contains(value) else { return raw }
        return "建议第 \(value) 学期"
    }
}

struct StudyModule: Identifiable {
    let id: Int, name: String, courses: [JSON]
    let count: Int, passed: Int
    let earned: Double, taking: Double
    static func matching(_ data: JSON, status: String, query: String) -> [StudyModule] {
        let keyword = query.trimmed
        return data["modules"].list.enumerated().compactMap { index, module in
            let name = module["name"].text.or("其他课程")
            let all = module["courses"].list
            let rows = all.filter { course -> Bool in
                guard status.isEmpty || course.studyStatus == status else { return false }
                if keyword.isEmpty || name.localizedCaseInsensitiveContains(keyword) { return true }
                return ([course] + course["substitutes"].list).contains {
                    $0["name"].text.localizedCaseInsensitiveContains(keyword)
                        || $0["code"].text.localizedCaseInsensitiveContains(keyword)
                }
            }
            guard !rows.isEmpty || (all.isEmpty && keyword.isEmpty && status.isEmpty) else { return nil }
            let passed = all.filter { $0.studyStatus == "PASSED" }
            return StudyModule(
                id: index, name: name, courses: rows, count: all.count, passed: passed.count,
                earned: passed.reduce(0) { $0 + ($1["credits"].academicNumber ?? 0) },
                taking: all.filter { $0.studyStatus == "TAKING" }.reduce(0) { $0 + ($1["credits"].academicNumber ?? 0) })
        }
    }
}

struct MissingModule: Identifiable {
    let id: Int
    let title: String, credits: Double?
    let courses: [JSON]

    static func items(_ root: JSON) -> [MissingModule] {
        var result = [MissingModule]()
        func visit(_ node: JSON, parents: [String]) {
            guard parents.count < 20 else { return }
            let path = parents + [node["name"].text.or("未完成模块")]
            let courses = node["courses"].list
            let credits = node["failed_credits"].academicNumber
            if !courses.isEmpty || (credits ?? 0) > 0 {
                result.append(
                    MissingModule(
                        id: result.count, title: path.joined(separator: " › "), credits: credits, courses: courses))
            }
            for child in node["children"].list { visit(child, parents: path) }
        }
        visit(root, parents: [])
        return result
    }
}
