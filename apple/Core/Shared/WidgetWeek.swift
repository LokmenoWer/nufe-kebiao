import Foundation

enum WidgetScale: String, CaseIterable, Sendable, Codable {
    case periods, duration
    var title: String { self == .periods ? "按节次" : "按时长铺满" }
}

/// 桌面上手动翻周只在当天有效，隔天重新跟随课程。不能翻到共享文件未覆盖的历史周或订阅区间外。
struct WidgetWeek {
    let monday: Date
    let number: Int
    let title: String
    let current: Date
    let last: Date
    let grid: WidgetGrid
    let exams: [WidgetItem]
    let reminders: [WidgetItem]
    let notice: String?
    let countdown: String?
    let empty: String
    let hasChanges: Bool
    let live: WidgetItem?
    let finished: FinishedLessons
    let progress: LessonProgress
    var sunday: Date { Campus.adding(6, to: monday) }
    var previous: Date? { monday > current ? Campus.adding(-7, to: monday) : nil }
    var following: Date? { monday < last ? Campus.adding(7, to: monday) : nil }

    init(
        _ snapshot: WidgetSnapshot, now: Date, selection: Date? = nil, scale: WidgetScale = .periods,
        finished: FinishedLessons = .gray, weekStart: WidgetWeekStart = .upcoming, weekends: Bool = false
    ) {
        current = Campus.monday(now)
        let preferred = weekStart.monday(for: snapshot, now: now)
        let lastExam = snapshot.entries.lazy.filter { $0.exam && $0.pending(at: now) }.map(\.lastDisplayDay).max()
        last = Campus.monday(
            max(snapshot.lastDay ?? now, snapshot.entries.last?.start ?? now, lastExam ?? now, now, preferred))
        let requested = selection.map(Campus.monday) ?? preferred
        monday = min(max(current, requested), last)
        number = Campus.week(monday, since: snapshot.firstMonday)
        title = monday > (snapshot.lastDay ?? .distantFuture) || number < 1 ? "一周课表" : "第 \(number) 周"
        notice = snapshot.notice(at: now)
        countdown = snapshot.beforeTerm(at: now)
        self.finished = finished
        let all = snapshot.week(now, monday: monday)
        progress = LessonProgress(all, at: now)
        let items = finished == .hidden ? all.filter { $0.pending(at: now) } : all
        if !all.isEmpty && items.isEmpty {
            empty = "本周的课都上完了"
        } else if snapshot.subscription == true, monday > (snapshot.lastDay ?? .distantFuture) {
            empty = "这周超出订阅范围"
        } else {
            empty = snapshot.emptyText(at: max(monday, now), weekly: true)
        }
        hasChanges = items.contains { $0.change != nil && $0.pending(at: now) }
        exams = items.filter(\.exam).sorted { $0.placedBefore($1, at: now) }
        live = monday == current ? exams.activeExam(at: now) ?? progress.active : nil
        var courses = items.filter { !$0.exam && ($0.hasTime || $0.unitRange != nil) }
        if courses.contains(where: { $0.unitRange == nil }) { Self.fillUnits(&courses) }
        // 考试可能从一节课中间开始。用真实钟点切分每一列，只有节次的课仍保留在独立的节次行。
        let byTime =
            !exams.isEmpty || (courses.allSatisfy(\.hasTime) && (scale == .duration || Self.requiresClock(courses)))
        grid = WidgetGrid(
            courses: courses, exams: exams, monday: monday, now: now, byTime: byTime,
            scale: scale, weekends: weekends)
        let inGrid = Set(grid.columns.joined().flatMap { $0.items.map(\.id) })
        reminders = items.filter { !$0.exam && !inGrid.contains($0.id) }.sorted {
            if $0.pending(at: now) != $1.pending(at: now) { return $0.pending(at: now) }
            return $0.start < $1.start
        }
    }

    /// 同一天内两套作息有可能把不同时段标为同一节，或把同一时段标成相邻两节。
    /// 如果按节次和按时间得到的冲突分组不同，以真实上课时间为准。
    private static func requiresClock(_ courses: [WidgetItem]) -> Bool {
        for column in Dictionary(grouping: courses, by: \.currentDate).values {
            var end = Date.distantPast, lastUnit = 0, lastStart = 0
            for item in column.sorted(by: { $0.start < $1.start }) {
                guard let units = item.unitRange else { return true }
                if units.lowerBound < lastStart || (item.start < end) != (units.lowerBound <= lastUnit) { return true }
                lastStart = units.lowerBound
                end = max(end, item.end)
                lastUnit = max(lastUnit, units.upperBound)
            }
        }
        return false
    }

    /// 仅在同周排课的起止钟点各自对应唯一节次时补齐，避免把两套不同的作息表强行合并。
    private static func fillUnits(_ rows: inout [WidgetItem]) {
        var starts: [Int: Set<Int>] = [:], ends: [Int: Set<Int>] = [:]
        for row in rows where row.hasTime {
            if let range = row.unitRange {
                starts[Campus.minute(row.start), default: []].insert(range.lowerBound)
                ends[Campus.minute(row.end), default: []].insert(range.upperBound)
            }
        }
        for i in rows.indices where rows[i].hasTime && rows[i].unitRange == nil {
            guard let a = starts[Campus.minute(rows[i].start)], a.count == 1, let start = a.first,
                let b = ends[Campus.minute(rows[i].end)], b.count == 1, let end = b.first, end >= start
            else { continue }
            rows[i].periods = start...end
        }
    }
}

struct WeekPage: Codable, Sendable {
    let monday: Date
    let chosenOn: Date
    let firstMonday: Date
    var semesterID: Int?

    func selected(at date: Date, in snapshot: WidgetSnapshot?) -> Date? {
        guard Campus.day(date) == Campus.day(chosenOn), firstMonday == snapshot?.firstMonday,
            semesterID == nil || semesterID == snapshot?.semesterID
        else { return nil }
        return monday
    }
}
