import Foundation
import Testing
@testable import KebiaoCore

func fixture(_ relative: String) throws -> Data {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent(relative))
}

let monday = Campus.date("2026-09-07")!

@Test func calendarArithmetic() {
    #expect(Campus.week(monday.addingTimeInterval(-1), since: monday) == 0)
    #expect(Campus.week(Campus.adding(7, to: monday), since: monday) == 2)
    #expect(Campus.weekday(Campus.adding(6, to: monday)) == 7)
    #expect(Campus.clock(Campus.at(500, on: monday)) == "08:20")
    #expect(Campus.date("2026-02-29") == nil)
    #expect(Campus.minute("24:00") == nil)
    #expect(Campus.minute("08:20:00") == 500)
}

@Test func weekExpressions() throws {
    #expect(try TimetableImport.weeks("1~3,5~7(单),8~12") == [1, 2, 3, 5, 7, 8, 9, 10, 11, 12])
    #expect(try TimetableImport.weeks("第 1 至 8 周、10–16周（双）") == [2, 4, 6, 8, 10, 12, 14, 16])
    #expect(try TimetableImport.weeks("1-6单,7-12双") == [1, 3, 5, 8, 10, 12])
    #expect(throws: CampusError.self) { try TimetableImport.weeks("1~80") }
    #expect(throws: CampusError.self) { try TimetableImport.weeks("5,6,,2") }
    #expect(Course.weekText([1, 2, 3, 5, 7, 8]) == "1–3、5、7–8")
}

@Test func realRepositoryFixtures() throws {
    let prefix = "android/app/src/test/resources/timetable/"
    let page = try SchoolPage(String(decoding: fixture(prefix + "course.html"), as: UTF8.self))
    #expect(page.current == Semester(id: 901, name: "2026-2027-1"))
    #expect(page.semesters.count == 2)
    let imported = try TimetableImport.school(
        page: page, semester: page.current,
        printData: JSON.parse(fixture(prefix + "print-data.json")), detail: JSON.parse(fixture(prefix + "detail.json")))
    #expect(imported.term.firstMonday == monday)
    #expect(imported.term.courses.count == 2)
    #expect(imported.term.courses[0].teachers.contains("甲老师"))
    #expect(!imported.term.courses[0].teachers.contains("工号"))
    #expect(imported.term.courses[1].clock == "08:20–09:45")
    #expect(imported.term.courses[1].room == "B楼")
    #expect(Agenda(imported.term).meetings.count == 5)
    let output = String(decoding: try JSONEncoder().encode(imported.term), as: UTF8.self)
    #expect(!output.contains("不得持久化"))
    #expect(!output.contains("personId"))
    #expect(!output.contains("secret"))
    let sample = try TimetableImport.timetable(JSON.parse(fixture("examples/sample_timetable.json")), monday: monday)
    #expect(sample.term.courses.count == 21)
    #expect(sample.student.name == "示例同学")
    #expect(Agenda(sample.term).next(after: monday) != nil)
}

@Test func malformedDataCannotReplaceTimetable() throws {
    let base: JSON = ["semester_id": 1, "week1_monday": "2026-09-08", "activities": []]
    #expect(throws: CampusError.self) { try TimetableImport.timetable(base) }
    #expect(throws: CampusError.self) { try TimetableImport.courses(["x", "y"]) }
    #expect(throws: CampusError.self) { try TimetableImport.courses([["courseName": "甲", "weekday": 8, "startUnit": 2]]) }
    #expect(throws: CampusError.self) {
        try TimetableImport.courses([["courseName": "甲", "weekday": 2, "startUnit": 1, "weekIndexes": [61]]])
    }
    #expect(throws: CampusError.self) { try SchoolPage("var personId=10; currentSemester={'nested':{'id':9}}") }
    #expect(throws: CampusError.self) { try FeedImport(["has_calendar": true, "week": ["days": []]]) }
}

@Test func originRestrictions() throws {
    for invalid in [
        "https://jwxt.nufe.edu.cn.example.org/", "https://jwxt.nufe.edu.cn:444/",
        "https://other@authserver.nufe.edu.cn/", "http://jwxt.nufe.edu.cn/", "file:///student/",
    ] {
        #expect(!School.allows(URL(string: invalid)!))
    }
    #expect(School.isCoursePage(School.timetable))
    #expect(!School.isCoursePage(School.sso))
    for invalid in [
        "http://kebiao.nufe.wiki", "https://user:pass@a.org", "https://host.org/#frag",
        "https://host.org?key=123", "https://host.org/a/../b",
    ] {
        #expect(throws: CampusError.self) { try ServiceAddress(invalid) }
    }
    let address = try ServiceAddress("https://example.org/kebiao/")
    #expect(address.origin == "https://example.org")
    #expect(try address.endpoint("/api/me").absoluteString == "https://example.org/kebiao/api/me")
    #expect(throws: CampusError.self) { try address.endpoint("https://example.org") }
    #expect(throws: CampusError.self) { try ServiceAddress.feed("https://example.org/ics/aaaaaaaaaaaaa.ics") }
}

@Test func serviceCalendarIsScopedToItsSemester() throws {
    let first: JSON = ["semester_id": 222, "week1_monday": "2026-09-07", "activities": []]
    let prior = try TimetableImport.service(first, monday: nil, previous: nil).term
    let same: JSON = ["semester_id": 222, "activities": []]
    #expect(try TimetableImport.service(same, monday: nil, previous: prior).term.firstMonday == monday)
    let new: JSON = ["semester_id": 223, "activities": []]
    #expect(throws: CampusError.self) { try TimetableImport.service(new, monday: nil, previous: prior) }
    let manual = Campus.adding(140, to: monday)
    #expect(try TimetableImport.service(new, monday: manual, previous: prior).term.firstMonday == manual)
    #expect(try TimetableImport.service(first, monday: manual, previous: nil).term.firstMonday == monday)
}

@Test func subscriptionWeeksAndRangeAreValidated() throws {
    func feed(_ secondWeek: JSON) -> JSON {
        let rows: [JSON] = (0..<14).map { i in
            ["date": .string(Campus.ymd(Campus.adding(i, to: monday))), "lessons": []]
        }
        return [
            "has_calendar": true,
            "week": ["monday": "2026-09-07", "days": .array(Array(rows.prefix(7)))],
            "next_week": ["week": secondWeek, "days": .array(Array(rows.suffix(7)))],
        ]
    }
    let before = try FeedImport(feed(.null))
    #expect(before.term.label(for: monday) == "开学前")
    #expect(before.term.label(for: Campus.adding(13, to: monday)) == "开学前")
    let value = try FeedImport(feed(2))
    #expect(value.term.firstMonday == monday)
    #expect(value.term.range == monday...Campus.adding(13, to: monday))
    #expect(throws: CampusError.self) { try FeedImport(feed(.string(String(Int.min)))) }
    #expect(throws: CampusError.self) { try FeedImport(feed(62)) }
}
