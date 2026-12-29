import Foundation
import CryptoKit

struct Reminders: Codable, Equatable, Sendable {
    var classes = false
    var classLead = 20
    var exams = false
    var examLead = 45
    var evening = true
    var changes = false
    var academics = false
    var selectionAlerts: Bool? = nil
    var watchSelection: Bool {
        get { selectionAlerts == true }
        set { selectionAlerts = newValue }
    }
    var privateText = false
}

struct ReminderPlan: Sendable, Identifiable, Equatable {
    let id: String
    let at: Date
    let day: Date
    let title: String
    let body: String
    let target: String
    var taskID: UUID?

    static let capacity = 60
    static let prefix = "nufe.scheduled."
    static func build(
        now: Date, agenda: Agenda, exams: [Exam], tasks: [Assignment], preferences p: Reminders,
        limit: Int = Self.capacity
    ) -> [Self] {
        var events: [Self] = []
        var ids = Set<String>()
        func append(_ at: Date, _ day: Date, _ title: String, _ body: String, _ target: String, taskID: UUID? = nil) {
            guard at > now else { return }
            let text = "\(at.timeIntervalSince1970)\n\(title)\n\(body)\n\(target)\(taskID?.uuidString ?? "")"
            let key = prefix + SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            guard ids.insert(key).inserted else { return }
            events.append(
                Self(
                    id: key, at: at, day: day, title: p.privateText ? "南财课表" : title,
                    body: p.privateText ? "有一项安排即将开始，打开查看详情。" : body, target: target, taskID: taskID))
        }
        if p.classes {
            for item in agenda.meetings {
                guard item.hasTime, let start = item.start else { continue }
                let lead = min(120, max(1, p.classLead))
                append(
                    start.addingTimeInterval(Double(-lead * 60)), item.day, "\(lead) 分钟后上课 · \(item.course.name)",
                    [item.course.clock, item.course.location, item.course.remark].joinedNonempty(), "day")
            }
        }
        if p.exams {
            for exam in exams {
                let lead = min(120, max(1, p.examLead))
                append(
                    exam.start.addingTimeInterval(Double(-lead * 60)), exam.start, "\(lead) 分钟后考试 · \(exam.name)",
                    [Campus.interval(exam.start, exam.end), exam.detail].joinedNonempty(), "exams")
            }
            if p.evening {
                for (day, list) in Dictionary(grouping: exams, by: { Campus.day($0.start) }) {
                    let lines = list.sorted { $0.start < $1.start }.map {
                        "\(Campus.clock($0.start)) \($0.name) \($0.detail)"
                    }
                    append(
                        Campus.at(20 * 60, on: Campus.adding(-1, to: day)), day, "明天有 \(list.count) 场考试",
                        lines.joined(separator: "\n"), "exams")
                }
            }
        }
        for task in tasks {
            guard let at = task.alarm else { continue }
            append(at, at, "待办到期 · \(task.title)", task.note, "tasks", taskID: task.id)
        }
        return Array(events.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.prefix(max(0, limit)))
    }
}
