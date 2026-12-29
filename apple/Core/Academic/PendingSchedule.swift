import Foundation

extension Term {
    /// 两个入口有时返回同一个教学班。优先保留课表中已确定的部分，分班和多条待定安排不互相覆盖。
    func pendingCourses(mobile: [JSON]) -> [UnscheduledCourse] {
        var result = waiting
        for course in mobile where course["unpublished"].yes || course["meetings"].list.isEmpty {
            let name = course["name"].text
            guard !name.isEmpty else { continue }
            let row = UnscheduledCourse(
                name: name, code: course["code"].text, teachers: course["teachers"].strings.joinedNonempty("、"),
                lessonID: course["lesson_id"].int, reason: course["unpublished"].yes ? "尚未发布" : "暂无课次")
            if let i = result.firstIndex(where: { $0.matches(row) }) {
                if result[i].teachers.isEmpty { result[i].teachers = row.teachers }
                if result[i].code.isEmpty { result[i].code = row.code }
                if result[i].lessonID == nil { result[i].lessonID = row.lessonID }
            } else if row.published(in: self).isEmpty {
                result.append(row)
            }
        }
        return result
    }
}

extension UnscheduledCourse {
    var details: String {
        let day = weekday.flatMap { (1...7).contains($0) ? "周" + Campus.weekdays[$0 - 1] : nil }
        let range = weeks.flatMap { $0.isEmpty ? nil : "第 " + Course.weekText($0) + " 周" }
        var periods = ""
        if let startUnit, (1...48).contains(startUnit) {
            let end = (endUnit ?? 0) > startUnit ? "–\(endUnit ?? startUnit)" : ""
            periods = "第 \(startUnit)\(end) 节"
        }
        return [code, teachers, day ?? "", range ?? "", periods, location ?? ""].joinedNonempty()
    }

    /// 不完整的记录始终是编辑草稿，日期和节次必须由本人核对。
    func draft(in term: Term, on selected: Date) -> Course {
        let periods = MobileRecords.periods
        let first = startUnit.flatMap { (1...periods.count).contains($0) ? $0 : nil } ?? 1
        let last = endUnit.flatMap { (first...periods.count).contains($0) ? $0 : nil } ?? min(first + 1, periods.count)
        let start = startMinute.flatMap { (0...1438).contains($0) ? $0 : nil } ?? periods[first - 1].0
        let end = endMinute.flatMap { ($0 > start && $0 < 1440) ? $0 : nil }
        let day = weekday.flatMap { (1...7).contains($0) ? $0 : nil } ?? Campus.weekday(selected)
        let selectedWeeks = Set((weeks ?? []).filter { (1...term.weeks).contains($0) }).sorted()
        return Course(
            name: name, teachers: teachers, room: location ?? "", weekday: day,
            weeks: selectedWeeks.isEmpty ? [min(term.weeks, max(1, term.week(selected)))] : selectedWeeks,
            startUnit: first, endUnit: last, startMinute: start, endMinute: end ?? max(start + 1, periods[last - 1].1),
            code: code, custom: true, waitingSource: self)
    }
}

struct MobileCourseResult {
    let course: JSON
    let records: [JSON]

    static func filter(_ courses: [JSON], query: String, changesOnly: Bool) -> [Self] {
        let needle = query.trimmed
        func matches(_ value: String) -> Bool { value.localizedCaseInsensitiveContains(needle) }
        return courses.compactMap { row in
            let whole =
                needle.isEmpty || ["name", "code", "course_type"].contains { matches(row[$0].text) }
                || row["teachers"].strings.contains(where: matches)
            let records = row["meetings"].list.filter { item in
                guard !changesOnly || !item["original_date"].text.isEmpty else { return false }
                return whole
                    || ["date", "original_date", "teacher", "room", "start", "end"].contains { matches(item[$0].text) }
            }
            guard !records.isEmpty || whole && !changesOnly else { return nil }
            return Self(course: row, records: records)
        }
    }
}
