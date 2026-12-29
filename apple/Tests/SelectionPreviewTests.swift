import Foundation
import Testing
@testable import KebiaoCore

private let turn: JSON = [
    "student_id": 5, "id": 41, "name": "体育专项", "start_at": .number(monday.timeIntervalSince1970),
    "end_at": .number(monday.timeIntervalSince1970 + 3600), "token": "must-not-save",
]
private let catalog: JSON = [
    "turn": turn,
    "lessons": [
        ["id": 55, "name": "网球", "teachers": ["王老师"], "request": "must-not-save", "selected": true],
        ["id": 56, "name": "田径", "course_pack": 123, "time": "周六"],
    ],
    "cache": "must-not-save",
    "tabs": [["id": "public", "label": "公共课程", "query": "must-not-save"]],
]

@Test func selectionViewsAreTimeLimitedReadOnlyAndExcludePrivateServerFields() throws {
    var book = Sample.notebook(now: monday)
    book.keepSelectionPreview(
        .turns, result: ["turns": [turn], "plans": [["id": 12, "events": ["must-not-save"]]]], now: monday)
    let request = AcademicRequest.catalog(5, 41, "public")
    book.keepSelectionPreview(request, result: catalog, now: monday)
    let list = try #require(book.selectionFallback(for: .turns, now: monday))
    #expect(list["stale"].yes && list["plans"] == .null && list["turns"][0]["name"].text == "体育专项")
    let info = try #require(book.selectionFallback(for: request, now: monday))
    #expect(info["stale"].yes && info["preview_time"].date == monday)
    #expect(info["lessons"][0]["teachers"].strings == ["王老师"] && info["lessons"][0]["selected"].yes)
    #expect(info["lessons"][1].isCoursePack)
    let copy = try JSONEncoder().encode(book.selectionPreview)
    #expect(!String(decoding: copy, as: UTF8.self).contains("must-not-save"))
    #expect(book.selectionFallback(for: .catalog(11, 41, "public"), now: monday) == nil)
    #expect(book.selectionFallback(for: .catalog(5, 41, ""), now: monday) == nil)
    #expect(book.selectionFallback(for: .plans, now: monday) == nil)
    #expect(book.selectionFallback(for: request, now: Campus.adding(1, to: monday)) == nil)
    #expect(book.selectionFallback(for: .turns, now: Campus.adding(6, to: monday)) != nil)
    #expect(book.selectionFallback(for: .turns, now: Campus.adding(7, to: monday)) == nil)
    book.preferences.selectionOffline = false
    #expect(book.selectionFallback(for: .turns, now: monday) == nil)
    book.preferences.selectionOffline = true
    book.id = UUID()
    #expect(book.selectionFallback(for: request, now: monday) == nil)
}

@Test func previewsAreBoundedAndCannotUseADifferentTurnOrAnOldResponse() throws {
    let owner = UUID()
    var state = SelectionPreview(owner: owner, source: .school)
    for i in 1...9 { state.store(.catalog(5, 41, "scope\(i)"), value: catalog, now: monday) }
    #expect(state.count == SelectionPreview.limit)
    #expect(state.local(.catalog(5, 41, "scope1"), now: monday) == nil)
    let request = AcademicRequest.catalog(5, 41, "scope9")
    state.store(request, value: ["lessons": [], "stale": true], now: monday)
    state.store(request, value: ["lessons": [], "active_scope": "scope3"], now: monday)
    #expect(state.local(request, now: monday)?["lessons"].list.count == 2)
    #expect(throws: CampusError.self) { try AcademicRequest.catalog(5, 1, "").validate(catalog) }
    #expect(throws: CampusError.self) { try AcademicRequest.catalog(12, 41, "").validate(catalog) }
    state.prune(at: Campus.adding(2, to: monday))
    #expect(state.count == 0)
}

@Test func selectionCheckIsOptInAndSkipsBaselinesStaleRecordsAndNaturalEndings() throws {
    var settings = Reminders()
    #expect(!settings.watchSelection)
    settings.watchSelection = true
    let saved = try JSONEncoder().encode(settings)
    #expect(try JSONDecoder().decode(Reminders.self, from: saved).watchSelection)
    let initial = try #require(SelectionCheck(["turns": []], at: monday))
    let current = try #require(SelectionCheck(["turns": [turn]], at: monday))
    #expect(!current.changed(from: nil, at: monday))
    #expect(current.changed(from: initial, at: monday))
    #expect(!current.changed(from: current, at: monday))
    #expect(initial.changed(from: current, at: monday))
    #expect(!initial.changed(from: current, at: Campus.at(60, on: monday)))
    #expect(SelectionCheck(["turns": [turn], "stale": true], at: monday) == nil)
    let window = SelectionWindow(turn)
    #expect(window.milestones(after: monday.addingTimeInterval(-1)).count == 2)
    #expect(window.status(at: monday) == "开放中" && window.milestones(after: monday).first?.title == "选课截止")
    #expect(window.status(at: Campus.at(60, on: monday)) == "已结束")
    #expect(window.milestones(after: Campus.at(60, on: monday)).isEmpty)
    #expect(SelectionWindow(["name": "未定"]).milestones(after: monday).isEmpty)
}
