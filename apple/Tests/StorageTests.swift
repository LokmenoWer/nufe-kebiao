import CryptoKit
import Foundation
import Testing
@testable import KebiaoCore

private func archiveExample() -> Notebook {
    var book = Sample.notebook(now: monday)
    book.connection = .web(ServiceCredentials(address: .primary, cookies: [], csrf: "not-in-a-backup"))
    book.student = Student(name: "个人身份不应导出", code: "2023910077")
    book.cache["grades.1"] = AcademicCache(value: ["grades": [["name": "不应导出成绩"]]], date: monday)
    let course = Course(
        name: "手动课程", weekday: 1, weeks: [1, 2], startUnit: 1, endUnit: 2,
        startMinute: 500, endMinute: 585, custom: true)
    book.current.additions.append(course)
    book.current.notes[course.identity] = "私人备注"
    book.current.colors[course.identity] = 0x00AABB
    book.assignments[0].remind = true
    book.exams[0].custom = true
    return book
}

@Test func encryptedArchiveRoundTrip() throws {
    let book = archiveExample()
    let key = "示例测试密码1234"
    let data = try PersonalArchive.create(book, password: key)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("私人备注"))
    #expect(!text.contains("not-in-a-backup"))
    #expect(!text.contains(key))
    let restored = try PersonalArchive.open(data, password: key)
    #expect(restored.kind == .file && restored.cache.isEmpty)
    #expect(restored.student.code.isEmpty && restored.student.name.isEmpty)
    #expect(!restored.preferences.widget)
    #expect(restored.current.additions == book.current.additions)
    #expect(restored.current.notes == book.current.notes)
    #expect(restored.exams == book.exams)
    #expect(restored.assignments[0].remind == false)
    #expect(throws: CampusError.self) { try PersonalArchive.open(data, password: "错误的密码wrong") }
    #expect(throws: CampusError.self) { try PersonalArchive.open(data.dropLast(10), password: key) }
    #expect(throws: CampusError.self) { try PersonalArchive.create(book, password: "1234") }
    var json = try JSON.parse(data).fields
    var raw = try #require(Data(base64Encoded: json["sealed"]?.text ?? ""))
    raw[raw.startIndex + 40] ^= 1
    json["sealed"] = .string(raw.base64EncodedString())
    let corrupt = try JSONEncoder().encode(JSON.object(json))
    #expect(throws: CampusError.self) { try PersonalArchive.open(corrupt, password: key) }
}

@Test func duplicateMergesAndProtection() throws {
    var archive = archiveExample()
    var current = Sample.notebook(now: monday)
    current.exams.removeAll()
    current.assignments.removeAll()
    let originalID = current.id
    let count = current.mergePersonalItems(from: archive)
    #expect(count == 6)
    #expect(current.id == originalID)
    #expect(current.current.additions.count == 1)
    let key = try #require(current.current.notes.keys.first)
    current.current.notes[key] = "以本机为准"
    let repeated = current.mergePersonalItems(from: archive)
    #expect(repeated == 0)
    #expect(current.current.notes[key] == "以本机为准")
    archive.current.additions[0].endUnit = 100
    #expect(throws: CampusError.self) { try archive.validateImportedArchive() }
    archive = archiveExample()
    archive.current.term.courses[0].weeks = [Int.max]
    #expect(throws: CampusError.self) { try archive.validateImportedArchive() }
    archive = archiveExample()
    archive.current.term.courses[0].startUnit = Int.max
    #expect(throws: CampusError.self) { try archive.validateImportedArchive() }
    archive = archiveExample()
    archive.assignments.append(archive.assignments[0])
    #expect(throws: CampusError.self) { try archive.validateImportedArchive() }
}

#if DEBUG
@Test func localEncryptionAndAtomicReplacement() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent(
        "test.enc")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let vault = LocalStore(file: file, testKey: SymmetricKey(size: .bits256))
    var original = archiveExample()
    #expect(try vault.restore() == nil)
    try vault.save(original)
    let encoded = try Data(contentsOf: file)
    #expect(encoded.range(of: Data("not-in-a-backup".utf8)) == nil)
    #expect(try vault.restore()?.current.notes == original.current.notes)
    let otherDevice = LocalStore(file: file, testKey: SymmetricKey(size: .bits256))
    #expect(throws: CampusError.self) { try otherDevice.restore() }
    original.selectedID = 999
    #expect(throws: CampusError.self) { try vault.save(original) }
    #expect(try Data(contentsOf: file) == encoded)
    var corrupted = encoded
    corrupted[30] ^= 1
    try corrupted.write(to: file)
    #expect(throws: CampusError.self) { try vault.restore() }
    #expect(FileManager.default.fileExists(atPath: file.path))
    try vault.erase()
    #expect(try vault.restore() == nil)
}
#endif

@Test func subscriptionAddressIsLocalToService() throws {
    let server = try ServiceAddress("https://example.org/root")
    let url = "https://example.org/root/ics/abcdefghijklmnopqrstuvwxyz.ics"
    #expect(server.subscription(url, kind: .ics)?.absoluteString == url)
    for other in [
        url + "?x=1", "https://other.org/root/ics/abcdefghijklmnopqrstuvwxyz.ics",
        "https://example.org/ics/abcdefghijklmnopqrstuvwxyz.ics",
        "https://example.org/root/ics/aaa.ics", "https://example.org/root/ics/../../invalid.ics",
        "https://example.org:440/root/ics/abcdefghijklmnopqrstuvwxyz.ics",
    ] {
        #expect(server.subscription(other, kind: .ics) == nil)
    }
    #expect(server.subscription(url, kind: .widget) == nil)
}

@Test func backupRetainsLocalDisplayAndFavoritesButDoesNotOptIntoSystemSurfaces() throws {
    var book = archiveExample()
    book.preferences.appearance = "深色"
    book.preferences.weekFirst = true
    book.preferences.widgetExamSeats = true
    book.preferences.widgetTeachers = true
    book.preferences.widgetTasks = true
    book.preferences.widgetDisplay = WidgetDisplay(
        scale: .duration, day: .tomorrow, list: true, finished: .hidden, week: .following, weekends: true)
    book.preferences.reminders.classes = true
    book.preferences.redactScores = false
    book.favorites = [101: "教学楼 101"]
    let password = "Test-only-2026"
    let backup = try PersonalArchive.create(book, password: password)
    let result = try PersonalArchive.open(backup, password: password)
    #expect(result.preferences.appearance == "深色" && result.preferences.weekFirst)
    #expect(result.favorites == book.favorites)
    #expect(result.preferences.redactScores && !result.preferences.widget && !result.preferences.widgetExamSeats)
    #expect(!result.preferences.reminders.classes && !result.hasSystemSync)
    #expect(!result.preferences.widgetTeachers && !result.preferences.widgetTasks)
    #expect(result.preferences.widgetDisplay == book.preferences.widgetDisplay)
    var current = result
    current.preferences = Preferences()
    current.preferences.widget = false
    let unchanged = current.merging(result, options: MergeOptions())
    #expect(unchanged.0.preferences == current.preferences && unchanged.1.previousDisplay == nil)
    let settings = try #require(PersonalArchive.preview(backup, password: password).display)
    let merged = current.merging(result, options: MergeOptions(display: settings))
    #expect(merged.1.previousDisplay != nil)
    #expect(merged.1.count == unchanged.1.count + 1)
    #expect(merged.0.preferences == result.preferences)
    #expect(merged.0.merging(result, options: MergeOptions(display: settings)).1.previousDisplay == nil)
    let old = try JSONDecoder().decode(
        PersonalArchive.Display.self,
        from: Data(
            #"{"appearance":"浅色","weekFirst":true,"showTeachers":false,"hideWeekend":true}"#.utf8))
    var local = merged.0.preferences
    old.apply(to: &local)
    #expect(local.widgetDisplay == settings.widgets && local.appearance == "浅色" && !local.widget)
}

@Test func ambiguousArchivesDoNotDuplicatePrivateCoursesOrResurrectRecentlyDeletedTasks() {
    let source = archiveExample()
    var target = Sample.notebook(now: monday)
    target.assignments = [source.assignments[0]]
    target.removeTask(source.assignments[0].id, now: monday)
    var first = target.current
    first.term.semester = Semester(id: 10, name: "同一天开学 A")
    var other = first
    other.term.semester = Semester(id: 20, name: "同一天开学 B")
    target.books = [10: first, 20: other]
    target.selectedID = 10
    target.primaryID = 10
    let (safe, report) = target.merging(source, options: MergeOptions())
    #expect(report.unresolved == [source.primaryID] && report.additions == 0)
    #expect(!safe.assignments.contains { $0.id == source.assignments[0].id })
    let manual = MergeOptions(target: [source.primaryID: 20])
    let (selected, after) = target.merging(source, options: manual)
    #expect(after.additions == 1 && after.mapping[source.primaryID] == 20)
    #expect(selected.books[10]?.additions.isEmpty == true && selected.books[20]?.additions.count == 1)
    #expect(selected.merging(source, options: manual).1.count == 0)
}

@Test func restoringAnAbsentSemesterPreservesExistingTermAndDetachesAccount() throws {
    var local = Sample.notebook(now: Campus.adding(140, to: monday))
    local.connection = .manual
    let original = local.primary.term
    let archive = archiveExample()
    let (book, report) = local.merging(archive, options: MergeOptions(missingTerms: true))
    #expect(report.terms == 1 && book.books.count == 2 && book.primary.term == original)
    #expect(book.kind == .manual)
    let id = try #require(report.mapping[archive.primaryID])
    #expect(id != original.id && book.books[id]?.additions.count == 1)
    try book.validate()
    var online = local
    online.connection = archive.connection
    #expect(online.merging(archive, options: MergeOptions(missingTerms: true)).1.terms == 0)
}

@Test func reducedSchoolWeeksAndOlderHoursDoNotLoseLocalWork() throws {
    var book = archiveExample()
    book.current.additions[0].weeks = [1, 23]
    let incoming = book.current.term
    _ = try book.current.replace(incoming, now: monday)
    #expect(book.current.term.weeks == 23)
    try book.validate()
    book.current.term = incoming
    book.current.term.courses[0].startMinute = 610
    book.current.term.courses[0].endMinute = 585
    #expect(throws: CampusError.self) { try book.validate() }
    book.upgradeLocalSchedule()
    try book.validate()
    #expect(book.current.term.courses[0].clock.isEmpty)
    #expect(book.current.term.courses[0].periods != nil)
    #expect(book.current.term.weeks == 23)
    #expect(book.current.additions[0].weeks == [1, 23])
    #expect(book.current.notes.values.contains("私人备注"))
    #expect(try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book)).current.term == book.current.term)
}
