import Foundation
import Security

final class ShareRegistry {
    struct Entry: Equatable {
        let path: String
        let canonicalPath: String
        let token: String
    }

    private let lock = NSLock()
    private var entriesByPath: [String: Entry] = [:]
    private var pathsByToken: [String: String] = [:]

    func share(path: String, canonicalPath: String) -> Entry {
        lock.lock()
        defer { lock.unlock() }
        if let existing = entriesByPath[path] {
            return existing
        }
        let entry = Entry(path: path, canonicalPath: canonicalPath, token: ShareRegistry.makeToken())
        entriesByPath[path] = entry
        pathsByToken[entry.token] = path
        return entry
    }

    @discardableResult
    func unshare(path: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entriesByPath.removeValue(forKey: path) else { return nil }
        pathsByToken.removeValue(forKey: entry.token)
        return entry
    }

    @discardableResult
    func unshareAll() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        let removed = Array(entriesByPath.values)
        entriesByPath.removeAll()
        pathsByToken.removeAll()
        return removed
    }

    func entry(forPath path: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entriesByPath[path]
    }

    func entry(forToken token: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return pathsByToken[token].flatMap { entriesByPath[$0] }
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entriesByPath.isEmpty
    }

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
