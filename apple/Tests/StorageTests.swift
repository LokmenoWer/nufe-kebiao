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
