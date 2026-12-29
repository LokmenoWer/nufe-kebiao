import Foundation

extension UnscheduledCourse {
    /// 课名和教师都不足以区分平行班。只有一方缺少编号时才检查教学班号。
    func matches(id: Int?, code other: String, name title: String) -> Bool {
        if let lessonID, lessonID > 0, let id, id > 0 { return lessonID == id }
        return !code.trimmed.isEmpty && code.trimmed == other.trimmed && name.trimmed == title.trimmed
    }

    func matches(_ source: UnscheduledCourse) -> Bool {
        matches(id: source.lessonID, code: source.code, name: source.name)
    }

    func published(in term: Term) -> [Course] {
        let rows = term.courses.filter { !$0.custom && matches(id: $0.lessonID, code: $0.code, name: $0.name) }
        // 同一个代码匹配到多个不同教学班时不推断对应关系。
        guard Set(rows.map(\.identity)).count == 1 else { return [] }
        return rows
    }
}

extension Course {
    /// 同一教学班在同一天按相同时刻正式排课时，仅使用校方课次。保留本机原稿以便核对后再合并。
    func coveredWeeks(in term: Term) -> Set<Int> {
        guard custom, let waitingSource, !clock.isEmpty else { return [] }
        let published = waitingSource.published(in: term).filter {
            $0.weekday == weekday && $0.startMinute == startMinute && $0.endMinute == endMinute
        }
        return Set(published.flatMap(\.weeks)).intersection(weeks)
    }
}
