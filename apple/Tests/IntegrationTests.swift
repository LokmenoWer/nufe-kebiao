import Foundation
import Testing
@testable import KebiaoCore

private let destination = PlannerDestination(identifier: "private-test-list", title: "南财课表")
private func exampleTask() -> Assignment {
    Assignment(title: "作业", due: Campus.at(20 * 60, on: monday), note: "第三章", remind: true)
}
private func mirror(_ task: Assignment, id: String = "row") -> SystemReminder {
    SystemReminder(identifier: id, externalID: "external-\(id)", marker: task.id, fields: TaskFields(task))
}
private func previous(_ task: Assignment) -> [UUID: ReminderLink] {
    [task.id: ReminderLink(identifier: "row", externalID: "external-row", baseline: TaskFields(task))]
}

@Test func taskCompatibilityAndDeadline() throws {
    let old = exampleTask()
    let data = try JSONEncoder().encode(old)
    #expect(!String(decoding: data, as: UTF8.self).contains("dateMode"))
    let task = try JSONDecoder().decode(Assignment.self, from: data)
    #expect(task.timing == .timed && task.alarm == old.due && task.priority == .none)
    #expect(task.isOverdue(at: old.due))
    var day = task
    day.dateMode = .allDay
    #expect(!day.isOverdue(at: task.due) && day.isOverdue(at: Campus.adding(1, to: monday)))
    #expect(day.alarm == nil)
    var none = task
    none.dateMode = .undated
    #expect(none.day == nil && none.deadline == nil && none.alarm == nil)
    #expect(!none.isOverdue(at: .distantFuture))
    #expect([none, day, task].pendingTasks() == [task, day, none])
    #expect(Assignment.linkID(task.url) == task.id)
    #expect(Assignment.linkID(URL(string: "https://tasks?task=\(task.id)")) == nil)
    #expect(TaskPriority(systemValue: 4) == .high && TaskPriority(systemValue: 7) == .low)
}

@Test func importsAndExportsIndependentRowsOnlyOnce() throws {
    let local = exampleTask()
    var remote = exampleTask()
    remote.dateMode = .undated
    remote.priorityValue = .high
    var row = mirror(remote)
    row.marker = nil
    let first = try ReminderMerge(local: [local], remote: [row], previous: [:], now: monday)
    #expect(first.writes == [local] && first.deletes.isEmpty)
    #expect(first.tasks.count == 2 && first.tasks[1].timing == .undated && first.tasks[1].priority == .high)
    let next = try ReminderMerge(
        local: first.tasks, remote: [row, mirror(local, id: "other")], previous: first.links, now: monday)
    #expect(next.writes.isEmpty && next.deletes.isEmpty && next.tasks == first.tasks)
    let stable = try ReminderMerge(
        local: next.tasks, remote: [mirror(local, id: "other"), row], previous: next.links, now: monday)
    #expect(stable.writes.isEmpty && stable.links == next.links && stable.tasks == first.tasks)
}

@Test func linksSurviveNewIdentifiersAndCopiedURLs() throws {
    let item = exampleTask()
    var moved = mirror(item, id: "after-reset")
    moved.externalID = "external-row"
    moved.marker = nil
    moved.fields?.done = true
    let plan = try ReminderMerge(local: [item], remote: [moved], previous: previous(item), now: monday)
    #expect(plan.tasks.first?.done == true && plan.links[item.id]?.identifier == moved.identifier)
    #expect(plan.writes.isEmpty && plan.removed.isEmpty)
    let copy = try ReminderMerge(
        local: [item], remote: [mirror(item), mirror(item, id: "copy")], previous: previous(item), now: monday)
    #expect(copy.tasks.count == 2 && Set(copy.tasks.map(\.id)).count == 2)
    #expect(copy.writes.isEmpty && copy.links[item.id]?.identifier == "row")
    #expect(throws: CampusError.self) {
        try ReminderMerge(local: [item], remote: [mirror(item), mirror(item)], previous: previous(item), now: monday)
    }
}

@Test func twoWayTaskFieldsAndConflicts() throws {
    let item = exampleTask()
    var local = item
    local.note = "作业要附图"
    local.course = TaskCourse(SampleTerm.make(now: monday).courses[0], term: 1)
    var remote = mirror(item)
    remote.fields?.done = true
    remote.fields?.date = .day(monday)
    remote.fields?.priority = .medium
    let plan = try ReminderMerge(local: [local], remote: [remote], previous: previous(item), now: monday)
    let merged = try #require(plan.tasks.first)
    #expect(merged.note == local.note && merged.done && merged.priority == .medium)
    #expect(merged.course == local.course && merged.timing == .allDay && !merged.remind)
    #expect(plan.writes == [merged] && plan.removed.isEmpty)
    remote.fields?.note = "系统里更新的内容"
    let conflict = try ReminderMerge(local: [local], remote: [remote], previous: previous(item), now: monday)
    #expect(conflict.tasks.first?.note == local.note)
    #expect(conflict.removed.first?.conflict == true && conflict.removed.first?.task.note == remote.fields?.note)
}

@Test func deleteOnlyExplicitUnchangedItemsAndRecoverFromTrash() throws {
    let item = exampleTask()
    var book = Sample.notebook(now: monday)
    book.assignments = [item]
    book.taskList = ReminderConnection(list: destination, links: previous(item))
    book.removeTask(item.id, now: monday)
    let links = try #require(book.taskList?.links)
    let result = try ReminderMerge(local: [], remote: [mirror(item)], previous: links, now: monday)
    #expect(result.deletes == ["row"] && result.tasks.isEmpty && result.links.isEmpty)
    var edited = mirror(item)
    edited.fields?.title = "系统新标题"
    let race = try ReminderMerge(local: [], remote: [edited], previous: links, now: monday)
    #expect(race.deletes.isEmpty && race.tasks.first?.title == "系统新标题")
    let id = try #require(book.removedTasks?.first?.id)
    book.restoreTask(id, now: monday)
    #expect(book.assignments == [item] && book.taskList?.links[item.id]?.pendingDelete == false)
    let fromSystem = try ReminderMerge(local: [item], remote: [], previous: previous(item), now: monday)
    #expect(fromSystem.tasks.isEmpty && fromSystem.removed.first?.task == item)
    var local = item
    local.title = "本机新标题"
    let keep = try ReminderMerge(local: [local], remote: [], previous: previous(item), now: monday)
    #expect(keep.writes == [local] && keep.tasks == [local])
    book.keepRemoved(fromSystem.removed, now: monday)
    book.keepRemoved([], now: Campus.adding(30, to: monday))
    #expect(book.removedTasks == nil)
}

@Test func unsupportedRemindersAreNeverRewritten() throws {
    let item = exampleTask()
    var repeating = mirror(item)
    repeating.fields = nil
    let result = try ReminderMerge(local: [item], remote: [repeating], previous: previous(item), now: monday)
    #expect(result.skipped == 1 && result.tasks == [item] && result.links == previous(item))
    #expect(result.deletes.isEmpty && result.writes.isEmpty && result.removed.isEmpty)
}

@Test func oneAlarmPerTaskAndPrivateRoute() throws {
    var book = Sample.notebook(now: monday)
    let task = exampleTask(), other = exampleTask()
    book.assignments = [task, other]
    let plan = ReminderPlan.build(
        now: monday, agenda: book.primary.agenda, exams: [], tasks: book.locallyNotifiedTasks,
        preferences: Reminders(privateText: true))
    #expect(Set(plan.compactMap(\.taskID)) == [task.id, other.id])
    #expect(plan.allSatisfy { !$0.title.contains(task.title) && !$0.body.contains(task.note) })
    book.taskList = ReminderConnection(list: destination, links: previous(task))
    #expect(book.locallyNotifiedTasks == [other])
    book.assignments[0].due = Campus.adding(1, to: task.due)
    #expect(book.locallyNotifiedTasks.count == 2)
    book.assignments[0].done = true
    #expect(book.locallyNotifiedTasks == [other])
}

@Test func calendarTracksFutureChangesOnlyAndLeavesOutPrivateNotes() throws {
    var book = Sample.notebook(now: monday)
    book.current.term.courses = [
        Course(
            name: "实验", teachers: "教师私密", room: " A1", weekday: 1, weeks: [8], startUnit: 1, endUnit: 2, startMinute: 510,
            endMinute: 600,
            lessonID: 31, remark: "备注私密")
    ]
    let day = book.primary.term.monday(8)
    book.exams = [
        Exam(
            id: "custom", name: "期末", start: Campus.at(720, on: day), end: Campus.at(820, on: day), seat: "座位私密",
            custom: true)
    ]
    var calendar = CalendarConnection(list: destination)
    let before = CalendarPlan(book: book, connection: calendar, now: day)
    #expect(before.desired.count == 2)
    for (key, value) in before.desired {
        #expect(CalendarEntry.ownedKey(value.url, owner: calendar.owner) == key)
        #expect(CalendarEntry.ownedKey(value.url, owner: UUID()) == nil)
        #expect(!String(describing: value).contains("私密"))
        calendar.events[key] = CalendarReference(identifier: key, end: value.end)
    }
    book.current.term.courses[0].id = UUID()
    book.current.term.courses[0].room = "B2"
    book.current.term.courses[0].startMinute = 520
    let after = CalendarPlan(book: book, connection: calendar, now: day)
    #expect(after.desired.keys == before.desired.keys && after.desired != before.desired && after.obsolete.isEmpty)
    book.exams.removeAll()
    let deleted = CalendarPlan(book: book, connection: calendar, now: day)
    #expect(deleted.desired.count == 1 && deleted.obsolete.count == 1)
    let past = CalendarPlan(book: book, connection: calendar, now: Campus.at(820, on: day))
    #expect(past.desired.isEmpty && past.obsolete.isEmpty)
    calendar.lessons = false
    #expect(CalendarPlan(book: book, connection: calendar, now: day).obsolete.count == 2)
}

@Test func backupKeepsTaskDetailsWithoutTransferringSystemPermissions() throws {
    var book = Sample.notebook(now: monday)
    book.taskList = ReminderConnection(list: destination, links: previous(book.assignments[0]))
    book.courseCalendar = CalendarConnection(list: destination)
    book.assignments[0].priorityValue = .high
    book.assignments[0].dateMode = .undated
    book.assignments[0].course = TaskCourse(book.current.term.courses[0], term: 1)
    book.removeTask(book.assignments[1].id, now: monday)
    let restored = try PersonalArchive.open(
        PersonalArchive.create(book, password: "test-migration"), password: "test-migration")
    #expect(!restored.hasSystemSync && restored.taskList == nil && restored.courseCalendar == nil)
    #expect(restored.assignments == book.assignments && restored.removedTasks == nil)
    let local = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
    #expect(local.taskList == book.taskList && local.courseCalendar == book.courseCalendar)
}

@Test func taskWidgetSharesOnlyOptedInPendingSummaries() throws {
    var book = Sample.notebook(now: monday)
    var item = exampleTask()
    item.title = "课外计划"
    item.note = "私人内容不共享"
    item.priorityValue = .high
    var course = TaskCourse(book.primary.term.courses[0], term: book.primaryID)
    course.name = "关联标签不共享"
    item.course = course
    var done = exampleTask()
    done.done = true
    done.title = "已完成不共享"
    book.assignments = [item, done]
    book.taskList = ReminderConnection(list: destination, links: previous(item))
    func json(_ snapshot: WidgetSnapshot) throws -> String {
        String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    }
    #expect(try !json(book.widgetSnapshot(expired: false, now: monday)).contains(item.title))
    book.preferences.widgetTasks = true
    let shared = book.widgetSnapshot(expired: false, now: monday)
    let text = try json(shared)
    #expect(text.contains(item.title))
    #expect(!text.contains(destination.identifier) && !text.contains("不共享"))
    let row = try #require(shared.tasks?.rows.first)
    #expect(row.id == item.id && row.priority == .high && row.link == item.url)
    #expect(shared.tasks?.count == 1)
    #expect(!row.overdue(monday) && row.overdue(item.due))
    #expect(shared.tasks?.timeline(from: monday).contains(item.due) == true)
    book.preferences.widget = false
    #expect(book.widgetSnapshot(expired: false, now: monday).tasks == nil)
    let voice = QuickLookups.pendingTasks.describe(book, at: item.due)
    #expect(voice.contains(item.title) && voice.contains("1 项逾期") && !voice.contains("不共享"))
}

@Test func widgetTaskDatesRollOverAndBoundStorage() throws {
    let tasks = (0..<16).map { i in
        Assignment(title: "项目 \(i)", due: Campus.adding(i, to: monday), dateMode: .allDay)
    }
    let preview = WidgetTasks(tasks.reversed())
    #expect(preview.rows.count == 8 && preview.count == 16)
    let first = try #require(preview.rows.first)
    #expect(!first.overdue(Campus.at(1439, on: monday)))
    let tomorrow = Campus.adding(1, to: monday)
    #expect(first.overdue(tomorrow) && first.label(at: tomorrow).contains("逾期"))
    #expect(preview.timeline(from: monday).contains(tomorrow))
    #expect(!preview.rows.contains(where: { $0.id == tasks.last?.id }))
    let empty = WidgetTasks([Assignment(title: "无日期", due: monday, dateMode: .undated)])
    #expect(empty.rows.first?.deadline == nil)
    #expect(empty.rows.first?.label(at: tomorrow) == "无日期")
}

@Test func taskCourseFollowsRenameRemovalAndMatchingSemester() throws {
    var book = Sample.notebook(now: monday)
    var c = Course(
        name: "讨论课", weekday: 2, weeks: [9, 10], startUnit: 2, endUnit: 3, startMinute: 570, endMinute: 665, custom: true)
    book.current.additions = [c]
    let link = TaskCourse(c, term: book.selectedID)
    book.assignments[0].course = link
    let start = Campus.at(570, on: Campus.adding(1, to: book.current.term.monday(9)))
    #expect(book.nextMeeting(for: link, at: start.addingTimeInterval(-1))?.start == start)
    #expect(book.nextMeeting(for: link, at: start)?.start == Campus.adding(7, to: start))
    c.name = "讨论班"
    book.current.additions = [c]
    book.refreshTaskCourses(in: book.selectedID)
    #expect(book.assignments.first?.course?.name == "讨论班")
    var target = Sample.notebook(now: monday)
    target.assignments = []
    let key = 44
    var entry = target.current
    entry.term.semester = Semester(id: key, name: entry.term.name)
    target.books = [key: entry]
    target.selectedID = key
    target.primaryID = key
    _ = target.mergePersonalItems(from: book)
    #expect(target.assignments.first?.course == TaskCourse(c, term: key))
    target.removeCustomCourse(c)
    #expect(target.current.additions.isEmpty && target.assignments.first?.course == nil)
    #expect(target.assignments.count == book.assignments.count)
    let task = book.assignments[0]
    book.removeTask(task.id, now: monday)
    book.unlinkTasks(from: book.selectedID)
    #expect(book.removedTasks?.first?.task.course == nil)
}

@Test func explicitReconnectionPreservesNewerRemindersAndDoesNotDuplicateArchives() throws {
    let active = exampleTask()
    var fromArchive = active
    fromArchive.remind = false
    var imported = exampleTask()
    imported.title = "由系统新建"
    var linked = mirror(imported, id: "external")
    linked.marker = nil
    imported.id = UUID()
    imported.remind = false
    let plan = try ReminderMerge(
        local: [fromArchive, imported], remote: [mirror(active), linked], previous: [:], now: monday, recovering: true)
    #expect(plan.tasks.count == 2 && plan.tasks.allSatisfy(\.remind))
    #expect(plan.writes.isEmpty && plan.removed.isEmpty && plan.deletes.isEmpty)
    #expect(plan.links[imported.id]?.identifier == "external")
    var changed = mirror(active)
    changed.fields?.title = "换机后新内容"
    changed.fields?.done = true
    let conflict = try ReminderMerge(local: [fromArchive], remote: [changed], previous: [:], now: monday, recovering: true)
    #expect(conflict.tasks.first?.done == true && conflict.tasks.first?.title == "换机后新内容")
    #expect(conflict.writes.isEmpty && conflict.removed.first?.task == fromArchive)
    #expect(conflict.removed.first?.conflict == true)
    let unrelated = try ReminderMerge(local: [imported], remote: [linked], previous: [:], now: monday)
    #expect(unrelated.tasks.count == 2)
}

@Test func onlyConfirmedUnfinishedFutureAlarmsBelongToReminders() throws {
    let task = exampleTask()
    var book = Sample.notebook(now: monday)
    book.assignments = [task]
    #expect(book.confirmedTaskAlarms(at: monday).isEmpty)
    book.taskList = ReminderConnection(list: destination, links: previous(task))
    #expect(book.confirmedTaskAlarms(at: monday) == [task] && book.locallyNotifiedTasks.isEmpty)
    #expect(book.confirmedTaskAlarms(at: task.due).isEmpty)
    book.assignments[0].done = true
    #expect(book.confirmedTaskAlarms(at: monday).isEmpty)
    book.assignments[0].done = false
    book.assignments[0].due = Campus.adding(2, to: monday)
    #expect(book.confirmedTaskAlarms(at: monday).isEmpty && book.locallyNotifiedTasks.count == 1)
}

@Test func unsupportedTaskStatusAndAlarmAreIndependentOfHistoricalLinks() throws {
    var item = exampleTask()
    var repeated = mirror(item)
    repeated.fields = nil
    var book = Sample.notebook(now: monday)
    book.assignments = [item]
    var link = ReminderConnection(list: destination, links: previous(item))
    #expect(link.state(of: item) == .current)
    item.note = "已改"
    #expect(link.state(of: item) == .pending)
    let plan = try ReminderMerge(local: [item], remote: [repeated], previous: link.links, now: monday)
    #expect(plan.unsupported == [item.id] && plan.skipped == 1 && plan.writes.isEmpty)
    link.unsupported = plan.unsupported
    #expect(link.state(of: item) == .special)
    book.taskList = link
    #expect(book.locallyNotifiedTasks.map(\.id) == [item.id])
    repeated.specialAlarm = item.due
    let withAlarm = try ReminderMerge(local: [item], remote: [repeated], previous: link.links, now: monday)
    book.taskList?.specialAlarms = withAlarm.specialAlarms
    #expect(book.confirmedTaskAlarms(at: monday).map(\.id) == [item.id])
    #expect(book.locallyNotifiedTasks.isEmpty)
    book.removeTask(item.id, now: monday)
    #expect(book.taskList?.links.isEmpty == true)
    #expect(book.assignments.isEmpty && book.removedTasks?.first?.task.id == item.id)
}

@Test func disconnectCanLeaveExistingSystemAlarmOrOptInToLocalNotifications() {
    let item = exampleTask(), local = exampleTask()
    var book = Sample.notebook(now: monday)
    book.assignments = [item, local]
    book.taskList = ReminderConnection(list: destination, links: previous(item))
    book.taskList?.list.enabled = false
    #expect(book.taskList?.state(of: item) == .paused)
    var keep = book
    book.unlinkReminders(keepLocalAlarms: false, now: monday)
    #expect(book.assignments.map(\.id) == [item.id, local.id])
    #expect(book.taskList == nil && book.locallyNotifiedTasks == [local])
    keep.unlinkReminders(keepLocalAlarms: true, now: monday)
    #expect(keep.taskList == nil && keep.locallyNotifiedTasks == [item, local])
}

@Test func calendarOriginIsStrictAndPublishedTitleSurvivesReload() throws {
    let owner = UUID()
    let item = CalendarEntry(
        source: "exam/T", title: "一场考试", location: "A", start: monday, end: Campus.at(75, on: monday), owner: owner,
        exam: true)
    #expect(CalendarEntry.reference(item.url)?.key == item.key)
    #expect(CalendarEntry.reference(item.url)?.owner == owner)
    let candidates = [
        item.url.absoluteString + "&event=" + item.key,
        item.url.absoluteString + "&calendar=" + owner.uuidString,
        item.url.absoluteString.replacingOccurrences(of: "exams", with: "tasks"),
        item.url.absoluteString.replacingOccurrences(of: item.key, with: "arbitrary"),
    ]
    for raw in candidates { #expect(CalendarEntry.reference(URL(string: raw)) == nil) }
    let reference = CalendarReference(identifier: "item", end: item.end, externalID: "server", published: item)
    let encoded = try JSONEncoder().encode(reference)
    #expect(try JSONDecoder().decode(CalendarReference.self, from: encoded) == reference)
    let old = try JSONDecoder().decode(CalendarReference.self, from: Data(#"{"identifier":"old","end":123456}"#.utf8))
    #expect(old.published == nil && old.externalID == nil)
}

@Test func taskFiltersKeepSameNamesInDifferentSemestersSeparate() {
    var first = exampleTask()
    let lesson = Course(name: "软件工程", weekday: 1, weeks: [1], startUnit: 2, endUnit: 3)
    first.course = TaskCourse(lesson, term: 131)
    var second = first
    second.course = TaskCourse(lesson, term: 132)
    var filter = TaskScope(courseID: first.course?.id, priority: .some(.none), timing: .timed)
    #expect(filter.active && filter.includes(first, matching: "软件"))
    #expect(!filter.includes(second, matching: "第三章"))
    filter.courseID = ""
    #expect(!filter.includes(first, matching: ""))
    #expect(filter.includes(exampleTask(), matching: "第三章"))
    filter.priority = .high
    #expect(!filter.includes(exampleTask(), matching: "第三章"))
    #expect(!TaskScope().active)
}

@Test func missingDedicatedListRetainsLocalItemsAndFallsBackToLocalQueue() {
    let task = exampleTask()
    var book = Sample.notebook(now: monday)
    book.assignments = [task]
    book.taskList = ReminderConnection(list: destination, links: previous(task), listMissing: true)
    #expect(book.assignments == [task] && book.taskList?.links[task.id]?.baseline == TaskFields(task))
    #expect(book.confirmedTaskAlarms(at: monday).isEmpty)
    #expect(book.locallyNotifiedTasks == [task])
    #expect(book.taskList?.state(of: task) == .pending)
    book.taskList?.listMissing = nil
    #expect(book.confirmedTaskAlarms(at: monday) == [task])
}
