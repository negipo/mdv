import AppKit
import XCTest
@testable import mdv

final class MermaidImageRendererTests: XCTestCase {
    private let validSource = "graph LR\n  A[開始] --> B[終了]"
    private let invalidSource = "graph LR\n  A -->"
    private let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private func render(_ source: String,
                        with renderer: MermaidImageRendering = MermaidImageRenderer.shared)
        -> Result<Data, MermaidImageFailure>? {
        let done = expectation(description: "render")
        var result: Result<Data, MermaidImageFailure>?
        renderer.render(source: source) { value in
            XCTAssertTrue(Thread.isMainThread)
            result = value
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return result
    }

    private func assertPNG(_ result: Result<Data, MermaidImageFailure>?,
                           file: StaticString = #filePath, line: UInt = #line) {
        guard case .success(let data)? = result else {
            XCTFail("expected PNG, got \(String(describing: result))", file: file, line: line)
            return
        }
        XCTAssertEqual(Array(data.prefix(8)), pngSignature, file: file, line: line)
        let pixelsWide = NSImage(data: data)?.representations.first?.pixelsWide ?? 0
        XCTAssertGreaterThan(pixelsWide, 0, file: file, line: line)
    }

    // 正しい図はPNGになり、画素の幅が0より大きい
    func testValidDiagramProducesPNG() {
        let result = render(validSource)
        assertPNG(result)
        if case .success(let data)? = result {
            try? data.write(to: URL(fileURLWithPath: "/tmp/mdv-mermaid-image-test.png"))
        }
    }

    // 構文が誤った図はsyntaxで返り、理由が空でない
    func testSyntaxErrorReturnsReason() {
        guard case .failure(.syntax(let message))? = render(invalidSource) else {
            XCTFail("expected syntax failure")
            return
        }
        XCTAssertFalse(message.isEmpty)
    }

    // 続けて2回描いても両方PNGで返る
    func testTwoConsecutiveRendersBothSucceed() {
        assertPNG(render(validSource))
        assertPNG(render("graph TD\n  X --> Y\n  Y --> Z"))
    }

    // 構文エラーの直後でも次の図は描ける
    func testValidRenderAfterSyntaxErrorSucceeds() {
        guard case .failure(.syntax)? = render(invalidSource) else {
            XCTFail("expected syntax failure")
            return
        }
        assertPNG(render(validSource))
    }

    // 読み込み前に同時に来た依頼も、頼んだ順にすべて正しい結果で返る
    func testConcurrentRequestsOnFreshRendererAreAllAnswered() {
        let renderer = MermaidImageRenderer()
        let sources = [validSource, invalidSource, "graph TD\n  X --> Y"]
        var results: [Int: Result<Data, MermaidImageFailure>] = [:]
        var order: [Int] = []
        let done = expectation(description: "all renders")
        done.expectedFulfillmentCount = sources.count
        for (index, source) in sources.enumerated() {
            renderer.render(source: source) { value in
                results[index] = value
                order.append(index)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 60)

        XCTAssertEqual(order, [0, 1, 2])
        assertPNG(results[0])
        guard case .failure(.syntax)? = results[1] else {
            XCTFail("expected syntax failure, got \(String(describing: results[1]))")
            return
        }
        assertPNG(results[2])
    }

    // 描画のためにウィンドウを画面に出さない
    func testRenderingDoesNotShowAnyWindow() {
        let visibleBefore = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        assertPNG(render(validSource))
        let visibleAfter = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        XCTAssertTrue(visibleAfter.isSubset(of: visibleBefore))
    }
}
