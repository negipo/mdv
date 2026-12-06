import XCTest
@testable import mdv

final class SharedDocumentReaderTests: XCTestCase {
    private var root: String!

    override func setUp() {
        super.setUp()
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    private func write(_ text: String, to path: String) {
        try? text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    private func path(_ name: String) -> String {
        (root as NSString).appendingPathComponent(name)
    }

    private func shared(_ text: String, name: String = "doc.md") -> (path: String, canonical: String) {
        let filePath = path(name)
        write(text, to: filePath)
        return (filePath, SharedDocumentReader.canonicalPath(of: filePath) ?? "")
    }

    // 通常のファイルは中身が返る
    func testReadsRegularFile() {
        let doc = shared("hello")
        let data = SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical)
        XCTAssertEqual(data.flatMap { String(data: $0, encoding: .utf8) }, "hello")
    }

    // 共有後にファイルがシンボリックリンクに差し替えられるとnilを返す
    func testSymlinkSwapReturnsNil() {
        let doc = shared("secret-free")
        write("other", to: path("other.md"))
        try? FileManager.default.removeItem(atPath: doc.path)
        try? FileManager.default.createSymbolicLink(atPath: doc.path, withDestinationPath: path("other.md"))
        XCTAssertNil(SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical))
    }

    // 共有後に親ディレクトリがシンボリックリンクに差し替えられるとnilを返す
    func testParentDirectorySwapReturnsNil() {
        try? FileManager.default.createDirectory(atPath: path("dir"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: path("elsewhere"), withIntermediateDirectories: true)
        let doc = shared("original", name: "dir/doc.md")
        write("planted", to: path("elsewhere/doc.md"))
        try? FileManager.default.removeItem(atPath: path("dir"))
        try? FileManager.default.createSymbolicLink(atPath: path("dir"), withDestinationPath: path("elsewhere"))
        XCTAssertNil(SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical))
    }

    // 名前の付け替えで保存し直されたファイルは新しい中身が返る
    func testAtomicReplaceReturnsNewContent() {
        let doc = shared("old")
        write("new", to: path("tmp.md"))
        let target = URL(fileURLWithPath: doc.path)
        _ = try? FileManager.default.replaceItemAt(target, withItemAt: URL(fileURLWithPath: path("tmp.md")))
        let data = SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical)
        XCTAssertEqual(data.flatMap { String(data: $0, encoding: .utf8) }, "new")
    }

    // ディレクトリと上限を超えるファイルはnilを返す
    func testDirectoryAndOversizedReturnNil() {
        try? FileManager.default.createDirectory(atPath: path("folder"), withIntermediateDirectories: true)
        let folder = path("folder")
        let folderCanonical = SharedDocumentReader.canonicalPath(of: folder) ?? ""
        XCTAssertNil(SharedDocumentReader.read(path: folder, canonicalPath: folderCanonical))
        let doc = shared("12345")
        XCTAssertNil(SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical, maxBytes: 4))
        XCTAssertNotNil(SharedDocumentReader.read(path: doc.path, canonicalPath: doc.canonical, maxBytes: 5))
    }

    // 一時ディレクトリ下のファイルの実パスは/private/から始まる
    func testCanonicalPathHasPrivatePrefix() {
        let doc = shared("x")
        XCTAssertTrue(doc.canonical.hasPrefix("/private/"))
    }
}
