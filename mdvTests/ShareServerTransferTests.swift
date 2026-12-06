import Network
import XCTest
@testable import mdv

private final class BodyClient {
    enum Reading {
        case continuous
        case paced(TimeInterval)
        case firstBytesOnly
    }

    let started = XCTestExpectation(description: "response started")
    let finished = XCTestExpectation(description: "response finished")
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ShareServerTransferTests.BodyClient")
    private let reading: Reading
    private var received = Data()
    private var didStart = false
    private var didFinish = false

    init(port: UInt16, path: String, reading: Reading) {
        self.reading = reading
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: queue)
        let request = "GET \(path) HTTP/1.1\r\nHost: x\r\n\r\n"
        connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
        receive()
    }

    var data: Data { queue.sync { received } }

    var head: String {
        let response = data
        guard let end = response.range(of: Data("\r\n\r\n".utf8)) else { return "" }
        return String(bytes: response[..<end.lowerBound], encoding: .utf8) ?? ""
    }

    var body: Data? {
        let response = data
        guard let end = response.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        return response.subdata(in: end.upperBound..<response.endIndex)
    }

    func cancel() {
        connection.cancel()
    }

    private func receive() {
        let limit: Int
        if case .firstBytesOnly = reading { limit = 16 } else { limit = 65536 }
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                received.append(data)
                if !didStart {
                    didStart = true
                    started.fulfill()
                }
            }
            if isComplete || error != nil {
                finish()
                return
            }
            switch reading {
            case .continuous: receive()
            case .paced(let delay): queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.receive() }
            case .firstBytesOnly: break
            }
        }
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        finished.fulfill()
    }
}

final class ShareServerTransferTests: XCTestCase {
    private var root: URL!
    private var registry: ShareRegistry!
    private var token: String!
    private var server: ShareServer?
    private var clients: [BodyClient] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let docPath = root.appendingPathComponent("note.md").path
        try Data("# Note".utf8).write(to: URL(fileURLWithPath: docPath))
        let canonical = try XCTUnwrap(SharedDocumentReader.canonicalPath(of: docPath))
        registry = ShareRegistry()
        token = registry.share(path: docPath, canonicalPath: canonical).token
    }

    override func tearDown() {
        clients.forEach { $0.cancel() }
        server?.stop()
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func startServer(limits: ShareServer.Limits) throws -> UInt16 {
        let router = ShareRouter(registry: registry, assets: ShareAssets(directory: root))
        let server = ShareServer(router: router, limits: limits, sourceFilter: { _ in true })
        self.server = server
        let started = expectation(description: "started")
        var result: Result<UInt16, Error>?
        server.start { outcome in
            result = outcome
            started.fulfill()
        }
        wait(for: [started], timeout: 10)
        return try XCTUnwrap(result).get()
    }

    private func request(_ port: UInt16, _ resource: String, reading: BodyClient.Reading = .continuous) -> BodyClient {
        let client = BodyClient(port: port, path: "/d/\(token!)/\(resource)", reading: reading)
        clients.append(client)
        return client
    }

    private func writeCountingAsset(bytes: Int) throws -> Data {
        let words = (0..<UInt32(bytes / 4)).map { $0.littleEndian }
        let asset = words.withUnsafeBytes { Data($0) }
        try asset.write(to: root.appendingPathComponent("share.js"))
        return asset
    }

    // 3MBの重複しない資産が、欠けも重複もなく同じバイト列で届く
    func testLargeAssetArrivesByteIdentical() throws {
        let asset = try writeCountingAsset(bytes: 3 * 1024 * 1024)
        let port = try startServer(limits: ShareServer.Limits())
        let client = request(port, "share.js")
        wait(for: [client.finished], timeout: 30)
        let head = client.head
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 200 "), head)
        XCTAssertTrue(head.contains("Content-Length: \(asset.count)\r\n"), head)
        XCTAssertEqual(client.body, asset)
    }

    // 少しずつでも読み進める相手には、全体が送信の期限より長くかかっても最後まで届く
    func testSlowButProgressingReaderIsNotCut() throws {
        let asset = try writeCountingAsset(bytes: 16 * 1024 * 1024)
        let port = try startServer(limits: ShareServer.Limits(sendTimeout: 0.5))
        let client = request(port, "share.js", reading: .paced(0.01))
        wait(for: [client.finished], timeout: 60)
        XCTAssertEqual(client.body?.count, asset.count)
        XCTAssertEqual(client.body, asset)
    }

    // 要求を送ったあと読まない相手は数秒以内に切られ、その接続の枠が空く
    func testStalledReaderIsDisconnectedAndFreesSlot() throws {
        let assetPath = root.appendingPathComponent("share.js").path
        XCTAssertTrue(FileManager.default.createFile(atPath: assetPath, contents: Data(count: 64 * 1024 * 1024)))
        let port = try startServer(limits: ShareServer.Limits(maxConnections: 1, sendTimeout: 0.5))
        let stalled = request(port, "share.js", reading: .firstBytesOnly)
        wait(for: [stalled.started], timeout: 10)
        let deadline = Date().addingTimeInterval(5)
        var accepted = false
        while !accepted && Date() < deadline {
            let probe = request(port, "doc")
            wait(for: [probe.finished], timeout: 10)
            accepted = probe.head.hasPrefix("HTTP/1.1 200 ")
        }
        XCTAssertTrue(accepted)
    }
}
