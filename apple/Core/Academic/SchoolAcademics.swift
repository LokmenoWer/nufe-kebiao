import Foundation

private extension AcademicRequest {
    // 只展示功能名称，不把返回正文、带身份标识的路径或票据显示在报错中。
    var schoolTitle: String {
        switch self {
        case .exams: "考试安排"
        case .grades, .trend: "成绩查询"
        case .process: "过程成绩"
        case .notices: "教务通知"
        case .todos: "教务待办"
        case .courses: "学期课程"
        case .calendar: "校历"
        case .classmates: "同班同学"
        case .program: "培养方案"
        case .otherExams: "等级考试"
        case .textbooks: "教材查询"
        case .studentInfo: "学籍信息"
        case .free, .roomOptions: "空教室查询"
        case .rooms, .roomTable: "教室课表"
        case .lessons: "全校开课"
        case .classes, .classTable: "班级课表"
        case .turns, .catalog, .plans: "选课查询"
        case .refreshLog: "同步记录"
        }
    }
}

extension SchoolClient {
    func academic(_ request: AcademicRequest, term: Term, student: String) async throws -> JSON {
        do {
            return try await fetchAcademic(request, term: term, student: student)
        } catch CampusError.server(let status, _) {
            throw CampusError.schoolHTTP(status, feature: request.schoolTitle)
        }
    }

    private func fetchAcademic(_ request: AcademicRequest, term: Term, student: String) async throws -> JSON {
        switch request {
        case .turns: return try await selectionTurns()
        case .catalog(let student, let turn, let scope):
            return try await selectionCatalog(student: student, turn: turn, category: scope)
        case .courses(let sid):
            return try MobileRecords.courses(await portal.get(.courses(sid), cookies: credentials.cookies))
        case .calendar(let sid):
            let terms = try await portal.get(.semesters, cookies: credentials.cookies)
            let events = try await portal.get(.holidays(sid), cookies: credentials.cookies)
            return try MobileRecords.calendar(terms, events: events, semester: sid)
        case .todos:
            return try MobileRecords.todos(await portal.get(.todos, cookies: credentials.cookies))
        case .rooms(let query, let sid, let page):
            return try MobileRecords.rooms(
                await portal.get(.rooms(sid, query, page), cookies: credentials.cookies), page: page)
        case .roomTable(let sid, let room):
            return try MobileRecords.roomSchedule(
                await portal.get(.room(sid, room), cookies: credentials.cookies), id: room)
        case .classmates(let sid, let lesson):
            let current = try await json(
                "/student/for-std/course-table/semester/\(sid)/print-data",
                query: ["semesterId": "\(sid)", "hasExperiment": "true"])
            guard MobileRecords.validatesLesson(in: current, student: student, lesson: lesson) else {
                throw CampusError.invalid("教务系统未确认你所选的教学班，请刷新个人课表。")
            }
            let mobile = try MobileRecords.courses(await portal.get(.courses(sid), cookies: credentials.cookies))
            guard mobile["courses"].list.contains(where: { $0["lesson_id"].int == lesson }) else {
                throw CampusError.invalid("该教学班未列在你的移动教务课表中。")
            }
            return try MobileRecords.classmates(await portal.get(.classmates(lesson), cookies: credentials.cookies))
        case .exams:
            return try AcademicParser.exams(await html("/student/for-std/exam-arrange"))
        case .grades(let id):
            let result = try await json(for: .grades) { studentID in
                ("/student/for-std/grade/sheet/info/\(studentID)", ["semester": "\(id)"])
            }
            return try AcademicParser.grades(result, semester: id)
        case .process(let id, let type):
            let result = try await json(
                "/student/for-std/grade/sheet/get-process-grade",
                query: ["lessonId": "\(id)", "gradeTypeId": "\(type)"])
            func cells(_ text: String) -> JSON { .array(text.components(separatedBy: ",").map(JSON.string)) }
            return [
                "lesson": result["codeAndAdminClass"], "titles": cells(result["title"].text),
                "rows": .array(result["grades"].strings.map(cells)),
            ]
        case .notices:
            let data = try await json("/student/my-notification/get-notices")
            let alerts = try await json("/student/ws/notification/get-alert-notifications")
            guard data["notices"].isArray || alerts["alertNotifications"].isArray else {
                throw CampusError.invalid("未找到通知列表。")
            }
            let notices = (data["notices"].list + alerts["alertNotifications"].list).map { row -> JSON in
                [
                    "id": row["id"], "title": .string(row.pick("title", "item")),
                    "content": .string(row["content"].text.plainHTML),
                    "send_time": .string(row.pick("sendDateTime", "createDateTime")), "read": row["read"],
                    "force_confirm": .bool(row["forceConfirm"].yes),
                    "kind": row["item"] == .null ? "notice" : "notification",
                ]
            }
            return ["notices": .array(notices)]
        case .program:
            return try AcademicParser.program(await html("/student/for-std/program-completion-preview"))
        case .roomOptions:
            let page = try await html("/student/for-std/room-free")
            func options(_ key: String) throws -> JSON {
                .array(try AcademicParser.literal(key, in: page).list.map { ["id": $0["value"], "name": $0["text"]] })
            }
            let units = try AcademicParser.literal("_units", in: page)
            return [
                "campuses": try options("_campusList"), "room_types": (try? options("_roomTypeList")) ?? [],
                "units": units,
            ]
        case .free(let query):
            let date = JSON.string(query.date)
            var payload: [String: JSON] = [
                "buildingId": "", "campusId": .int(query.campus), "roomId": "", "hasDataPermission": false,
                "seatsForLessonGte": query.seats > 0 ? .int(query.seats) : "",
                "dateTimeSegmentCmd": [
                    "startDateTime": date, "endDateTime": date, "startTime": "", "endTime": "",
                    "units": .array(query.units.map { .string(String($0)) }),
                ],
            ]
            if let type = query.type { payload["roomType"] = .int(type) }
            let data = try await json("/student/ws/room-borrow/free-list", body: .object(payload))
            guard data["roomList"].isArray else { throw CampusError.invalid("未找到空教室查询结果。") }
            let rooms = data["roomList"].list.map { row -> JSON in
                [
                    "id": row["id"], "name": row["nameZh"], "seats": row["seatsForLesson"],
                    "type": row["roomType"]["nameZh"],
                    "campus": row["building"]["campus"]["nameZh"], "building": row["building"]["nameZh"],
                    "floor": row["floor"],
                ]
            }
            return ["rooms": .array(rooms)]
        case .textbooks(let sid):
            let data = try await json(for: .textbooks) { studentID in
                ("/student/for-std/my-textbook/search", ["semesterAssoc": "\(sid)", "studentId": "\(studentID)"])
            }
            let books = data["data"].list.flatMap { $0["studentTextbooks"].list }.map { row -> JSON in
                let book = row["textbook"]
                return [
                    "name": book["nameZh"], "author": book["author"], "isbn": book["isbn"],
                    "publisher": book["publishingHouse"], "edition": book["edition"],
                    "type": book["textbookType"]["nameZh"],
                    "count": row["count"], "received_count": row["receiveCount"],
                ]
            }
            return ["textbooks": .array(books)]
        case .otherExams:
            return try AcademicParser.otherExams(await html("/student/for-std/other-exam-signup"))
        case .studentInfo:
            let table = try AcademicParser.table(await html("/student/for-std/student-info"))
            let allowed = ["学号", "姓名", "行政班", "专业院系", "年级", "专业", "学制", "学历层次", "培养层次", "校区", "院系", "学籍状态"]
            var result: [String: JSON] = [:]
            for row in table {
                for index in row.indices where index + 1 < row.count {
                    let key = row[index].trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                    if allowed.contains(key), !allowed.contains(row[index + 1]) { result[key] = .string(row[index + 1]) }
                }
            }
            return ["fields": .object(result)]
        case .classes(let grade):
            var params = ["enabled": "true", "bizTypeId": "2"]
            if !grade.isEmpty { params["grades[]"] = grade }
            let data = try await json("/student/ws/adminclass/search-adminclass", query: params)
            return [
                "adminclasses": .array(
                    data.list.map {
                        [
                            "id": $0["id"], "name": $0["nameZh"], "code": $0["code"], "grade": $0["grade"],
                            "student_count": $0["stdCount"],
                        ]
                    })
            ]
        case .classTable(let sid, let cid):
            let data = try await json(
                "/student/for-std/adminclass-course-table/get-all-course-data",
                query: ["semesterId": "\(sid)", "bizTypeId": "2", "adminclassId": "\(cid)"])
            // 教务有时只返回 lessons 和当前周次，adminclass 为 null。
            guard data["lessons"].isArray else { throw CampusError.invalid("学校未返回班级课表。") }
            guard data["adminclass"] == .null || data["adminclass"]["id"].int == cid else {
                throw CampusError.invalid("学校返回的班级不一致。")
            }
            let lessons = data["lessons"].list.map(AcademicParser.lesson)
            return ["activities": .array(lessons.flatMap(AcademicParser.activities)), "lessons": .array(lessons)]
        case .lessons(let sid, let query, let available, let noConflict):
            var params = ["queryPage__": "1,100"]
            if !query.isEmpty { params["courseNameZhLike"] = query }
            let data = try await json(for: .lessons) { studentID in
                ("/student/for-std/lesson-search/semester/\(sid)/search/\(studentID)", params)
            }
            guard data["data"].isArray else { throw CampusError.invalid("学校未返回开课列表。") }
            let lessons = data["data"].list.compactMap { item -> JSON? in
                let row = AcademicParser.lesson(item)
                if available && (row["remaining"].int ?? 0) <= 0 { return nil }
                let slots = AcademicParser.activities(row)
                let conflicts = term.courses.filter { course in
                    slots.contains { slot in
                        slot["weekday"].int == course.weekday && (slot["startUnit"].int ?? 99) <= course.endUnit
                            && (slot["endUnit"].int ?? 0) >= course.startUnit
                            && !Set(slot["weekIndexes"].list.compactMap(\.int)).isDisjoint(with: course.weeks)
                    }
                }
                if noConflict && (!conflicts.isEmpty || slots.isEmpty) { return nil }
                var value = row.fields
                value["has_conflict"] = .bool(!conflicts.isEmpty)
                value["conflicts"] = .array(Set(conflicts.map(\.name)).sorted().map(JSON.string))
                return .object(value)
            }
            return ["lessons": .array(lessons), "truncated": .bool(data["data"].list.count == 100)]
        default:
            throw CampusError.invalid("该功能需要连接南财课表服务。")
        }
    }
}

extension AcademicParser {
    static func lesson(_ row: JSON) -> JSON {
        let names = row["teacherAssignmentList"].list.map { $0["person"]["nameZh"] }
        let left = row["limitCount"].int.flatMap { limit -> Int? in
            guard limit >= 0, let taken = row["stdCount"].int, taken >= 0 else { return nil }
            return limit - taken
        }
        return [
            "id": row["id"], "code": row["code"], "course_name": row["course"]["nameZh"],
            "credits": row["course"]["credits"], "department": row["openDepartment"]["nameZh"],
            "schedule": row["scheduleText"]["dateTimePlacePersonText"]["textZh"], "teachers": .array(names),
            "selected_count": row["stdCount"], "limit_count": row["limitCount"], "remaining": left.map(JSON.int) ?? .null,
            "exam_mode": row["examMode"]["nameZh"],
        ]
    }

    static func activities(_ lesson: JSON) -> [JSON] {
        let pattern = #"(\S+?)周\s+星期([一二三四五六日天])\s+(\d+)[~～-](\d+)节(?:\s+(.*))?$"#
        return lesson["schedule"].text.components(separatedBy: CharacterSet(charactersIn: ";；\n")).compactMap { segment in
            guard let parts = segment.trimmed.matches(pattern, limit: 1).first,
                let day = Campus.weekdays.firstIndex(of: parts[2] == "天" ? "日" : parts[2]),
                let start = Int(parts[3]), let end = Int(parts[4]), (1...48).contains(start), (start...48).contains(end),
                let weeks = try? TimetableImport.weeks(parts[1])
            else { return nil }
            let place = parts[5].split(separator: " ").dropLast()
            return [
                "lesson_id": lesson["id"], "courseName": lesson["course_name"], "teachers": lesson["teachers"],
                "weekday": .int(day + 1), "startUnit": .int(start), "endUnit": .int(end),
                "weekIndexes": .array(weeks.map(JSON.int)), "room": .string(place.last.map(String.init) ?? ""),
            ]
        }
    }
}
