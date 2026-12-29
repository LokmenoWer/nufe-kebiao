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
        case .lessons, .teachers: "全校开课"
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
            guard result["grades"].isArray else { throw CampusError.invalid("教务系统未返回过程成绩明细。") }
            func cells(_ text: String) -> JSON { .array(text.components(separatedBy: ",").map(JSON.string)) }
            return [
                "lesson": result["codeAndAdminClass"], "titles": cells(result["title"].text),
                "rows": .array(result["grades"].strings.map(cells)),
            ]
        case .notices:
            let data = try await json("/student/my-notification/get-notices")
            let alerts = try await json("/student/ws/notification/get-alert-notifications")
            guard data["notices"].isArray && alerts["alertNotifications"].isArray else {
                throw CampusError.invalid("未找到通知列表。")
            }
            let notices = (data["notices"].list + alerts["alertNotifications"].list).map { row -> JSON in
                [
                    "id": row["id"], "title": .string(row.pick("title", "item")),
                    "content": .string(row["content"].text.plainHTML),
                    "send_time": .string(row.pick("sendDateTime", "createDateTime")), "read": row["read"],
                    "force_confirm": .bool(row["forceConfirm"].yes), "archived": .bool(row["archived"].yes),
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
            try query.validate()
            let data = try await json("/student/ws/room-borrow/free-list", body: query.schoolPayload)
            guard data["roomList"].isArray else { throw CampusError.invalid("未找到空教室查询结果。") }
            let rooms = data["roomList"].list.map { row -> JSON in
                [
                    "id": row["id"], "name": row["nameZh"], "seats": row["seatsForLesson"],
                    "type": row["roomType"]["nameZh"],
                    "campus": row["building"]["campus"]["nameZh"], "building": row["building"]["nameZh"],
                    "floor": row["floor"], "remark": row["remark"],
                ]
            }
            return ["rooms": .array(rooms)]
        case .textbooks(let sid):
            let data = try await json(for: .textbooks) { studentID in
                ("/student/for-std/my-textbook/search", ["semesterAssoc": "\(sid)", "studentId": "\(studentID)"])
            }
            return try AcademicParser.textbooks(data, semester: sid)
        case .otherExams:
            return try AcademicParser.otherExams(await html("/student/for-std/other-exam-signup"))
        case .studentInfo:
            return try AcademicParser.studentInfo(await html("/student/for-std/student-info"))
        case .classes(let grade):
            var params = ["enabled": "true", "bizTypeId": "2"]
            if !grade.isEmpty { params["grades[]"] = grade }
            let data = try await json("/student/ws/adminclass/search-adminclass", query: params)
            guard data.isArray else { throw CampusError.invalid("学校未返回班级列表。") }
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
            return [
                "activities": .array(lessons.flatMap(AcademicParser.activities)), "lessons": .array(lessons),
                "current_week": data["currentWeek"], "semester_id": data["semester"]["id"],
                "partial": .bool(
                    lessons.contains { AcademicParser.activities($0).count != AcademicParser.segments($0).count }),
            ]
        case .teachers(let name):
            guard (1...80).contains(name.trimmed.count) else { throw CampusError.invalid("请输入教师姓名。") }
            let data = try await json(
                "/student/ws/teacher/query-by-term", query: ["term": name.trimmed, "teaching": "true", "zaiZhi": "true"])
            guard data.isArray else { throw CampusError.invalid("未能取得教师查询结果。") }
            return [
                "teachers": .array(
                    data.list.compactMap { item -> JSON? in
                        guard let id = item["id"].int, id > 0 else { return nil }
                        return [
                            "id": .int(id), "name": .string(item.pick("nameZh", "name", "text").or(name)),
                            "department": item["department"]["nameZh"],
                        ]
                    })
            ]
        case .lessons(let sid, let query, let available, let avoid, let page, let match):
            let params = try match.params(query, page: page)
            let data = try await json(for: .lessons) { studentID in
                ("/student/for-std/lesson-search/semester/\(sid)/search/\(studentID)", params)
            }
            guard data["data"].isArray else { throw CampusError.invalid("学校未返回开课列表。") }
            let total = data["_page_"]["totalRows"].int ?? data["totalRows"].int ?? data["total"].int
            let raw = data["data"].list
            let slots = CampusPeriod.list(options: nil, courses: term.courses)
            let lessons = raw.compactMap { item -> JSON? in
                let row = AcademicParser.lesson(item)
                if available && (row["remaining"].int ?? 0) <= 0 { return nil }
                let lesson = LessonMatch(row, term: term, periods: slots)
                if avoid && !lesson.clear { return nil }
                return lesson.record
            }
            let hasMore = total.map { page * 100 < $0 } ?? (raw.count == 100)
            return [
                "lessons": .array(lessons), "truncated": .bool(hasMore), "has_more": .bool(hasMore),
                "total": total.map(JSON.int) ?? .null, "page": .int(page), "semester_id": .int(sid),
            ]
        default:
            throw CampusError.invalid("该功能需要连接南财课表服务。")
        }
    }
}
