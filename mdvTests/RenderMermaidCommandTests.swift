import XCTest
@testable import mdv

final class RenderMermaidCommandTests: XCTestCase {
    private struct StubRenderer: MermaidImageRendering {
        let result: Result<Data, MermaidImageFailure>
        func render(source: String, completion: @escaping (Result<Data, MermaidImageFailure>) -> Void) {
            completion(result)
        }
    }

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeInput() throws -> String {
        let url = dir.appendingPathComponent("in.mmd")
        try "graph LR\n  A --> B".write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    private func run(path: String, out: String, result: Result<Data, MermaidImageFailure>)
        -> CLISocketServer.Reply? {
        var reply: CLISocketServer.Reply?
        AppDelegate.renderMermaidReply(path: path, out: out, renderer: StubRenderer(result: result)) {
            reply = $0
        }
        return reply
    }

    func testSuccessWritesDataAndReturnsOutPath() throws {
        let out = dir.appendingPathComponent("out.png").path
        let data = Data([1, 2, 3])
        let reply = run(path: try makeInput(), out: out, result: .success(data))
        XCTAssertEqual(reply, CLISocketServer.Reply(status: 200, body: "\(out)\n"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: out)), data)
    }

    func testSyntaxErrorReturns422WithoutCreatingOutput() throws {
        let out = dir.appendingPathComponent("out.png").path
        let reply = run(path: try makeInput(), out: out, result: .failure(.syntax("Parse error")))
        XCTAssertEqual(reply, CLISocketServer.Reply(status: 422, body: "Parse error\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out))
    }

    func testFailureReturns500() throws {
        let out = dir.appendingPathComponent("out.png").path
        let reply = run(path: try makeInput(), out: out, result: .failure(.failed("x")))
        XCTAssertEqual(reply, CLISocketServer.Reply(status: 500, body: "x\n"))
    }

    func testUnreadableInputReturns500() {
        let missing = dir.appendingPathComponent("missing.mmd").path
        let out = dir.appendingPathComponent("out.png").path
        let reply = run(path: missing, out: out, result: .success(Data([1])))
        XCTAssertEqual(reply, CLISocketServer.Reply(status: 500, body: "cannot read \(missing)\n"))
    }

    func testUnwritableOutputReturns500() throws {
        let out = dir.appendingPathComponent("nodir/out.png").path
        let reply = run(path: try makeInput(), out: out, result: .success(Data([1])))
        XCTAssertEqual(reply, CLISocketServer.Reply(status: 500, body: "cannot write \(out)\n"))
    }
}
