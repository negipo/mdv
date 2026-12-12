import XCTest
@testable import mdv

class CLIScriptTestCase: XCTestCase {
    struct Result {
        let stdout: String
        let stderr: String
        let status: Int32
    }

    var directory: String!
    var socketPath: String!
    var openLogPath: String!
    var openBinPath: String!
    var docPath: String!
    var server: CLISocketServer?
    var commands: [CLISocketServer.Command] = []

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

    typealias Handler = (CLISocketServer.Command, @escaping (CLISocketServer.Reply) -> Void) -> Void

    func serve(_ handler: @escaping Handler) {
        let server = CLISocketServer(socketPath: socketPath) { [weak self] command, reply in
            self?.commands.append(command)
            handler(command, reply)
        }
        XCTAssertNoThrow(try server.start())
        self.server = server
    }

    struct RunningCLI {
        let process: Process
        let out: Pipe
        let err: Pipe
        let finished: XCTestExpectation
    }

    func startCLI(
        _ arguments: [String], timeout: String = "10", cwd: String? = nil, input: String? = nil,
        extraEnvironment: [String: String] = [:]
    ) throws -> RunningCLI {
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
            "MDV_SHARE_TIMEOUT": timeout,
            "MDV_RENDER_TIMEOUT": timeout
        ].merging(extraEnvironment) { _, extra in extra }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = Pipe()
        process.standardInput = stdin
        let finished = expectation(description: "cli finishes")
        process.terminationHandler = { _ in finished.fulfill() }
        try process.run()
        if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
        try? stdin.fileHandleForWriting.close()
        return RunningCLI(process: process, out: out, err: err, finished: finished)
    }

    func finish(_ running: [RunningCLI]) -> [Result] {
        wait(for: running.map(\.finished), timeout: 30)
        return running.map { cli in
            let stdout = String(bytes: cli.out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(bytes: cli.err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return Result(stdout: stdout, stderr: stderr, status: cli.process.terminationStatus)
        }
    }

    func runCLI(
        _ arguments: [String], timeout: String = "10", cwd: String? = nil, input: String? = nil,
        extraEnvironment: [String: String] = [:]
    ) throws -> Result {
        let running = try startCLI(
            arguments, timeout: timeout, cwd: cwd, input: input, extraEnvironment: extraEnvironment)
        return finish([running])[0]
    }

    func openInvocations() -> [[String]] {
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

    let usage = "usage: mdv [--share | --unshare] [file ...]\n       mdv --render-mermaid [file] -o out.png\n"
}
