import XCTest
@testable import mdv

final class ShareMenuTests: XCTestCase {
    private var appDelegate: AppDelegate!

    override func setUp() {
        super.setUp()
        appDelegate = AppDelegate()
        appDelegate.buildMenu()
    }

    override func tearDown() {
        appDelegate = nil
        super.tearDown()
    }

    private func fileMenu() throws -> NSMenu {
        try XCTUnwrap(NSApplication.shared.mainMenu?.items.first { $0.submenu?.title == "File" }?.submenu)
    }

    // FileメニューでCloseの下に区切り線、Share on Local Network、Copy Network URLの順に並ぶ
    func testFileMenuHasShareItemsAfterClose() throws {
        let visibleItems = try fileMenu().items.filter { !$0.isAlternate }
        let closeIndex = try XCTUnwrap(visibleItems.firstIndex { $0.title == "Close" })
        XCTAssertEqual(visibleItems.count, closeIndex + 4)
        XCTAssertTrue(visibleItems[closeIndex + 1].isSeparatorItem)
        XCTAssertEqual(visibleItems[closeIndex + 2].title, "Share on Local Network")
        XCTAssertEqual(visibleItems[closeIndex + 3].title, "Copy Network URL")
    }

    // 共有の2項目にはショートカットがない
    func testShareItemsHaveNoKeyEquivalent() throws {
        let menu = try fileMenu()
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Share on Local Network")).keyEquivalent, "")
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Copy Network URL")).keyEquivalent, "")
    }

    // 手前に文書のウィンドウがないとき共有の2項目は押せず、Share on Local Networkのチェックが外れる
    func testShareItemsAreDisabledWithoutDocumentWindow() throws {
        let menu = try fileMenu()
        let shareItem = try XCTUnwrap(menu.item(withTitle: "Share on Local Network"))
        let copyItem = try XCTUnwrap(menu.item(withTitle: "Copy Network URL"))
        shareItem.state = .on

        XCTAssertFalse(appDelegate.validateMenuItem(shareItem))
        XCTAssertEqual(shareItem.state, .off)
        XCTAssertFalse(appDelegate.validateMenuItem(copyItem))
    }

    // 共有の結果がCLIへの返事の状態とURLや理由の本文になる
    func testCLIReplyForShareResult() throws {
        let url = try XCTUnwrap(URL(string: "http://h:1/d/t/"))
        XCTAssertEqual(AppDelegate.cliReply(forShareResult: .success(url)),
                       CLISocketServer.Reply(status: 200, body: "http://h:1/d/t/\n"))
        XCTAssertEqual(AppDelegate.cliReply(forShareResult: .failure(.notOpen)),
                       CLISocketServer.Reply(status: 404, body: "not open\n"))
        XCTAssertEqual(AppDelegate.cliReply(forShareResult: .failure(.noNetwork)),
                       CLISocketServer.Reply(status: 503, body: "no local network connection\n"))
    }

    // 共有に失敗したときの警告の説明文は理由の先頭を大文字にして句点を付けたものになる
    func testShareAlertInformativeText() {
        XCTAssertEqual(AppDelegate.shareAlertInformativeText(for: .notOpen), "The file is not open in mdv.")
        XCTAssertEqual(AppDelegate.shareAlertInformativeText(for: .unreadable), "The file could not be read.")
        XCTAssertEqual(AppDelegate.shareAlertInformativeText(for: .noNetwork), "No local network connection.")
        XCTAssertEqual(AppDelegate.shareAlertInformativeText(for: .listenerFailed), "Could not start the server.")
    }
}
