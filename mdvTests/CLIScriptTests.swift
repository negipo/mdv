import XCTest
@testable import mdv

final class CLIScriptTests: XCTestCase {
    private struct Result {
        let stdout: String
        let stderr: String
        let status: Int32
    }

    private var directory: String!
    private var socketPath: String!
    private var openLogPath: String!
    private var openBinPath: String!
    private var docPath: String!
    private var server: CLISocketServer?
    private var commands: [CLISocketServer.Command] = []

    override func setUpWithError() throws {
        let base = String(cString: realpath(NSTemporaryDirectory(), nil))
        directory = base + "/mdvs" + String(UInt32.random(in: 0..<1_000_000))
        try FileManager.default.createDirectory(atPath: directory + "/sub", withIntermediateDirectories: true)
        socketPath = directory + "/run/cli.sock"
        openLogPath = directory + "/open.log"
        openBinPath = directory + "/fake-open"
        docPath = directory + "/a.md"
        FileManager.default.createFile(atPath: docPath, contents: Data("# a".utf8))
        let script = "#!/bin/bash\nfor a in \"$@\"; do echo \"$a\" >> \"\(openLogPath!)\"; done\n"
            + "echo --- >> \"\(openLogPath!)\"\n"
        try script.write(toFile: openBinPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: openBinPath)
    }

    override func tearDown() {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    private typealias Handler = (CLISocketServer.Command, @escaping (CLISocketServer.Reply) -> Void) -> Void

    private func serve(_ handler: @escaping Handler) {
        let server = CLISocketServer(socketPath: socketPath) { [weak self] command, reply in
            self?.commands.append(command)
            handler(command, reply)
        }
        XCTAssertNoThrow(try server.start())
        self.server = server
    }

    private func runCLI(
        _ arguments: [String], timeout: String = "10", cwd: String? = nil, extraEnvironment: [String: String] = [:]
    ) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.resourcePath! + "/bin/mdv")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd ?? directory)
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": directory,
            "MDV_APP_PATH": "/tmp/Fake.app",
            "MDV_SOCKET_PATH": socketPath,
            "MDV_OPEN_BIN": openBinPath,
            "MDV_SHARE_TIMEOUT": timeout
        ].merging(extraEnvironment) { _, extra in extra }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let finished = expectation(description: "cli finishes")
        process.terminationHandler = { _ in finished.fulfill() }
        try process.run()
        wait(for: [finished], timeout: 30)
        let stdout = String(bytes: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(bytes: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return Result(stdout: stdout, stderr: stderr, status: process.terminationStatus)
    }

    private func openInvocations() -> [[String]] {
        guard let log = try? String(contentsOfFile: openLogPath, encoding: .utf8) else { return [] }
        var result: [[String]] = []
        var current: [String] = []
        for line in log.components(separatedBy: "\n").dropLast() {
            if line == "---" {
                result.append(current)
                current = []
            } else {
                current.append(line)
            }
        }
        return result
    }

    private let usage = "usage: mdv [--share | --unshare] [file ...]\n"

    // --shareはURLだけを標準出力に出す
    func testSharePrintsURLOnly() throws {
        serve { command, reply in
            XCTAssertEqual(command, .share(path: self.docPath))
            reply(.init(status: 200, body: "http://my-mac.local:5000/d/abc/\n"))
        }
        let result = try runCLI(["--share", docPath])
        XCTAssertEqual(result.stdout, "http://my-mac.local:5000/d/abc/\n")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(openInvocations(), [["-a", "/tmp/Fake.app", docPath]])
    }

    // 2つのファイルのURLが引数の順に出る
    func testShareTwoFilesPrintsURLsInOrder() throws {
        let second = directory + "/b.md"
        FileManager.default.createFile(atPath: second, contents: Data("# b".utf8))
        serve { command, reply in
            switch command {
            case .share(let path):
                reply(.init(status: 200, body: "http://h/" + (path as NSString).lastPathComponent + "\n"))
            case .unshare, .renderMermaid: reply(.init(status: 200, body: ""))
            }
        }
        let result = try runCLI(["--share", docPath, second])
        XCTAssertEqual(result.stdout, "http://h/a.md\nhttp://h/b.md\n")
        XCTAssertEqual(result.status, 0)
    }

    // 404が続いても呼び直して、最後にURLが出る
    func testShareRetriesOn404() throws {
        var count = 0
        serve { _, reply in
            count += 1
            if count <= 2 {
                reply(.init(status: 404, body: "not open\n"))
            } else {
                reply(.init(status: 200, body: "http://h/\n"))
            }
        }
        let result = try runCLI(["--share", docPath])
        XCTAssertEqual(result.stdout, "http://h/\n")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(count, 3)
    }

    // 503は標準エラーに出して終了コード1
    func testShareFailureGoesToStderr() throws {
        serve { _, reply in reply(.init(status: 503, body: "no local network connection\n")) }
        let result = try runCLI(["--share", docPath])
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "mdv: no local network connection\n")
        XCTAssertEqual(result.status, 1)
    }

    // ソケットがなければ期限でタイムアウトする
    func testShareTimesOutWithoutSocket() throws {
        let result = try runCLI(["--share", docPath], timeout: "1")
        XCTAssertTrue(result.stderr.contains("timed out"))
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.status, 1)
    }

    // 相対パスは絶対パスにしてhandlerへ渡す
    func testRelativePathBecomesAbsolute() throws {
        let relative = "sub/計画 +1%.md"
        let absolute = directory + "/" + relative
        FileManager.default.createFile(atPath: absolute, contents: Data("# x".utf8))
        serve { command, reply in
            XCTAssertEqual(command, .share(path: absolute))
            reply(.init(status: 200, body: "http://h/\n"))
        }
        let result = try runCLI(["--share", relative])
        XCTAssertEqual(result.stdout, "http://h/\n")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(commands, [.share(path: absolute)])
    }

    // CDPATHが設定されていても、相対パスを正しい絶対パスにしてhandlerへ渡す
    func testRelativePathIgnoresCDPATH() throws {
        let absolute = directory + "/sub/x.md"
        FileManager.default.createFile(atPath: absolute, contents: Data("# x".utf8))
        serve { _, reply in reply(.init(status: 200, body: "http://h/\n")) }
        let result = try runCLI(["--share", "sub/x.md"], extraEnvironment: ["CDPATH": directory])
        XCTAssertEqual(result.stdout, "http://h/\n")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(commands, [.share(path: absolute)])
    }

    // ディレクトリがない--unshareは何も出さず終了コード0で、handlerを呼ばない
    func testUnshareMissingDirectoryIsSilent() throws {
        serve { _, reply in reply(.init(status: 200, body: "")) }
        let result = try runCLI(["--unshare", "missing-dir/a.md"])
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(commands, [])
    }

    // ファイルなしの--shareと--share --unshareは使い方のエラー
    func testUsageErrors() throws {
        for arguments in [["--share"], ["--share", "--unshare", "a.md"]] {
            let result = try runCLI(arguments)
            XCTAssertEqual(result.stderr, usage)
            XCTAssertEqual(result.stdout, "")
            XCTAssertEqual(result.status, 1)
        }
        XCTAssertEqual(openInvocations(), [])
    }

    // 存在しないファイルの--shareは何も開かず終了コード1
    func testShareMissingFileFails() throws {
        let result = try runCLI(["--share", docPath, "missing.md"])
        XCTAssertEqual(result.stderr, "mdv: missing.md: no such file\n")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(openInvocations(), [])
    }

    // --unshareはopenを呼ばず、handlerにunshareが届く
    func testUnshareCallsHandlerOnly() throws {
        serve { _, reply in reply(.init(status: 200, body: "")) }
        let result = try runCLI(["--unshare", "a.md"])
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(commands, [.unshare(path: docPath)])
        XCTAssertEqual(openInvocations(), [])
    }

    // ソケットがなくても--unshareは終了コード0
    func testUnshareWithoutSocketSucceeds() throws {
        let result = try runCLI(["--unshare", "a.md"])
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.status, 0)
    }

    // オプションなしは従来どおりopenだけを呼ぶ
    func testPlainOpenDoesNotTouchSocket() throws {
        serve { _, reply in reply(.init(status: 200, body: "")) }
        let result = try runCLI(["a.md"])
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(openInvocations(), [["-a", "/tmp/Fake.app", "a.md"]])
        XCTAssertEqual(commands, [])
    }
}
