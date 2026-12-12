import AppKit
import WebKit

protocol MermaidImageRendering {
    func render(source: String, completion: @escaping (Result<Data, MermaidImageFailure>) -> Void)
}

enum MermaidImageFailure: Error, Equatable {
    case syntax(String)
    case failed(String)
}

final class MermaidImageRenderer: NSObject, MermaidImageRendering {
    static let shared = MermaidImageRenderer()

    private typealias Completion = (Result<Data, MermaidImageFailure>) -> Void

    private struct Request {
        let source: String
        let completion: Completion
    }

    private enum LoadState {
        case loading
        case loaded
        case failed(String)
    }

    private static let pixelDensity: CGFloat = 2
    private static let defaultSize = NSSize(width: 800, height: 600)
    private static let renderScript = """
        const result = await window.renderMermaidImage(source);
        if (!result.ok) { return result; }
        const rect = document.getElementById("diagram").getBoundingClientRect();
        return { ok: true, x: rect.x, y: rect.y, width: rect.width, height: rect.height };
        """

    private let window: NSWindow
    private let webView: WKWebView
    private var loadState = LoadState.loading
    private var queue: [Request] = []
    private var isRendering = false

    override init() {
        let frame = NSRect(origin: .zero, size: Self.defaultSize)
        webView = WKWebView(frame: frame, configuration: WKWebViewConfiguration())
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.contentView = webView
        super.init()
        webView.navigationDelegate = self
        load()
    }

    func render(source: String, completion: @escaping (Result<Data, MermaidImageFailure>) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.render(source: source, completion: completion) }
            return
        }
        queue.append(Request(source: source, completion: completion))
        processNext()
    }

    private func load() {
        guard let htmlURL = Bundle.main.url(forResource: "mermaid-image", withExtension: "html") else {
            loadState = .failed("mermaid-image.html not found")
            return
        }
        loadState = .loading
        webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
    }

    private func processNext() {
        guard !isRendering, !queue.isEmpty else { return }
        switch loadState {
        case .loading:
            return
        case .failed(let message):
            failAll(message)
        case .loaded:
            let request = queue.removeFirst()
            isRendering = true
            draw(request.source) { [weak self] result in
                request.completion(result)
                self?.isRendering = false
                self?.processNext()
            }
        }
    }

    private func draw(_ source: String, completion: @escaping Completion) {
        resize(to: Self.defaultSize)
        webView.callAsyncJavaScript(Self.renderScript, arguments: ["source": source],
                                    in: nil, in: .page) { result in
            switch result {
            case .failure(let error):
                completion(.failure(.failed(error.localizedDescription)))
            case .success(let value):
                switch Self.parse(value) {
                case .failure(let failure):
                    completion(.failure(failure))
                case .success(let rect):
                    self.snapshot(rect, completion: completion)
                }
            }
        }
    }

    private static func parse(_ value: Any?) -> Result<CGRect, MermaidImageFailure> {
        guard let dict = value as? [String: Any], let isOK = dict["ok"] as? Bool else {
            return .failure(.failed("Unexpected result from renderer"))
        }
        guard isOK else {
            let message = dict["message"] as? String ?? ""
            return .failure(dict["kind"] as? String == "syntax" ? .syntax(message) : .failed(message))
        }
        let number = { (key: String) in (dict[key] as? NSNumber)?.doubleValue ?? 0 }
        let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
        guard rect.width > 0, rect.height > 0 else {
            return .failure(.failed("Diagram has no size"))
        }
        return .success(rect)
    }

    private func snapshot(_ rect: CGRect, completion: @escaping Completion) {
        resize(to: NSSize(width: max(Self.defaultSize.width, rect.maxX.rounded(.up)),
                          height: max(Self.defaultSize.height, rect.maxY.rounded(.up))))

        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.snapshotWidth = NSNumber(value: Double(rect.width * Self.pixelDensity))
        config.afterScreenUpdates = true
        webView.takeSnapshot(with: config) { image, error in
            guard let image else {
                completion(.failure(.failed(error?.localizedDescription ?? "Snapshot failed")))
                return
            }
            guard let png = Self.whiteBackgroundPNG(from: image) else {
                completion(.failure(.failed("Could not encode PNG")))
                return
            }
            completion(.success(png))
        }
    }

    private func resize(to size: NSSize) {
        guard webView.frame.size != size else { return }
        window.setContentSize(size)
        webView.frame = NSRect(origin: .zero, size: size)
    }

    private static func whiteBackgroundPNG(from image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: cgImage.width, height: cgImage.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        context.setFillColor(.white)
        context.fill(bounds)
        context.draw(cgImage, in: bounds)
        guard let flattened = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: flattened).representation(using: .png, properties: [:])
    }

    private func failAll(_ message: String) {
        let requests = queue
        queue.removeAll()
        requests.forEach { $0.completion(.failure(.failed(message))) }
    }
}

extension MermaidImageRenderer: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadState = .loaded
        processNext()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadState = .failed(error.localizedDescription)
        processNext()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        loadState = .failed(error.localizedDescription)
        processNext()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()
    }
}
