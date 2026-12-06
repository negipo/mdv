import Network
import XCTest
@testable import mdv

private final class EventStreamClient {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ShareControllerTests.EventStreamClient")
    private var text = ""
    private var watchers: [(String, XCTestExpectation)] = []

    init(pageURL: URL) {
        let port = NWEndpoint.Port(rawValue: UInt16(pageURL.port ?? 0))!
        connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.start(queue: queue)
        let request = "GET \(pageURL.appendingPathComponent("events").path) HTTP/1.1\r\nHost: x\r\n\r\n"
        connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
        receive()
    }

    func cancel() {
        connection.cancel()
    }

    func expectation(containing needle: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "receives \(needle)")
        queue.sync {
            if text.contains(needle) { expectation.fulfill() } else { watchers.append((needle, expectation)) }
        }
        return expectation
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, let chunk = String(bytes: data, encoding: .utf8) {
                text += chunk
                watchers.filter { self.text.contains($0.0) }.forEach { $0.1.fulfill() }
                watchers.removeAll { self.text.contains($0.0) }
            }
            if !isComplete && error == nil { receive() }
        }
    }
}

private struct FetchResult {
    let status: Int?
    let body: Data?
}

final class ShareControllerTests: XCTestCase {
    private var root: URL!
    private var docPath: String!
    private var otherPath: String!
    private var openPaths: Set<String> = []
    private var host: String? = "127.0.0.1"
    private var controller: ShareController!
    private var clients: [EventStreamClient] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: root.appendingPathComponent("share.html"))
        docPath = root.appendingPathComponent("note.md").path
        otherPath = root.appendingPathComponent("other.md").path
        try Data("# Note".utf8).write(to: URL(fileURLWithPath: docPath))
        try Data("# Other".utf8).write(to: URL(fileURLWithPath: otherPath))
        openPaths = [WindowManager.resolvePath(docPath), WindowManager.resolvePath(otherPath)]
        controller = ShareController(
            isOpen: { [unowned self] in openPaths.contains($0) },
            hostProvider: { [unowned self] in host },
            assets: ShareAssets(directory: root),
            sourceFilter: { _ in true })
    }

    override func tearDown() {
        clients.forEach { $0.cancel() }
        controller?.unshare(path: docPath)
        controller?.unshare(path: otherPath)
        controller = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func shareResult(_ path: String) -> Result<URL, ShareController.ShareError>? {
        let done = expectation(description: "share \(path)")
        var result: Result<URL, ShareController.ShareError>?
        controller.share(path: path) { outcome in
            XCTAssertTrue(Thread.isMainThread)
            result = outcome
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    private func shareSync(_ path: String) -> URL {
        guard case .success(let url) = shareResult(path) else {
            XCTFail("share failed for \(path)")
            return URL(fileURLWithPath: "/")
        }
        return url
    }

    private func fetch(_ url: URL) -> FetchResult {
        let done = expectation(description: "fetch \(url)")
        var result = FetchResult(status: nil, body: nil)
        URLSession(configuration: .ephemeral).dataTask(with: url) { data, response, _ in
            result = FetchResult(status: (response as? HTTPURLResponse)?.statusCode, body: data)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return result
    }

    private func eventuallyRefused(_ url: URL) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if fetch(url).status == nil { return true }
        }
        return false
    }

    // 共有中のファイルをもう一度共有しても同じURLが返る
    func testSharingTwiceReturnsSameURL() {
        let first = shareSync(docPath)
        let second = shareSync(docPath)
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.absoluteString.range(of: #"^http://127\.0\.0\.1:\d+/d/[A-Za-z0-9_-]{22}/$"#,
                                                  options: .regularExpression) != nil)
    }

    // 返ったURLのdocを取得すると200で中身が返る
    func testSharedURLServesDocument() throws {
        let url = shareSync(docPath)
        let result = fetch(url.appendingPathComponent("doc"))
        XCTAssertEqual(result.status, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(result.body)) as? [String: String])
        XCTAssertEqual(json["markdown"], "# Note")
        XCTAssertEqual(controller.url(forPath: docPath), url)
        XCTAssertTrue(controller.isShared(path: docPath))
    }

    // unshareしてからshareすると違うURLになり、前のURLのdocは取得できない
    func testReshareGivesNewURLAndOldURLStopsWorking() {
        let first = shareSync(docPath)
        controller.unshare(path: docPath)
        XCTAssertFalse(controller.isShared(path: docPath))
        XCTAssertNil(controller.url(forPath: docPath))
        let second = shareSync(docPath)
        XCTAssertNotEqual(first, second)
        let old = fetch(first.appendingPathComponent("doc"))
        XCTAssertTrue(old.status == nil || old.status == 404, "\(String(describing: old.status))")
    }

    // 片方をunshareしてももう片方は200のまま、両方unshareするとポートにつながらない
    func testListenerStopsOnlyWhenLastShareEnds() {
        let first = shareSync(docPath)
        let second = shareSync(otherPath)
        XCTAssertEqual(first.port, second.port)
        controller.unshare(path: docPath)
        XCTAssertEqual(fetch(second.appendingPathComponent("doc")).status, 200)
        controller.unshare(path: otherPath)
        XCTAssertTrue(eventuallyRefused(second.appendingPathComponent("doc")))
    }

    // 待ち受けの開始前に2つのshareを続けて呼ぶと、両方成功しポートが同じ
    func testSharesWhileStartingAreAnsweredTogether() throws {
        let done = expectation(description: "both shared")
        done.expectedFulfillmentCount = 2
        var urls: [URL] = []
        for path in [docPath!, otherPath!] {
            controller.share(path: path) { result in
                if case .success(let url) = result { urls.append(url) }
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(urls[0].port, urls[1].port)
        XCTAssertNotEqual(urls[0], urls[1])
    }

    // 待ち受けの開始前にunshareすると、そのshareは失敗で1回だけ答え、次のshareは成功する
    func testUnshareBeforeListenerReady() {
        let done = expectation(description: "answered")
        var results: [Result<URL, ShareController.ShareError>] = []
        controller.share(path: docPath) { result in
            results.append(result)
            done.fulfill()
        }
        controller.unshare(path: docPath)
        wait(for: [done], timeout: 10)
        XCTAssertEqual(results.count, 1)
        if case .success = results.first { XCTFail("share should fail after unshare") }
        XCTAssertFalse(controller.isShared(path: docPath))
        let url = shareSync(docPath)
        XCTAssertEqual(fetch(url.appendingPathComponent("doc")).status, 200)
        XCTAssertEqual(results.count, 1)
    }

    // シンボリックリンク経由のパスでshareしても、実体のパスと同じURLになる
    func testSymlinkPathSharesSameURL() throws {
        let linkPath = root.appendingPathComponent("link.md").path
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: docPath)
        let viaLink = shareSync(linkPath)
        let direct = shareSync(docPath)
        XCTAssertEqual(viaLink, direct)
        XCTAssertTrue(controller.isShared(path: linkPath))
    }

    // 開いていないパスは.notOpen、ホストがなければ.noNetworkで、共有されない
    func testShareFailures() throws {
        let closedPath = root.appendingPathComponent("closed.md").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: closedPath))
        XCTAssertEqual(shareResult(closedPath), .failure(.notOpen))
        XCTAssertFalse(controller.isShared(path: closedPath))
        host = nil
        XCTAssertEqual(shareResult(docPath), .failure(.noNetwork))
        XCTAssertFalse(controller.isShared(path: docPath))
    }

    // 開いているが読めないパスは.unreadableで、共有されない
    func testUnreadableFileFails() {
        let missingPath = root.appendingPathComponent("missing.md").path
        openPaths.insert(WindowManager.resolvePath(missingPath))
        XCTAssertEqual(shareResult(missingPath), .failure(.unreadable))
        XCTAssertFalse(controller.isShared(path: missingPath))
    }

    // UTF-8でない文書は.unreadableで、共有されない
    func testNonUTF8FileFails() throws {
        let binaryPath = root.appendingPathComponent("binary.md").path
        try Data([0xFF, 0xFE]).write(to: URL(fileURLWithPath: binaryPath))
        openPaths.insert(WindowManager.resolvePath(binaryPath))
        XCTAssertEqual(shareResult(binaryPath), .failure(.unreadable))
        XCTAssertFalse(controller.isShared(path: binaryPath))
    }

    // FIFOは止まらずに.unreadableで答え、共有されない
    func testFIFOFailsWithoutHanging() {
        let fifoPath = root.appendingPathComponent("pipe.md").path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        openPaths.insert(WindowManager.resolvePath(fifoPath))
        XCTAssertEqual(shareResult(fifoPath), .failure(.unreadable))
        XCTAssertFalse(controller.isShared(path: fifoPath))
    }

    // 待ち受けが動き出したあとに失敗すると、すべての共有が終わって通知が1回出て、次のshareは新しいURLになる
    func testListenerFailureEndsAllShares() throws {
        let first = shareSync(docPath)
        _ = shareSync(otherPath)
        var count = 0
        let notified = expectation(description: "change posted")
        let observer = NotificationCenter.default.addObserver(
            forName: ShareController.didChangeNotification, object: controller, queue: nil
        ) { _ in
            count += 1
            notified.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let server = try XCTUnwrap(controller.server)
        server.listenerStateDidChange(.failed(.posix(.ENETDOWN)))
        wait(for: [notified], timeout: 10)
        XCTAssertEqual(count, 1)
        XCTAssertFalse(controller.isShared(path: docPath))
        XCTAssertFalse(controller.isShared(path: otherPath))
        XCTAssertNil(controller.url(forPath: docPath))
        NotificationCenter.default.removeObserver(observer)
        let second = shareSync(docPath)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(fetch(second.appendingPathComponent("doc")).status, 200)
    }

    // shareとunshareでそれぞれ通知が1回出て、共有中でないパスのunshareや再共有では出ない
    func testChangeNotifications() {
        var count = 0
        let observer = NotificationCenter.default.addObserver(
            forName: ShareController.didChangeNotification, object: controller, queue: nil
        ) { _ in count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = shareSync(docPath)
        XCTAssertEqual(count, 1)
        _ = shareSync(docPath)
        XCTAssertEqual(count, 1)
        controller.unshare(path: docPath)
        XCTAssertEqual(count, 2)
        controller.unshare(path: docPath)
        XCTAssertEqual(count, 2)
    }

    // documentChangedでeventsにつないだ接続にevent: changeが届く
    func testDocumentChangedNotifiesEventStream() {
        let url = shareSync(docPath)
        let client = EventStreamClient(pageURL: url)
        clients.append(client)
        wait(for: [client.expectation(containing: "retry: 2000\n\n")], timeout: 10)
        controller.documentChanged(path: docPath)
        wait(for: [client.expectation(containing: "event: change\ndata: 1\n\n")], timeout: 10)
    }

    // 唯一の共有をunshareすると、eventsにつないだ接続にevent: goneが届き、そのあとポートにつながらない
    func testUnshareSendsGoneToEventStream() {
        let url = shareSync(docPath)
        let client = EventStreamClient(pageURL: url)
        clients.append(client)
        wait(for: [client.expectation(containing: "retry: 2000\n\n")], timeout: 10)
        controller.unshare(path: docPath)
        wait(for: [client.expectation(containing: "event: gone\ndata: 1\n\n")], timeout: 10)
        XCTAssertTrue(eventuallyRefused(url.appendingPathComponent("doc")))
    }

    // ShareErrorの文言
    func testErrorMessages() {
        XCTAssertEqual(ShareController.ShareError.notOpen.message, "the file is not open in mdv")
        XCTAssertEqual(ShareController.ShareError.unreadable.message, "the file could not be read")
        XCTAssertEqual(ShareController.ShareError.noNetwork.message, "no local network connection")
        XCTAssertEqual(ShareController.ShareError.listenerFailed.message, "could not start the server")
    }

    // resolvePathはシンボリックリンクを実体のパスに直す
    func testResolvePathFollowsSymlinks() throws {
        let linkPath = root.appendingPathComponent("link.md").path
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: docPath)
        let expected = URL(fileURLWithPath: docPath).resolvingSymlinksInPath().path
        XCTAssertEqual(WindowManager.resolvePath(linkPath), expected)
        XCTAssertEqual(WindowManager.resolvePath(docPath), expected)
    }

    // isOpenは解決済みパスのウィンドウがあるときだけ真
    func testIsOpenReflectsOpenWindows() throws {
        let configDir = root.appendingPathComponent("config").path
        let manager = WindowManager(configDir: configDir)
        let resolved = WindowManager.resolvePath(docPath)
        XCTAssertFalse(manager.isOpen(path: resolved))
        manager.openOrFocus(filePath: docPath)
        let window = try XCTUnwrap(manager.findTargetWindow(excluding: nil))
        XCTAssertTrue(manager.isOpen(path: resolved))
        XCTAssertFalse(manager.isOpen(path: WindowManager.resolvePath(otherPath)))
        window.close()
        XCTAssertFalse(manager.isOpen(path: resolved))
    }
}
