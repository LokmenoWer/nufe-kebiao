import Foundation

enum AcademicRequest: Hashable, Sendable {
    case exams, grades(Int), trend, process(Int, Int), notices, todos, courses(Int), calendar(Int)
    case classmates(Int, Int), program, otherExams, textbooks(Int), studentInfo
    case roomOptions, rooms(String, Int, Int), roomTable(Int, Int), free(FreeQuery)
    case lessons(Int, String, Bool, Bool, page: Int = 1, match: LessonSearchKey = .name)
    case teachers(String), classes(String), classTable(Int, Int)
    case turns, catalog(Int, Int, String), plans, refreshLog

    struct FreeQuery: Hashable, Sendable {
        var date: String
        var units: [Int]
        var campus: Int
        var seats: Int
        var type: Int?
        var weeks: [Int] = []
        var weekdays: [Int] = []
        var start: Int?
        var end: Int?

        var payload: JSON {
            var fields: [String: JSON] = [
                "date": .string(date), "units": .array(units.map(JSON.int)), "campus_id": .int(campus),
                "min_seats": .int(seats),
            ]
            if !weeks.isEmpty {
                fields["weeks"] = .array(weeks.map(JSON.int))
                fields["weekdays"] = .array(weekdays.map(JSON.int))
            }
            if let start, let end {
                fields["start_time"] = .string(Campus.clock(start))
                fields["end_time"] = .string(Campus.clock(end))
            }
            if let type { fields["room_type"] = .int(type) }
            return .object(fields)
        }
    }

    var endpoint: (String, [String: String]) {
        func semester(_ id: Int) -> [String: String] { ["semester_id": String(id)] }
        switch self {
        case .exams: return ("exams", [:])
        case .grades(let id): return ("grades", semester(id))
        case .trend: return ("grades/trend", [:])
        case .process(let id, let type):
            return ("grades/process", ["lesson_id": "\(id)", "grade_type_id": "\(type)"])
        case .notices: return ("notices", [:])
        case .todos: return ("academic/todos", [:])
        case .courses(let id): return ("academic/courses", semester(id))
        case .calendar(let id): return ("academic/calendar", semester(id))
        case .classmates(let sid, let id): return ("lessons/\(id)/classmates", semester(sid))
        case .program: return ("program-completion", [:])
        case .otherExams: return ("other-exams", [:])
        case .textbooks(let id): return ("textbooks", semester(id))
        case .studentInfo: return ("student-info", [:])
        case .roomOptions: return ("rooms/options", [:])
        case .rooms(let query, let id, let page):
            return ("rooms/search", ["q": query, "semester_id": "\(id)", "page": "\(page)"])
        case .roomTable(let sid, let id): return ("rooms/\(id)/timetable", semester(sid))
        case .free: return ("rooms/free", [:])
        case .teachers: return ("", [:])
        case .lessons(let id, let query, let available, let noConflict, _, _):
            return (
                "lessons",
                ["semester_id": "\(id)", "q": query, "available_only": "\(available)", "no_conflict": "\(noConflict)"]
            )
        case .classes(let grade): return ("adminclasses", ["grade": grade])
        case .classTable(let sid, let id): return ("adminclasses/\(id)/timetable", semester(sid))
        case .turns: return ("course-selection/turns", [:])
        case .catalog(let student, let id, let scope):
            var query = ["student_id": "\(student)"]
            if !scope.isEmpty { query["scope"] = scope }
            return ("course-selection/turns/\(id)/lessons", query)
        case .plans: return ("course-selection/plans", [:])
        case .refreshLog: return ("refresh-log", [:])
        }
    }

    /// 仅缓存具有离线价值的个人学业摘要。名单、查询结果和选课写入依据不持久化。
    var supportsRemoteRefresh: Bool {
        switch self {
        case .exams, .grades, .notices, .program, .roomOptions, .textbooks, .lessons, .classes,
            .classTable, .otherExams, .studentInfo, .trend:
            true
        default: false
        }
    }

    var cacheKey: String? {
        switch self {
        case .exams, .notices, .program, .otherExams, .roomOptions, .trend: return endpoint.0
        case .grades(let id), .textbooks(let id), .courses(let id), .calendar(let id): return "\(endpoint.0).\(id)"
        default: return nil
        }
    }

    var schoolSupported: Bool {
        switch self {
        case .exams, .grades, .process, .notices, .program, .roomOptions, .free, .textbooks,
            .lessons, .teachers, .classes, .classTable, .otherExams, .studentInfo, .courses, .calendar, .todos, .classmates,
            .rooms,
            .roomTable, .turns, .catalog:
            true
        default: false
        }
    }
}

extension ServiceClient {
    func academic(_ request: AcademicRequest, refresh: Bool = false) async throws -> JSON {
        if case .teachers = request { throw CampusError.invalid("服务模式下请直接输入教师姓名检索课程。") }
        var (name, query) = request.endpoint
        if refresh && request.supportsRemoteRefresh { query["refresh"] = "true" }
        if case .free(let params) = request {
            try params.validate(); return try await call("/api/" + name, body: params.payload)
        }
        return try await call("/api/" + name, query: query)
    }
}
