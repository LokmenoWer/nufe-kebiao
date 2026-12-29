import Foundation

extension AcademicParser {
    static func otherExams(_ html: String) -> JSON {
        var groups: [String: [JSON]] = [:]
        for table in html.matches(#"(?is)<table\b[^>]*>(.*?)</table>"#) {
            let rows = Self.table(table[1])
            guard
                let h = rows.firstIndex(where: { row in
                    row.contains {
                        $0.contains("证书") || $0.contains("准考证") || $0.contains("金额") || $0.contains("考试费用")
                            || $0.contains("考试成绩")
                    }
                })
            else { continue }
            let titles = rows[h]
            let header = titles.joined()
            let key: String
            if header.contains("证书") || header.contains("考试成绩") {
                key = "scores"
            } else if header.contains("准考证") {
                key = "arrangements"
            } else {
                key = "signups"
            }
            let columns: [(String, [String])] = [
                ("semester", ["学期", "学年"]), ("subject", ["考试科目", "考试名称", "语种", "考试项目", "科目", "项目"]),
                ("exam_time", ["考试时间", "考试日期"]), ("place", ["地点", "考场", "考点"]),
                ("admission_no", ["准考证"]), ("certificate_no", ["证书"]),
                ("score", ["成绩", "分数"]), ("passed", ["是否通过", "通过", "合格", "结果"]),
                ("fee_type", ["费用类型", "缴费方式", "收费类型"]), ("amount", ["金额", "实付"]),
                ("fee", ["费用", "考试费"]), ("signup_time", ["报名时间"]), ("status", ["状态"]),
            ]
            var values = groups[key] ?? []
            for row in rows.dropFirst(h + 1) where row.count >= 2 && row != titles {
                var fields: [String: JSON] = [:]
                var extras: [String] = []
                for (index, cell) in row.enumerated() where !cell.isEmpty {
                    let title = index < titles.count ? titles[index] : ""
                    if let name = columns.first(where: { $0.1.contains(where: { title.contains($0) }) })?.0,
                        fields[name] == nil
                    {
                        fields[name] = .string(cell)
                    } else {
                        extras.append([title, cell].joinedNonempty(" "))
                    }
                }
                if fields["semester"] == nil && titles.first?.contains("序号") != true {
                    fields["semester"] = .string(row[0])
                }
                if fields["subject"] == nil { fields["subject"] = .string(row[1]) }
                if !extras.isEmpty { fields["detail"] = .string(extras.joinedNonempty()) }
                values.append(.object(fields))
            }
            groups[key] = values
        }
        if groups.isEmpty && (html.contains("暂无考试") || html.contains("暂无数据")) {
            return ["signups": [], "arrangements": [], "scores": []]
        }
        return .object(groups.mapValues(JSON.array))
    }

    static func textbooks(_ data: JSON, semester: Int) throws -> JSON {
        guard data["data"].isArray else { throw CampusError.invalid("未找到教材记录，请稍后重试。") }
        var books = [JSON]()
        for group in data["data"].list {
            if let id = group["semester"]["id"].int, id != semester { throw CampusError.invalid("教材记录的学期与所选学期不一致。") }
            guard group["studentTextbooks"].isArray else { throw CampusError.invalid("教材记录格式异常。") }
            for row in group["studentTextbooks"].list {
                let book = row["textbook"]
                books.append([
                    "semester": group["semester"]["nameZh"], "name": book["nameZh"], "author": book["author"],
                    "isbn": book["isbn"],
                    "publisher": book["publishingHouse"], "edition": book["edition"], "published": book["dates"],
                    "type": book["textbookType"]["nameZh"],
                    "order_type": row["orderType"]["nameZh"].text.isEmpty ? row["orderType"] : row["orderType"]["nameZh"],
                    "count": row["count"], "received_count": row["receiveCount"],
                ])
            }
        }
        return ["semester_id": .int(semester), "textbooks": .array(books)]
    }

    static func avatarPath(in html: String) -> String? {
        let path = html.matches(
            #"(/student/(?:picture/common|bizType/\d+/students/manager)/avatar/[-a-zA-Z0-9_./]+)(?=['"\s?]|$)"#, limit: 1
        ).first?[1]
        guard let path, !path.contains(".."), !path.hasSuffix("/") else { return nil }
        return path
    }

    static func studentInfo(_ html: String) throws -> JSON {
        let allowed = ["学号", "姓名", "行政班", "专业院系", "年级", "专业", "专业方向", "学生类别", "学制", "学历层次", "培养层次", "校区", "院系", "学籍状态"]
        var result: [String: JSON] = [:]
        for row in table(html) {
            for index in row.indices where index + 1 < row.count {
                let key = row[index].trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                let value = row[index + 1].trimmed
                if allowed.contains(key),
                    !allowed.contains(value.trimmingCharacters(in: CharacterSet(charactersIn: "：: "))), !value.isEmpty
                {
                    result[key] = .string(value)
                }
            }
        }
        guard !result.isEmpty else { throw CampusError.invalid("未能识别学籍信息，请核对登录状态。") }
        return ["fields": .object(result), "has_avatar": .bool(avatarPath(in: html) != nil)]
    }
}

struct TextbookOrder {
    let row: JSON
    var remaining: Int? {
        guard let requested = row["count"].int, let received = row["received_count"].int,
            requested >= 0, received >= 0
        else { return nil }
        return max(0, requested - received)
    }
    var state: String {
        guard let remaining else { return "领用情况待确认" }
        if row["count"].int == 0 { return "无需领取" }
        return remaining == 0 ? "已领齐" : "待领 \(remaining) 本"
    }
    var note: String {
        [row["edition"].text, row["publisher"].text, row["isbn"].text, state].joinedNonempty()
    }
}

struct ExamSuggestion: Identifiable {
    let exam: Exam, needsDuration: Bool
    var id: String { exam.id }

    init?(_ item: JSON) {
        let text = item["exam_time"].text
        guard !item["subject"].text.isEmpty else { return nil }
        let start: Date, end: Date
        if let range = Exam.schedule(text) {
            (start, end) = range
            needsDuration = false
        } else {
            let pattern = #"(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})日?[ T]+(\d{1,2}:\d\d)"#
            guard let m = text.replacingOccurrences(of: "：", with: ":").matches(pattern, limit: 1).first,
                let day = Campus.date(m[1] + "-" + m[2] + "-" + m[3]), let minute = Campus.minute(m[4])
            else { return nil }
            start = Campus.at(minute, on: day)
            end = start.addingTimeInterval(7200)
            needsDuration = true
        }
        exam = Exam(
            id: UUID().uuidString, name: item["subject"].text, start: start, end: end,
            room: item["place"].text, kind: "等级考试", custom: true)
    }
}
