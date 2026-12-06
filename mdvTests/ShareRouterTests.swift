import XCTest
@testable import mdv

final class ShareRouterTests: XCTestCase {
    private var root: URL!
    private var assetsDirectory: URL!
    private var registry: ShareRegistry!
    private var router: ShareRouter!
    private var docPath: String!
    private var token: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        assetsDirectory = root.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        let assets: [String: String] = [
            "share.html": "<html>page</html>",
            "share.js": "console.log(1)",
            "style.css": "body {}",
            "KaTeX_Main-Regular.woff2": "font"
        ]
        for (name, content) in assets {
            try Data(content.utf8).write(to: assetsDirectory.appendingPathComponent(name))
        }
        docPath = root.appendingPathComponent("note.md").path
        try Data("# Hello".utf8).write(to: URL(fileURLWithPath: docPath))
        let canonical = try XCTUnwrap(SharedDocumentReader.canonicalPath(of: docPath))
        registry = ShareRegistry()
        token = registry.share(path: docPath, canonicalPath: canonical).token
        router = ShareRouter(registry: registry, assets: ShareAssets(directory: assetsDirectory))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func request(_ path: String, method: String = "GET") -> HTTPRequest {
        HTTPRequest(method: method, path: path, query: [:])
    }

    private func response(_ path: String, method: String = "GET") -> HTTPResponse? {
        guard case .response(let response) = router.route(request(path, method: method)) else { return nil }
        return response
    }

    // 共有中でない文字列は、どの経路でも404
    func testUnknownTokenIsNotFound() {
        for path in ["/d/unknown", "/d/unknown/", "/d/unknown/doc", "/d/unknown/events", "/d/unknown/share.js"] {
            XCTAssertEqual(router.route(request(path)), .response(.notFound), path)
        }
    }

    // 末尾に/を付けた経路はページを返し、CSPとno-storeを付ける
    func testPageIsServedWithContentSecurityPolicy() throws {
        let page = try XCTUnwrap(response("/d/\(token!)/"))
        XCTAssertEqual(page.status, 200)
        XCTAssertEqual(String(data: page.body, encoding: .utf8), "<html>page</html>")
        XCTAssertEqual(page.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(page.headers["Content-Security-Policy"], ShareRouter.pageContentSecurityPolicy)
        XCTAssertEqual(page.headers["Cache-Control"], "no-store")
    }

    // 末尾に/がない経路は/付きへ301で転送する
    func testMissingTrailingSlashRedirects() throws {
        let redirect = try XCTUnwrap(response("/d/\(token!)"))
        XCTAssertEqual(redirect.status, 301)
        XCTAssertEqual(redirect.headers["Location"], "/d/\(token!)/")
    }

    // docはファイル名と原文をJSONで返す
    func testDocReturnsNameAndMarkdown() throws {
        let doc = try XCTUnwrap(response("/d/\(token!)/doc"))
        XCTAssertEqual(doc.status, 200)
        XCTAssertEqual(doc.headers["Content-Type"], "application/json")
        XCTAssertEqual(doc.headers["Cache-Control"], "no-store")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: doc.body) as? [String: String])
        XCTAssertEqual(json, ["name": "note.md", "markdown": "# Hello"])
    }

    // 文書が消えたときは404ではなく503を返す
    func testMissingDocumentIsUnavailable() throws {
        try FileManager.default.removeItem(atPath: docPath)
        XCTAssertEqual(response("/d/\(token!)/doc")?.status, 503)
    }

    // UTF-8でない文書は503を返す
    func testNonUTF8DocumentIsUnavailable() throws {
        try Data([0xFF, 0xFE]).write(to: URL(fileURLWithPath: docPath))
        XCTAssertEqual(response("/d/\(token!)/doc")?.status, 503)
    }

    // eventsは変更通知の経路になる
    func testEventsRoute() {
        XCTAssertEqual(router.route(request("/d/\(token!)/events")), .events(token: token))
    }

    // 許可した資産は正しいContent-Typeで返す
    func testAllowedAssetsAreServed() throws {
        let script = try XCTUnwrap(response("/d/\(token!)/share.js"))
        XCTAssertEqual(script.status, 200)
        XCTAssertEqual(script.headers["Content-Type"], "text/javascript; charset=utf-8")
        XCTAssertEqual(String(data: script.body, encoding: .utf8), "console.log(1)")
        let style = try XCTUnwrap(response("/d/\(token!)/style.css"))
        XCTAssertEqual(style.headers["Content-Type"], "text/css; charset=utf-8")
        let font = try XCTUnwrap(response("/d/\(token!)/KaTeX_Main-Regular.woff2"))
        XCTAssertEqual(font.status, 200)
        XCTAssertEqual(font.headers["Content-Type"], "font/woff2")
    }

    // 資産にはprivateで1日のCache-Controlが付き、gzがなければContent-Encodingは付かない
    func testAssetsCarryCacheControl() throws {
        for name in ["share.js", "style.css", "KaTeX_Main-Regular.woff2"] {
            let asset = try XCTUnwrap(response("/d/\(token!)/\(name)"))
            XCTAssertEqual(asset.status, 200, name)
            XCTAssertEqual(asset.headers["Cache-Control"], "private, max-age=86400", name)
            XCTAssertNil(asset.headers["Content-Encoding"], name)
        }
    }

    // share.js.gzがあれば、share.jsの要求にgzの中身をContent-Encoding: gzipで返す
    func testCompressedAssetIsPreferred() throws {
        let compressed = Data([0x1F, 0x8B, 0x08, 0x00, 0x01, 0x02])
        try compressed.write(to: assetsDirectory.appendingPathComponent("share.js.gz"))
        let script = try XCTUnwrap(response("/d/\(token!)/share.js"))
        XCTAssertEqual(script.status, 200)
        XCTAssertEqual(script.headers["Content-Encoding"], "gzip")
        XCTAssertEqual(script.headers["Content-Type"], "text/javascript; charset=utf-8")
        XCTAssertEqual(script.headers["Cache-Control"], "private, max-age=86400")
        XCTAssertEqual(script.body, compressed)
    }

    // share.js.gzそのものの要求は、ファイルがあっても404
    func testCompressedAssetNameIsNotFound() throws {
        try Data([0x1F, 0x8B]).write(to: assetsDirectory.appendingPathComponent("share.js.gz"))
        XCTAssertEqual(router.route(request("/d/\(token!)/share.js.gz")), .response(.notFound))
    }

    // 経路の表にない要求はすべて404
    func testUnlistedPathsAreNotFound() {
        let paths = [
            "/d/\(token!)/index.html", "/d/\(token!)/renderer.js", "/d/\(token!)/share.js.map",
            "/d/\(token!)/../share.js", "/d/\(token!)/%2e%2e/x", "/d/\(token!)/file", "/d/\(token!)/a/b",
            "/d/\(token!)/katex.min.css", "/", "/d/", "/cli/share"
        ]
        for path in paths {
            XCTAssertEqual(router.route(request(path)), .response(.notFound), path)
        }
    }

    // GET以外は405
    func testNonGetMethodIsRejected() {
        XCTAssertEqual(response("/d/\(token!)/doc", method: "POST")?.status, 405)
    }

    // 共有を解除すると、それまで返していた経路がすべて404になる
    func testUnshareMakesAllRoutesNotFound() {
        let paths = [
            "/d/\(token!)", "/d/\(token!)/", "/d/\(token!)/doc", "/d/\(token!)/events", "/d/\(token!)/share.js"
        ]
        XCTAssertNotEqual(router.route(request("/d/\(token!)/doc")), .response(.notFound))
        registry.unshare(path: docPath)
        for path in paths {
            XCTAssertEqual(router.route(request(path)), .response(.notFound), path)
        }
    }

    // 資産名はfixedNamesかKaTeXのフォント名だけを許す
    func testIsAllowedName() {
        XCTAssertTrue(ShareAssets.isAllowedName("share.js"))
        XCTAssertTrue(ShareAssets.isAllowedName("katex.min.css"))
        XCTAssertTrue(ShareAssets.isAllowedName("KaTeX_Size1-Regular.woff2"))
        XCTAssertFalse(ShareAssets.isAllowedName("share.html"))
        XCTAssertFalse(ShareAssets.isAllowedName("KaTeX_.woff2"))
        XCTAssertFalse(ShareAssets.isAllowedName("KaTeX_Main.woff2\n"))
        XCTAssertFalse(ShareAssets.isAllowedName("KaTeX_../x.woff2"))
    }
}
