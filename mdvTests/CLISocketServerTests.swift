import XCTest
@testable import mdv

final class CLISocketServerTests: XCTestCase {
    private var directory: String!
    private var socketPath: String!
    private var server: CLISocketServer?

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "mdvc" + String(UInt32.random(in: 0..<1_000_000))
        socketPath = directory + "/run/cli.sock"
    }

    override func tearDown() {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func startServer(
        handler: @escaping (CLISocketServer.Command, @escaping (CLISocketServer.Reply) -> Void) -> Void
    ) throws {
        let server = CLISocketServer(socketPath: socketPath, handler: handler)
        try server.start()
        self.server = server
    }

    private func curl(_ target: String) -> (status: String, body: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-s", "--max-time", "5", "--unix-socket", socketPath,
                             "-w", "\n%{http_code}", "http://localhost" + target]
        let pipe = Pipe()
        process.standardOutput = pipe
        let finished = expectation(description: "curl finishes")
        process.terminationHandler = { _ in finished.fulfill() }
        try? process.run()
        wait(for: [finished], timeout: 10)
        let output = String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let lines = output.components(separatedBy: "\n")
        return (lines.last ?? "", lines.dropLast().joined(separator: "\n"))
    }

    // defaultSocketPathはApplication Support配下のmdv/run/cli.sock
    func testDefaultSocketPathSuffix() {
        XCTAssertTrue(CLISocketServer.defaultSocketPath.hasSuffix("/Application Support/mdv/run/cli.sock"))
    }

    // shareリクエストはデコード済みのパスでhandlerに渡り、Replyがそのまま返る
    func testShareReachesHandlerAndReturnsReply() throws {
        var received: CLISocketServer.Command?
        try startServer { command, reply in
            received = command
            reply(.init(status: 200, body: "http://x/\n"))
        }
        let result = curl("/share?path=%2Ftmp%2Fa+b.md")
        XCTAssertEqual(received, .share(path: "/tmp/a b.md"))
        XCTAssertEqual(result.status, "200")
        XCTAssertEqual(result.body, "http://x/\n")
    }

    // unshareリクエストはunshareコマンドとしてhandlerに渡る
    func testUnshareReachesHandler() throws {
        var received: CLISocketServer.Command?
        try startServer { command, reply in
            received = command
            reply(.init(status: 200, body: ""))
        }
        let result = curl("/unshare?path=/tmp/a.md")
        XCTAssertEqual(received, .unshare(path: "/tmp/a.md"))
        XCTAssertEqual(result.status, "200")
    }

    // render-mermaidリクエストはデコード済みのpathとoutでhandlerに渡り、Replyがそのまま返る
    func testRenderMermaidReachesHandlerAndReturnsReply() throws {
        var received: CLISocketServer.Command?
        try startServer { command, reply in
            received = command
            reply(.init(status: 200, body: "ok\n"))
        }
        let result = curl("/render-mermaid?path=/tmp/a%20b.mmd&out=/tmp/o.png")
        XCTAssertEqual(received, .renderMermaid(path: "/tmp/a b.mmd", out: "/tmp/o.png"))
        XCTAssertEqual(result.status, "200")
        XCTAssertEqual(result.body, "ok\n")
    }

    // render-mermaidはpathとoutのどちらかが欠けると400でhandlerを呼ばない
    func testRenderMermaidWithoutOutReturns400() throws {
        var called = false
        try startServer { _, reply in
            called = true
            reply(.init(status: 200, body: ""))
        }
        XCTAssertEqual(curl("/render-mermaid?path=/tmp/a.mmd").status, "400")
        XCTAssertEqual(curl("/render-mermaid?out=/tmp/o.png").status, "400")
        XCTAssertFalse(called)
    }

    // pathがないリクエストと未知の経路は400でhandlerを呼ばない
    func testBadRequestsReturn400WithoutCallingHandler() throws {
        var called = false
        try startServer { _, reply in
            called = true
            reply(.init(status: 200, body: ""))
        }
        XCTAssertEqual(curl("/share").status, "400")
        XCTAssertEqual(curl("/other?path=/x").status, "400")
        XCTAssertFalse(called)
    }

    // replyが遅れて別スレッドから呼ばれても応答できる
    func testReplyCanArriveLaterFromAnotherThread() throws {
        try startServer { _, reply in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                reply(.init(status: 404, body: "not open\n"))
            }
        }
        let result = curl("/share?path=/tmp/a.md")
        XCTAssertEqual(result.status, "404")
        XCTAssertEqual(result.body, "not open\n")
    }

    // start後は親ディレクトリの権限が0700になる
    func testParentDirectoryIsOwnerOnly() throws {
        try startServer { _, _ in }
        let attributes = try FileManager.default.attributesOfItem(atPath: directory + "/run")
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    // 既にある親ディレクトリの権限も0700に直す
    func testExistingParentDirectoryPermissionIsFixed() throws {
        try FileManager.default.createDirectory(
            atPath: directory + "/run", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try startServer { _, _ in }
        let attributes = try FileManager.default.attributesOfItem(atPath: directory + "/run")
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    // 残っているソケットのファイルがあってもstartが成功する
    func testStartSucceedsWithStaleSocketFile() throws {
        try FileManager.default.createDirectory(atPath: directory + "/run", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: socketPath, contents: Data())
        try startServer { _, reply in reply(.init(status: 200, body: "ok\n")) }
        XCTAssertEqual(curl("/share?path=/a").status, "200")
    }

    // パスがsockaddr_unに入らない長さならstartがエラーを投げる
    func testStartThrowsWhenPathIsTooLong() {
        let long = directory + "/" + String(repeating: "a", count: 120) + "/cli.sock"
        let server = CLISocketServer(socketPath: long) { _, _ in }
        XCTAssertThrowsError(try server.start())
    }

    // stop後はソケットのファイルがない
    func testStopRemovesSocketFile() throws {
        try startServer { _, _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
        server?.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }
}
