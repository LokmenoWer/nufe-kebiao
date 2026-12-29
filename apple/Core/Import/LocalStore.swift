import CryptoKit
import Foundation
import Security

struct LocalStore: Sendable {
    private let file: URL
    private let keyName: String
    private let testKey: SymmetricKey?

    init() {
        var id = Bundle.main.bundleIdentifier ?? "wiki.nufe.kebiao.apple"
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestContainer") { id += ".ui-tests" }
        #endif
        let directory = URL.applicationSupportDirectory.appendingPathComponent(id, isDirectory: true)
        file = directory.appendingPathComponent("notebook-v1.enc")
        keyName = id + ".notebook.v1"
        testKey = nil
    }

    #if DEBUG
    init(file: URL, testKey: SymmetricKey) {
        self.file = file
        keyName = "tests"
        self.testKey = testKey
    }
    #endif

    private var query: [CFString: Any] {
        var value: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: keyName,
            kSecAttrAccount: "notebook", kSecAttrSynchronizable: false,
        ]
        #if os(iOS)
        value[kSecUseDataProtectionKeychain] = true
        #endif
        return value
    }

    private func key(create: Bool) throws -> SymmetricKey {
        if let testKey { return testKey }
        var lookup = query
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(lookup as CFDictionary, &result)
        if code == errSecSuccess, let bytes = result as? Data, bytes.count == 32 { return SymmetricKey(data: bytes) }
        guard code == errSecItemNotFound && create else {
            throw CampusError.invalid("钥匙串不可用，请解锁设备后重试（\(code)）。")
        }
        let secret = SymmetricKey(size: .bits256)
        var item = query
        item[kSecValueData] = secret.withUnsafeBytes { Data($0) }
        #if os(iOS)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { return try key(create: false) }
        guard status == errSecSuccess else { throw CampusError.invalid("无法保存本机密钥（\(status)）。") }
        return secret
    }

    func restore() throws -> Notebook? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        let secret = try key(create: false)
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            let clear = try AES.GCM.open(box, using: secret)
            var book = try JSONDecoder().decode(Notebook.self, from: clear)
            book.upgradeLocalSchedule()
            book.selectionPreview?.prune(at: .now)
            try book.validate()
            return book
        } catch {
            throw CampusError.invalid("无法读取加密课表。已保留原文件，可重试或清除本机数据。")
        }
    }

    func save(_ book: Notebook) throws {
        try book.validate()
        let secret = try key(create: !FileManager.default.fileExists(atPath: file.path))
        let clear = try JSONEncoder().encode(book)
        guard let data = try AES.GCM.seal(clear, using: secret).combined else {
            throw CampusError.invalid("本机加密失败。")
        }
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    /// 文件删除失败时继续保留当前会话。如果仅密钥回收失败，仍要清空内存和系统表面。
    @discardableResult
    func erase() throws -> String? {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        guard testKey == nil else { return nil }
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            return "本机课表已删除，钥匙串清理失败（\(result)）。"
        }
        return nil
    }
}

extension Notebook {
    /// 1.4 及更早版本可能保留了超出学期范围的自建课，或拼接出倒序的起止时间。
    /// 仅修正经本机密钥认证的旧记录，不放宽外来文件的校验。
    mutating func upgradeLocalSchedule() {
        for key in Array(books.keys) {
            guard var entry = books[key] else { continue }
            entry.includeAddedWeeks()
            for index in entry.term.courses.indices {
                let course = entry.term.courses[index]
                if course.startUnit > 0, let start = course.startMinute, let end = course.endMinute, end <= start {
                    entry.term.courses[index].startMinute = nil
                    entry.term.courses[index].endMinute = nil
                }
            }
            books[key] = entry
        }
    }
}
