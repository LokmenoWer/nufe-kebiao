import CommonCrypto
import CryptoKit
import Foundation

/// 跨设备备份仅编码下列本地安排。不要把 Notebook、Connection 或缓存整体写入备份。
enum PersonalArchive {
    static let marker = "nufe.apple.schedule.v1"
    static let maxBytes = 8_388_608
    private static let failed = CampusError.invalid("备份无法打开，请核对密码或重新选择完整备份。")

    private struct Content: Codable {
        var primary: Int
        var selected: Int
        var terms: [TermBook]
        var exams: [Exam]
        var tasks: [Assignment]
        var favorites: [Int: String]?
        var display: Display?
    }

    /// 不携带系统授权、登录信息或展示私人信息的开关。
    struct Display: Codable, Equatable, Sendable {
        var appearance: String
        var weekFirst: Bool
        var showTeachers: Bool
        var hideWeekend: Bool
        var widgets: WidgetDisplay?

        init(_ preferences: Preferences) {
            appearance = preferences.appearance
            weekFirst = preferences.weekFirst
            showTeachers = preferences.showTeachers
            hideWeekend = preferences.hideWeekend
            widgets = preferences.widgetDisplay
        }

        func apply(to preferences: inout Preferences) {
            if ["系统", "浅色", "深色"].contains(appearance) { preferences.appearance = appearance }
            preferences.weekFirst = weekFirst
            preferences.showTeachers = showTeachers
            preferences.hideWeekend = hideWeekend
            // 旧备份没有小组件排版，不清掉本机现有的排版。此处绝不恢复共享开关。
            if let widgets { preferences.widgetDisplay = widgets }
        }
    }

    private struct Envelope: Codable {
        var format: String
        var salt: Data
        var sealed: Data
    }

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        guard (8...256).contains(password.count), password.utf8.count <= 1024 else {
            throw CampusError.invalid("备份密码须为 8 至 256 个字符。")
        }
        let input = password.precomposedStringWithCanonicalMapping.utf8CString
        var output = [UInt8](repeating: 0, count: 32)
        let code = input.withUnsafeBufferPointer { chars in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), chars.baseAddress, input.count - 1,
                    raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &output, 32)
            }
        }
        guard code == kCCSuccess else { throw failed }
        return SymmetricKey(data: output)
    }

    static func create(_ book: Notebook, password: String) throws -> Data {
        try book.validateImportedArchive()
        let display = Display(book.preferences)
        let terms = book.books.values.map {
            TermBook(term: $0.term, additions: $0.additions, notes: $0.notes, colors: $0.colors)
        }
        let payload = Content(
            primary: book.primaryID, selected: book.selectedID, terms: terms,
            exams: book.exams, tasks: book.assignments, favorites: book.favorites, display: display)
        let body = try JSONEncoder().encode(payload)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let secret = try key(password, salt: salt)
        guard let sealed = try AES.GCM.seal(body, using: secret, authenticating: Data(marker.utf8)).combined else {
            throw failed
        }
        let result = try JSONEncoder().encode(Envelope(format: marker, salt: salt, sealed: sealed))
        guard result.count <= maxBytes else { throw CampusError.invalid("备份超过 8 MB，请精简本地记录。") }
        return result
    }

    static func open(_ data: Data, password: String) throws -> Notebook {
        try preview(data, password: password).book
    }

    static func preview(_ data: Data, password: String) throws -> (book: Notebook, display: Display?) {
        guard data.count <= maxBytes, let file = try? JSONDecoder().decode(Envelope.self, from: data),
            file.format == marker, file.salt.count == 16,
            let box = try? AES.GCM.SealedBox(combined: file.sealed)
        else { throw failed }
        let secret = try key(password, salt: file.salt)
        guard let clear = try? AES.GCM.open(box, using: secret, authenticating: Data(marker.utf8)),
            let payload = try? JSONDecoder().decode(Content.self, from: clear),
            (1...150).contains(payload.terms.count), payload.tasks.count <= 10000, payload.exams.count <= 5000,
            let first = payload.terms.first(where: { $0.term.id == payload.primary })
        else { throw failed }
        let sorted = payload.terms.sorted { $0.term.firstMonday > $1.term.firstMonday }
        let data = ImportedTerm(term: first.term, student: Student(), semesters: sorted.map(\.term.semester))
        var book = Notebook(data, connection: .file)
        book.books = [:]
        for entry in sorted {
            guard book.books[entry.term.id] == nil else { throw failed }
            book.books[entry.term.id] = TermBook(
                term: entry.term, additions: entry.additions,
                notes: entry.notes, colors: entry.colors)
        }
        book.selectedID = payload.selected
        book.assignments = payload.tasks.map { row in
            var item = row
            item.remind = false
            return item
        }
        book.exams = payload.exams
        book.favorites = payload.favorites ?? [:]
        payload.display?.apply(to: &book.preferences)
        // 离线恢复不会默认将私人数据发布到系统表面。
        book.preferences.widget = false
        try book.validateImportedArchive()
        return (book, payload.display)
    }
}

extension Notebook {
    func validateImportedArchive() throws {
        guard (1...150).contains(books.count), assignments.count <= 10000, exams.count <= 5000 else {
            throw CampusError.invalid("备份条目过多，请精简后重试。")
        }
        try validate()
    }

    func validateScheduleValues() throws {
        let problem = CampusError.invalid("课表中存在重复或无效的记录，请检查导入内容。")
        func safe(_ date: Date) -> Bool {
            (-3_200_000_000...7_300_000_000).contains(date.timeIntervalSince1970)
        }
        guard Set(assignments.map(\.id)).count == assignments.count, Set(exams.map(\.id)).count == exams.count,
            assignments.allSatisfy({ safe($0.due) && !$0.title.trimmed.isEmpty }),
            favorites.keys.allSatisfy({ $0 > 0 }),
            exams.allSatisfy({
                !$0.id.isEmpty && !$0.name.trimmed.isEmpty && safe($0.start) && safe($0.end) && $0.start < $0.end
            })
        else { throw problem }
        for item in books.values {
            let term = item.term
            guard term.id > 0, (1...61).contains(term.weeks), safe(term.firstMonday), safe(term.updated),
                Campus.day(term.firstMonday) == term.firstMonday, !term.name.trimmed.isEmpty
            else { throw problem }
            if let range = term.range {
                guard safe(range.lowerBound), safe(range.upperBound),
                    range.lowerBound >= Campus.adding(-14, to: term.firstMonday), range.upperBound <= term.lastDay
                else { throw problem }
            }
            let courses = term.courses + item.additions
            guard Set(courses.map(\.id)).count == courses.count,
                courses.reduce(0, { $0 + $1.weeks.count }) <= 24000,
                !term.courses.contains(where: \.custom), item.additions.allSatisfy(\.custom)
            else { throw problem }
            for course in courses {
                guard !course.name.trimmed.isEmpty, (1...7).contains(course.weekday),
                    (0...48).contains(course.startUnit), (course.startUnit...48).contains(course.endUnit),
                    !course.weeks.isEmpty, course.weeks == Set(course.weeks).sorted(),
                    course.weeks.allSatisfy({ (1...term.weeks).contains($0) }),
                    course.startMinute.map({ (0...1439).contains($0) }) != false,
                    course.endMinute.map({ (0...1439).contains($0) }) != false
                else { throw problem }
                if let start = course.startMinute, let end = course.endMinute, start >= end { throw problem }
                if course.custom && (course.clock.isEmpty || !(1...13).contains(course.startUnit) || course.endUnit > 13) {
                    throw problem
                }
                if course.startUnit == 0 && course.clock.isEmpty { throw problem }
            }
        }
    }
}
