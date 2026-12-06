import XCTest
@testable import mdv

final class ShareRegistryTests: XCTestCase {
    // トークンは22文字のURL用base64で、1000回作っても重複しない
    func testMakeTokenFormatAndUniqueness() {
        var tokens = Set<String>()
        for _ in 0..<1000 {
            let token = ShareRegistry.makeToken()
            XCTAssertNotNil(token.range(of: "^[A-Za-z0-9_-]{22}$", options: .regularExpression))
            tokens.insert(token)
        }
        XCTAssertEqual(tokens.count, 1000)
    }

    // 同じパスを共有し直すと同じトークンで、解除してから共有すると別のトークンになる
    func testShareIsIdempotentAndUnshareRotatesToken() {
        let registry = ShareRegistry()
        let first = registry.share(path: "/tmp/a.md", canonicalPath: "/private/tmp/a.md")
        let second = registry.share(path: "/tmp/a.md", canonicalPath: "/private/tmp/a.md")
        XCTAssertEqual(first, second)
        registry.unshare(path: "/tmp/a.md")
        let third = registry.share(path: "/tmp/a.md", canonicalPath: "/private/tmp/a.md")
        XCTAssertNotEqual(first.token, third.token)
    }

    // 共有を解除すると前のトークンでは引けなくなり、対応表が空になる
    func testUnshareInvalidatesToken() {
        let registry = ShareRegistry()
        let entry = registry.share(path: "/tmp/a.md", canonicalPath: "/private/tmp/a.md")
        XCTAssertEqual(registry.entry(forToken: entry.token), entry)
        XCTAssertEqual(registry.entry(forPath: "/tmp/a.md"), entry)
        XCTAssertFalse(registry.isEmpty)
        XCTAssertEqual(registry.unshare(path: "/tmp/a.md"), entry)
        XCTAssertNil(registry.entry(forToken: entry.token))
        XCTAssertNil(registry.entry(forPath: "/tmp/a.md"))
        XCTAssertTrue(registry.isEmpty)
    }
}
