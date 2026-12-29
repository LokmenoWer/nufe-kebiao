import Foundation
import Testing
@testable import KebiaoCore

@Test func freeRoomSupportsRecurringAndClockQueriesWithoutMixingFilters() throws {
    var query = AcademicRequest.FreeQuery(
        date: "2026-09-07", units: [1, 2], campus: 2, seats: 40, type: 7, weeks: [1, 3], weekdays: [2, 4])
    try query.validate()
    let byWeek = query.schoolPayload["dateTimeSegmentCmd"]
    #expect(byWeek["weeks"] == ["1", "3"])
    #expect(byWeek["weekdays"] == [2, 4])
    #expect(byWeek["startDateTime"] == .null)
    #expect(byWeek["units"] == ["1", "2"])
    #expect(query.payload["weeks"] == [1, 3])
    query.start = 480
    query.end = 600
    #expect(throws: CampusError.self) { try query.validate() }
    query.units = []
    try query.validate()
    #expect(query.payload["start_time"].text == "08:00")
    #expect(query.schoolPayload["dateTimeSegmentCmd"]["endTime"].text == "10:00")
    query.weekdays = []
    #expect(throws: CampusError.self) { try query.validate() }
    query.weeks = []
    try query.validate()
    #expect(query.schoolPayload["dateTimeSegmentCmd"]["startDateTime"].text == "2026-09-07")
    #expect(query.summary.contains("08:00–10:00"))
    query.start = 650
    #expect(throws: CampusError.self) { try query.validate() }
}

@Test func commonFreeTimeUsesActualOptionsAndExamBoundaries() throws {
    var term = Sample.notebook(now: monday).current.term
    term.firstMonday = monday
    term.courses = []
    let options: JSON = [
        "units": [
            ["value": 1, "time": "08:00-08:50"], ["value": 2], ["value": 3], ["value": 3], ["value": 4], ["value": 14],
        ]
    ]
    let periods = CampusPeriod.list(options: options)
    #expect(periods.map(\.id) == [1, 2, 3, 4])
    #expect(periods[0].start == 480 && !periods[0].estimated)
    let empty = try ReferenceSchedule(["activities": []], base: term)
    #expect(empty.unoccupied(monday) == nil)
    let activity: JSON = ["courseName": "一班数学", "weekday": 1, "weekIndexes": [1], "startUnit": 2, "endUnit": 2]
    let partial = try ReferenceSchedule(["activities": [activity], "partial": true], base: term)
    #expect(partial.unoccupied(monday) == nil)
    let full = try ReferenceSchedule(["activities": [activity]], base: term)
    let mine = Course(
        name: "本机课程", weekday: 1, weeks: [1], startUnit: 3, endUnit: 3, startMinute: 610, endMinute: 640, custom: true)
    let exam = Exam(id: "e", name: "考试", start: Campus.at(450, on: monday), end: Campus.at(495, on: monday))
    let adjacent = Exam(id: "e2", name: "其他", start: Campus.at(685, on: monday), end: Campus.at(705, on: monday))
    let free = full.unoccupied(
        monday, comparing: Agenda(term, additions: [mine]), exams: [exam, adjacent], periods: periods)
    #expect(free == [4])
    #expect(full.unoccupied(Campus.adding(-1, to: monday)) == nil)
}

@Test func allLessonSearchKeysUseOneRequestedPage() throws {
    #expect(try LessonSearchKey.name.params("C++", page: 2) == ["courseNameZhLike": "C++", "queryPage__": "2,100"])
    #expect(try LessonSearchKey.courseCode.params("M1", page: 1)["courseCodeLike"] == "M1")
    #expect(try LessonSearchKey.code.params("T101", page: 3)["codeLike"] == "T101")
    #expect(try LessonSearchKey.teacher(42).params("王", page: 1)["teacherAssoc"] == "42")
    #expect(throws: CampusError.self) { try LessonSearchKey.teacher(0).params("", page: 1) }
    #expect(throws: CampusError.self) { try LessonSearchKey.name.params("", page: 1001) }
}

@Test func lessonFilterRequiresKnownCapacityAndChecksLocalAndPartialSchedules() throws {
    var term = Sample.notebook(now: monday).current.term
    term.firstMonday = monday
    term.courses = [
        Course(name: "自建", weekday: 1, weeks: [3], startUnit: 1, endUnit: 2, startMinute: 500, endMinute: 585, custom: true)
    ]
    let row: JSON = [
        "id": 5, "course_name": "教务课程", "teachers": ["教师A"], "remaining": 1,
        "schedule": "第1–8（单）周 周一 第 2 至 3 节 仙林校区 一教 教师A；2,4周 星期日 6节 二教",
    ]
    let periods = CampusPeriod.list(options: nil)
    let event = Exam(
        id: "e", name: "机试", start: Campus.at(810, on: Campus.adding(13, to: monday)),
        end: Campus.at(880, on: Campus.adding(13, to: monday)))
    let match = LessonMatch(row, term: term, periods: periods, exams: [event])
    #expect(match.courses.count == 2)
    #expect(match.courses.first?.weeks == [1, 3, 5, 7])
    #expect(match.courses.last?.room == "二教")
    #expect(match.record["conflicts"].strings.contains("自建"))
    #expect(match.record["conflicts"].strings.contains("考试 · 机试"))
    #expect(!match.matches("", day: 1, available: true, avoid: true))
    #expect(match.matches("教师A", day: 7, available: true, avoid: false))
    #expect(!match.matches("", day: 4, available: false, avoid: false))
    let odd = LessonMatch(["course_name": "A", "schedule": "2周 星期一 1~2节"], term: term, periods: periods)
    #expect(odd.clear && !odd.matches("", day: 0, available: true, avoid: true))
    let mixed = LessonMatch(
        ["course_name": "B", "schedule": "待定；1周 星期二 1~2节", "remaining": 0], term: term, periods: periods)
    #expect(mixed.uncertain && !mixed.clear)
    #expect(!mixed.matches("", day: 0, available: true, avoid: false))
}
