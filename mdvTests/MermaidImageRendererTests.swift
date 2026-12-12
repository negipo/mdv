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

    private static let stubPageHTML = """
        <!DOCTYPE html>
        <html><head><style>
        html, body { margin: 0; background: #fff; }
        #diagram { display: inline-block; width: 120px; height: 45px; background: #c00; }
        </style></head><body><div id="diagram"></div><script>
        window.renderMermaidImage = (source) => source === "hang"
          ? new Promise(() => {})
          : Promise.resolve({ ok: true, width: 120, height: 45 });
        </script></body></html>
        """

    private func makeStubPage() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdv-mermaid-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("index.html")
        try Self.stubPageHTML.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func pixelSize(_ result: Result<Data, MermaidImageFailure>?) -> CGSize? {
        guard case .success(let data)? = result, let rep = NSBitmapImageRep(data: data) else { return nil }
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    // 正しい図はPNGになり、画素の幅が0より大きい
    func testValidDiagramProducesPNG() {
        assertPNG(render(validSource))
    }

    // PNGの画素数は#diagramのCSS上の大きさのちょうど2倍になる
    func testPNGIsTwiceTheCSSSize() throws {
        let renderer = MermaidImageRenderer(pageURL: try makeStubPage())
        XCTAssertEqual(pixelSize(render("ok", with: renderer)), CGSize(width: 240, height: 90))
    }

    // 画面の倍率で大きく撮れたスナップショットも、指定した画素数のPNGにする
    func testPNGDensityDoesNotFollowBackingScale() throws {
        let snapshot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 180,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let image = NSImage(size: NSSize(width: 240, height: 90))
        image.addRepresentation(try XCTUnwrap(snapshot))

        let png = try XCTUnwrap(MermaidImageRenderer.whiteBackgroundPNG(from: image, pixelWidth: 240, pixelHeight: 90))

        XCTAssertEqual(pixelSize(.success(png)), CGSize(width: 240, height: 90))
    }

    // 300pxより広い図も縮まず、本来の幅で描かれる
    func testWideDiagramKeepsNaturalWidth() throws {
        let source = "graph LR\n" + (0..<8).map { "  N\($0)[Node number \($0)] --> N\($0 + 1)" }
            .joined(separator: "\n")
        let size = try XCTUnwrap(pixelSize(render(source)))
        XCTAssertGreaterThan(size.width, CGFloat((300 + 32) * 2))
    }

    // 時間切れになった依頼はfailedで返り、次の依頼は描ける
    func testRequestAfterTimeoutSucceeds() throws {
        let renderer = MermaidImageRenderer(pageURL: try makeStubPage(), timeout: 0.5)
        var hangResults: [Result<Data, MermaidImageFailure>] = []
        let timedOut = expectation(description: "timed out")
        renderer.render(source: "hang") { value in
            hangResults.append(value)
            timedOut.fulfill()
        }
        wait(for: [timedOut], timeout: 10)

        XCTAssertEqual(hangResults, [.failure(.failed("timed out"))])
        XCTAssertEqual(pixelSize(render("ok", with: renderer)), CGSize(width: 240, height: 90))
        XCTAssertEqual(hangResults.count, 1)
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
