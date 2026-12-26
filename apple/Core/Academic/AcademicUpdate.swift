import Foundation

enum AcademicUpdate {
    static func message(for request: AcademicRequest, before: JSON, after: JSON) -> String? {
        func ids(_ data: JSON, _ key: String, _ make: (JSON) -> String?) -> Set<String> {
            Set(data[key].list.compactMap(make))
        }
        switch request {
        case .exams:
            let extract: (JSON) -> String? = { row in
                guard let exam = Exam.parse(row), exam.end > .now else { return nil }
                return "\(exam.name)|\(exam.start)|\(exam.end)|\(exam.room)|\(exam.seat)"
            }
            if ids(before, "exams", extract) != ids(after, "exams", extract) { return "考试安排有变化，请核对时间和考场。" }
        case .grades:
            let extract: (JSON) -> String? = { row in
                guard row["published"].yes else { return nil }
                return row.pick("id", "lesson_code", "course_name") + "|" + row["grade"].text
            }
            if !ids(after, "grades", extract).isSubset(of: ids(before, "grades", extract)) { return "有新的课程成绩，打开查看详情。" }
        case .notices:
            let extract: (JSON) -> String? = { row in row["kind"].text + row.pick("id", "title") }
            if !ids(after, "notices", extract).isSubset(of: ids(before, "notices", extract)) { return "有新的教务通知。" }
        default: break
        }
        return nil
    }
}
