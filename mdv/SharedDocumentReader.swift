import Foundation

enum SharedDocumentReader {
    static let maxBytes = 32 * 1024 * 1024

    static func canonicalPath(of path: String) -> String? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return resolvedPath(of: descriptor)
    }

    static func read(path: String, canonicalPath: String, maxBytes: Int = SharedDocumentReader.maxBytes) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard resolvedPath(of: descriptor) == canonicalPath else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= maxBytes else { return nil }
        return readAll(from: descriptor, limit: maxBytes)
    }

    private static func resolvedPath(of descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }

    private static func readAll(from descriptor: Int32, limit: Int) -> Data? {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 { return nil }
            if count == 0 { return result }
            result.append(chunk, count: count)
            if result.count > limit { return nil }
        }
    }
}
