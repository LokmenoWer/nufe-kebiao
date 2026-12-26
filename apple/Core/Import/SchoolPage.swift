import Foundation

extension String {
    func matches(_ pattern: String, limit: Int = 10_000) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var results: [[String]] = []
        regex.enumerateMatches(in: self, range: NSRange(startIndex..., in: self)) { match, _, stop in
            guard let match else { return }
            results.append(
                (0..<match.numberOfRanges).map { index in
                    Range(match.range(at: index), in: self).map { String(self[$0]) } ?? ""
                })
            if results.count >= limit { stop.pointee = true }
        }
        return results
    }

    var plainHTML: String {
        var value = replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [
            ("&nbsp;", " "), ("&gt;", ">"), ("&lt;", "<"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&"),
        ] {
            value = value.replacingOccurrences(of: entity, with: char)
        }
        return value.trimmed
    }

    /// 只读出指定 JS 变量的完整对象或数组。不会执行从网络取得的脚本。
    func assignedLiteral(_ variable: String) -> String? {
        let name = NSRegularExpression.escapedPattern(for: variable)
        guard let assignment = range(of: "\\b\(name)\\s*=\\s*(?=[\\[{])", options: .regularExpression) else { return nil }
        var quote: Character?
        var escape = false
        var depth = 0
        for i in self[assignment.upperBound...].indices {
            let c = self[i]
            if escape { escape = false; continue }
            if let q = quote {
                if c == "\\" { escape = true } else if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "{" || c == "[" {
                depth += 1
            } else if c == "}" || c == "]" {
                depth -= 1
                if depth == 0 { return String(self[assignment.upperBound...i]) }
            }
        }
        return nil
    }
}

struct SchoolPage: Sendable {
    let current: Semester
    var semesters: [Semester]
    let personID: Int

    init(_ html: String) throws {
        let error = CampusError.invalid("教务课表页格式有变，未找到当前学期。")
        guard html.utf8.count <= 2_097_152,
            let idText = html.matches(#"\bpersonId\s*=\s*([1-9]\d*)\s*[,;<\r\n]"#, limit: 1).first?[1],
            let person = Int(idText), let object = html.assignedLiteral("currentSemester")
        else { throw error }
        personID = person

        // 只匹配顶层字段，避开 calendarAssoc 等内层对象中的 id。
        var outer = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        for char in object {
            if escaped { escaped = false; continue }
            if let q = quote {
                if char == "\\" { escaped = true; continue }
                if char == q { quote = nil }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == "{" || char == "[" {
                depth += 1
            } else if char == "}" || char == "]" {
                depth -= 1; continue
            }
            if depth == 1 { outer.append(char) }
        }
        guard let key = outer.matches(#"(?:^|[,{])\s*['"]?id['"]?\s*:\s*['"]?(\d+)['"]?\s*(?=,|$)"#, limit: 1).first?[1],
            let id = Int(key), (1...2_000_000).contains(id)
        else { throw error }
        var options: [Semester] = []
        let select = html.matches(#"(?is)<select\b[^>]*\bid\s*=\s*['"]allSemesters['"][^>]*>(.*?)</select>"#, limit: 1)
        if let content = select.first?[1] {
            for match in content.matches(
                #"(?is)<option\b[^>]*\bvalue\s*=\s*['"](\d+)['"][^>]*>([^<]*)</option>"#, limit: 250)
            {
                if let n = Int(match[1]), (1...2_000_000).contains(n), !options.contains(where: { $0.id == n }) {
                    options.append(Semester(id: n, name: match[2].plainHTML.or("\(n)")))
                }
            }
        }
        let name = outer.matches(#"(?:^|[,{])\s*['"]?name(?:Zh)?['"]?\s*:\s*['"]([^'"]+)['"]"#, limit: 1).first?[1]
        current = options.first { $0.id == id } ?? Semester(id: id, name: name ?? "\(id)")
        if !options.contains(where: { $0.id == id }) { options.insert(current, at: 0) }
        semesters = options
    }
}
