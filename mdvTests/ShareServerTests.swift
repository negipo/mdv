import Network
import XCTest
@testable import mdv

private final class TestClient {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ShareServerTests.TestClient")
    private var buffer = Data()
    private var isClosed = false
    private var didConnect = false
    private var textWatchers: [(String, XCTestExpectation)] = []
    private var closeWatchers: [XCTestExpectation] = []

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
        connection.start(queue: queue)
        receive()
    }

    var text: String { queue.sync { decodedBuffer } }
    var connected: Bool { queue.sync { didConnect } }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    func cancel() {
        connection.cancel()
    }

    func expectation(containing text: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "receives \(text)")
        queue.sync {
            if decodedBuffer.contains(text) {
                expectation.fulfill()
            } else {
                textWatchers.append((text, expectation))
            }
        }
        return expectation
    }

    func closedExpectation() -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "closed")
        queue.sync {
            if isClosed { expectation.fulfill() } else { closeWatchers.append(expectation) }
        }
        return expectation
    }

    private var decodedBuffer: String {
        String(bytes: buffer, encoding: .utf8) ?? ""
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready: didConnect = true
        case .waiting, .failed: markClosed(); connection.cancel()
        case .cancelled: markClosed()
        default: break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data {
                buffer.append(data)
                let current = decodedBuffer
                textWatchers.filter { current.contains($0.0) }.forEach { $0.1.fulfill() }
                textWatchers.removeAll { current.contains($0.0) }
            }
            if isComplete || error != nil { markClosed() } else { receive() }
        }
    }

    private func markClosed() {
        guard !isClosed else { return }
        isClosed = true
        closeWatchers.forEach { $0.fulfill() }
        closeWatchers.removeAll()
    }
}

final class ShareServerTests: XCTestCase {
    private var root: URL!
    private var registry: ShareRegistry!
    private var router: ShareRouter!
    private var server: ShareServer?
    private var clients: [TestClient] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: root.appendingPathComponent("share.html"))
        registry = ShareRegistry()
        router = ShareRouter(registry: registry, assets: ShareAssets(directory: root))
    }

    override func tearDown() {
        clients.forEach { $0.cancel() }
        server?.stop()
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func share(_ name: String, _ text: String) throws -> String {
        let path = root.appendingPathComponent(name).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        let canonical = try XCTUnwrap(SharedDocumentReader.canonicalPath(of: path))
        return registry.share(path: path, canonicalPath: canonical).token
    }

    private func startServer(
        limits: ShareServer.Limits = ShareServer.Limits(),
        sourceFilter: @escaping (UInt32) -> Bool = { _ in true },
        onListenerFailure: @escaping () -> Void = {}
    ) throws -> UInt16 {
        let server = ShareServer(
            router: router, limits: limits, sourceFilter: sourceFilter, onListenerFailure: onListenerFailure)
        self.server = server
        let started = expectation(description: "started")
        var result: Result<UInt16, Error>?
        server.start { outcome in
            XCTAssertTrue(Thread.isMainThread)
            result = outcome
            started.fulfill()
        }
        wait(for: [started], timeout: 10)
        return try XCTUnwrap(result).get()
    }

    private func connect(_ port: UInt16) -> TestClient {
        let client = TestClient(port: port)
        clients.append(client)
        return client
    }

    private func openEvents(_ port: UInt16, token: String) -> TestClient {
        let client = connect(port)
        client.send("GET /d/\(token)/events HTTP/1.1\r\nHost: x\r\n\r\n")
        wait(for: [client.expectation(containing: "retry: 2000\n\n")], timeout: 10)
        return client
    }

    private func eventually(timeout: TimeInterval = 10, _ attempt: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if attempt() { return true }
        }
        return false
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // 起動するとポートが得られ、docが200のJSONとReferrer-Policyを返す
    func testServesDocumentOverHTTP() throws {
        let token = try share("note.md", "# Title")
        let port = try startServer()
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/d/\(token)/doc"))
        let fetched = expectation(description: "fetched")
        var status: Int?
        var referrerPolicy: String?
        var body: Data?
        URLSession(configuration: .ephemeral).dataTask(with: url) { data, response, _ in
            let http = response as? HTTPURLResponse
            status = http?.statusCode
            referrerPolicy = http?.value(forHTTPHeaderField: "Referrer-Policy")
            body = data
            fetched.fulfill()
        }.resume()
        wait(for: [fetched], timeout: 10)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(referrerPolicy, "no-referrer")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
        XCTAssertEqual(json["markdown"], "# Title")
    }

    // 接続元が許可されなければ、何も返さず切る
    func testRejectedSourceIsClosedWithoutResponse() throws {
        let token = try share("note.md", "x")
        let port = try startServer(sourceFilter: { _ in false })
        let client = connect(port)
        client.send("GET /d/\(token)/doc HTTP/1.1\r\n\r\n")
        wait(for: [client.closedExpectation()], timeout: 10)
        XCTAssertEqual(client.text, "")
    }

    // ヘッダを送らない接続は受信期限で切る
    func testHeaderTimeoutClosesIdleConnection() throws {
        let port = try startServer(limits: ShareServer.Limits(headerTimeout: 0.3))
        let client = connect(port)
        wait(for: [client.closedExpectation()], timeout: 3)
        XCTAssertEqual(client.text, "")
    }

    // ヘッダが上限を超えると切る
    func testOversizedHeaderIsRejected() throws {
        let port = try startServer(limits: ShareServer.Limits(headerTimeout: 60))
        let client = connect(port)
        client.send("GET / HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 9000))
        wait(for: [client.closedExpectation()], timeout: 3)
        let text = client.text
        XCTAssertTrue(text.isEmpty || text.hasPrefix("HTTP/1.1 400 "), text)
    }

    // 同時接続数の上限を超えた接続は応答なしで切り、1本閉じると次が通る
    func testConnectionLimit() throws {
        let token = try share("note.md", "x")
        let port = try startServer(limits: ShareServer.Limits(maxConnections: 2))
        let first = openEvents(port, token: token)
        _ = openEvents(port, token: token)
        let rejected = connect(port)
        rejected.send("GET /d/\(token)/doc HTTP/1.1\r\n\r\n")
        wait(for: [rejected.closedExpectation()], timeout: 10)
        XCTAssertEqual(rejected.text, "")
        first.cancel()
        let accepted = eventually {
            let client = connect(port)
            client.send("GET /d/\(token)/doc HTTP/1.1\r\n\r\n")
            wait(for: [client.closedExpectation()], timeout: 10)
            return client.text.hasPrefix("HTTP/1.1 200 ")
        }
        XCTAssertTrue(accepted)
    }

    // eventsには変更通知が届き、別の文字列への通知は届かない
    func testNotifyChangedReachesOnlyMatchingStreams() throws {
        let token = try share("note.md", "x")
        let otherToken = try share("other.md", "y")
        let port = try startServer()
        let client = openEvents(port, token: token)
        XCTAssertTrue(client.text.hasPrefix("HTTP/1.1 200 "))
        XCTAssertTrue(client.text.contains("Content-Type: text/event-stream\r\n"))
        server?.notifyChanged(token: otherToken)
        server?.notifyChanged(token: token)
        wait(for: [client.expectation(containing: "event: change\ndata: 1\n\n")], timeout: 10)
        server?.closeEventStreams(token: token)
        wait(for: [client.closedExpectation()], timeout: 10)
        XCTAssertEqual(occurrences(of: "event: change", in: client.text), 1)
    }

    // keepAliveIntervalごとにpingが届く
    func testKeepAlivePing() throws {
        let token = try share("note.md", "x")
        let port = try startServer(limits: ShareServer.Limits(keepAliveInterval: 0.2))
        let client = openEvents(port, token: token)
        wait(for: [client.expectation(containing: ": ping\n\n")], timeout: 10)
    }

    // closeEventStreamsでその文字列の接続にevent: goneが届き、そのあと接続が終わる
    func testCloseEventStreamsSendsGoneThenCloses() throws {
        let token = try share("note.md", "x")
        let port = try startServer()
        let client = openEvents(port, token: token)
        server?.closeEventStreams(token: token)
        wait(for: [client.expectation(containing: "event: gone\ndata: 1\n\n")], timeout: 10)
        wait(for: [client.closedExpectation()], timeout: 10)
    }

    // closeEventStreamsは別の文字列の接続に何も送らず、その接続には後の変更通知が届く
    func testCloseEventStreamsLeavesOtherTokens() throws {
        let token = try share("note.md", "x")
        let otherToken = try share("other.md", "y")
        let port = try startServer()
        let client = openEvents(port, token: token)
        let other = openEvents(port, token: otherToken)
        server?.closeEventStreams(token: token)
        wait(for: [client.closedExpectation()], timeout: 10)
        server?.notifyChanged(token: otherToken)
        wait(for: [other.expectation(containing: "event: change")], timeout: 10)
        XCTAssertTrue(other.text.hasSuffix("retry: 2000\n\nevent: change\ndata: 1\n\n"), other.text)
    }

    // closeEventStreamsの直後にstopして参照を捨てても、event: goneが届き、そのあとポートにつなげない
    func testCloseEventStreamsSurvivesStopAndRelease() throws {
        let token = try share("note.md", "x")
        let port = try startServer()
        let client = openEvents(port, token: token)
        server?.closeEventStreams(token: token)
        server?.stop()
        server = nil
        wait(for: [client.expectation(containing: "event: gone\ndata: 1\n\n")], timeout: 10)
        wait(for: [client.closedExpectation()], timeout: 10)
        let refused = eventually {
            let probe = connect(port)
            wait(for: [probe.closedExpectation()], timeout: 10)
            return !probe.connected
        }
        XCTAssertTrue(refused)
    }

    // 接続元のIPv4アドレスを32ビットの値にし、IPv4でなければnilにする
    func testIPv4AddressOfEndpoint() throws {
        let ipv4 = NWEndpoint.hostPort(host: .ipv4(try XCTUnwrap(IPv4Address("192.168.1.2"))), port: 80)
        XCTAssertEqual(ShareServer.ipv4Address(of: ipv4), 0xC0A8_0102)
        XCTAssertNil(ShareServer.ipv4Address(of: .hostPort(host: .ipv6(.loopback), port: 80)))
        XCTAssertNil(ShareServer.ipv4Address(of: .hostPort(host: .name("example.local", nil), port: 80)))
    }

    // 待ち受けが動き出したあとに失敗すると、持ち主にメインスレッドで1回だけ知らせ、ポートにつなげなくなる
    func testListenerFailureAfterReadyNotifiesOwnerOnce() throws {
        let failed = expectation(description: "owner notified")
        let notifiedAgain = expectation(description: "owner notified again")
        notifiedAgain.isInverted = true
        var count = 0
        let port = try startServer(onListenerFailure: {
            XCTAssertTrue(Thread.isMainThread)
            count += 1
            if count == 1 { failed.fulfill() } else { notifiedAgain.fulfill() }
        })
        server?.listenerStateDidChange(.failed(.posix(.ENETDOWN)))
        server?.listenerStateDidChange(.waiting(.posix(.ENETDOWN)))
        wait(for: [failed], timeout: 10)
        wait(for: [notifiedAgain], timeout: 0.5)
        let refused = eventually {
            let client = connect(port)
            wait(for: [client.closedExpectation()], timeout: 10)
            return !client.connected
        }
        XCTAssertTrue(refused)
    }

    // 待ち受けが動き出す前のwaitingは、開始の失敗として1回だけ答える
    func testWaitingBeforeReadyFailsStartOnce() {
        let server = ShareServer(router: router, sourceFilter: { _ in true })
        self.server = server
        let answered = expectation(description: "answered")
        let answeredAgain = expectation(description: "answered again")
        answeredAgain.isInverted = true
        var results: [Result<UInt16, Error>] = []
        server.start { result in
            results.append(result)
            if results.count == 1 { answered.fulfill() } else { answeredAgain.fulfill() }
        }
        server.listenerStateDidChange(.waiting(.posix(.ENETDOWN)))
        wait(for: [answered], timeout: 10)
        wait(for: [answeredAgain], timeout: 0.5)
        guard case .failure(let error) = results.first else { return XCTFail("start should fail") }
        XCTAssertEqual(error as? NWError, .posix(.ENETDOWN))
    }

    // stop後は同じポートにつなげない
    func testStopClosesListener() throws {
        let token = try share("note.md", "x")
        let port = try startServer()
        let stream = openEvents(port, token: token)
        server?.stop()
        wait(for: [stream.closedExpectation()], timeout: 10)
        let refused = eventually {
            let client = connect(port)
            wait(for: [client.closedExpectation()], timeout: 10)
            return !client.connected
        }
        XCTAssertTrue(refused)
    }
}
