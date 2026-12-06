import AppKit
import WebKit

class NoBeepWebView: WKWebView {
    var onEscape: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static let removedMenuIdentifiers: Set<String> = [
        "WKMenuItemIdentifierShareMenu",
        "WKMenuItemIdentifierShowWritingTools",
        "WKMenuItemIdentifierSpeechMenu"
    ]

    private static let removedMenuTitles: Set<String> = [
        "Summarize",
        "Services"
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)

        let itemsToRemove = menu.items.filter { item in
            if let id = item.identifier?.rawValue, Self.removedMenuIdentifiers.contains(id) {
                return true
            }
            if Self.removedMenuTitles.contains(item.title) {
                return true
            }
            if item.title == "Services" {
                return true
            }
            return false
        }
        for item in itemsToRemove {
            menu.removeItem(item)
        }

        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }

        guard let controller = window?.windowController as? MarkdownWindowController,
              controller.currentFilePath != nil else { return }

        controller.buildContextMenuItems(menu: menu)
    }
}

class MarkdownWindowController: NSWindowController, WKScriptMessageHandler, WKNavigationDelegate {
    struct LineInfo {
        let startLine: Int
        let endLine: Int
    }

    private var webView: NoBeepWebView!
    private var fileWatcher: FileWatcher?
    var filePath: String?
    var gitRoot: String?
    var cachedLineInfo: LineInfo?
    var currentFilePath: String? { filePath }
    private var isReady = false
    private var pendingMarkdown: String?
    private var pendingBasePath: String?
    private var currentZoom: CGFloat = 1.0
    private var isFileDeleted = false
    var shareController: ShareController = .shared

    var onWindowClose: ((String) -> Void)?
    var onWindowStateChange: ((NSWindow) -> Void)?

    init(windowState: WindowManager.WindowState) {
        let rect = NSRect(
            x: windowState.x ?? 200,
            y: windowState.y ?? 200,
            width: windowState.width,
            height: windowState.height
        )
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window = TitlebarTabsWindow(contentRect: rect, styleMask: styleMask, backing: .buffered, defer: false)
        window.title = "mdv"
        window.isReleasedWhenClosed = false

        super.init(window: window)

        setupWebView()
        window.contentView = webView
        window.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateTitle), name: ShareController.didChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(self, name: "ready")
        contentController.add(self, name: "openExternal")
        contentController.add(self, name: "contextMenu")
        contentController.add(self, name: "shortcutKey")
        config.userContentController = contentController

        webView = NoBeepWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.onEscape = { [weak self] in
            self?.webView.evaluateJavaScript("window.handleEscape()") { _, _ in }
        }
        #if DEBUG
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        #endif

        guard let resourceURL = Bundle.main.resourceURL else { return }
        let htmlURL = resourceURL.appendingPathComponent("index.html")
        webView.loadFileURL(htmlURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
    }

    func openFile(path: String) {
        filePath = path
        gitRoot = resolveGitRoot(for: path)
        window?.representedURL = URL(fileURLWithPath: path)
        isFileDeleted = false
        updateTitle()

        loadAndSendMarkdown()
        startWatching()
    }

    func reloadFile() {
        loadAndSendMarkdown()
    }

    static func displayTitle(fileName: String, isDeleted: Bool, isShared: Bool) -> String {
        fileName + (isDeleted ? " (削除済み)" : "") + (isShared ? " — Shared" : "")
    }

    @objc private func updateTitle() {
        guard let filePath else { return }
        window?.title = Self.displayTitle(fileName: (filePath as NSString).lastPathComponent,
                                          isDeleted: isFileDeleted, isShared: shareController.isShared(path: filePath))
    }

    private func resolveGitRoot(for path: String) -> String? {
        let dir = (path as NSString).deletingLastPathComponent
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", dir, "rev-parse", "--show-toplevel"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func relativePath(for absolutePath: String) -> String {
        guard let root = gitRoot else { return absolutePath }
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        if absolutePath.hasPrefix(rootPrefix) {
            return String(absolutePath.dropFirst(rootPrefix.count))
        }
        return absolutePath
    }

    func zoomIn() {
        currentZoom = min(currentZoom + 0.1, 3.0)
        webView.pageZoom = currentZoom
    }

    func zoomOut() {
        currentZoom = max(currentZoom - 0.1, 0.3)
        webView.pageZoom = currentZoom
    }

    func resetZoom() {
        currentZoom = 1.0
        webView.pageZoom = currentZoom
    }

    func performFind() {
        webView.evaluateJavaScript("window.showSearchBar()") { _, error in
            if let error = error {
                NSLog("showSearchBar error: \(error)")
            }
        }
    }

    func applyTheme(_ theme: String) {
        guard isReady else { return }
        webView.evaluateJavaScript("window.setTheme('\(theme)')") { _, error in
            if let error = error {
                NSLog("setTheme error: \(error)")
            }
        }
    }

    func evaluateSelectedText(completion: @escaping (String) -> Void) {
        webView.evaluateJavaScript("window.getSelection().toString()") { result, _ in
            completion(result as? String ?? "")
        }
    }

    func evaluateSelectionInfo(completion: @escaping (LineInfo?, String) -> Void) {
        let script = """
        (function() {
            var info = window.getContextMenuInfo();
            var text = window.getSelection().toString();
            return { startLine: info.startLine, endLine: info.endLine, text: text };
        })()
        """
        webView.evaluateJavaScript(script) { result, _ in
            guard let dict = result as? [String: Any] else {
                completion(nil, "")
                return
            }
            let text = dict["text"] as? String ?? ""
            if let start = dict["startLine"] as? Int, let end = dict["endLine"] as? Int {
                completion(LineInfo(startLine: start, endLine: end), text)
            } else {
                completion(nil, text)
            }
        }
    }

    @objc func toggleToc(_ sender: Any?) {
        webView.evaluateJavaScript("window.toggleToc()") { _, error in
            if let error = error {
                NSLog("toggleToc error: \(error)")
            }
        }
    }

    @objc func toggleWideContent(_ sender: Any?) {
        webView.evaluateJavaScript("window.toggleWideContent()") { _, error in
            if let error = error {
                NSLog("toggleWideContent error: \(error)")
            }
        }
    }

    private func loadAndSendMarkdown() {
        guard let filePath = filePath else { return }

        guard FileManager.default.fileExists(atPath: filePath) else {
            fileWatcher?.stop()
            isFileDeleted = true
            updateTitle()
            return
        }

        guard let markdown = try? String(contentsOfFile: filePath, encoding: .utf8) else {
            let alert = NSAlert()
            alert.messageText = "ファイルを読み込めません"
            alert.informativeText = "\(filePath) を開けませんでした"
            alert.alertStyle = .warning
            alert.runModal()
            return
        }
        let basePath = (filePath as NSString).deletingLastPathComponent
        sendMarkdown(markdown, basePath: basePath)
    }

    private func sendMarkdown(_ markdown: String, basePath: String? = nil) {
        guard isReady else {
            pendingMarkdown = markdown
            pendingBasePath = basePath
            return
        }
        guard let jsonData = try? JSONEncoder().encode(markdown),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return }
        let basePathArg: String
        if let basePath = basePath,
           let basePathData = try? JSONEncoder().encode(basePath),
           let basePathJson = String(data: basePathData, encoding: .utf8) {
            basePathArg = basePathJson
        } else {
            basePathArg = "null"
        }
        webView.evaluateJavaScript("window.updateMarkdown(\(jsonString), \(basePathArg))") { _, error in
            if let error = error {
                NSLog("evaluateJavaScript error: \(error)")
            }
        }
    }

    private func startWatching() {
        fileWatcher?.stop()
        guard let filePath = filePath else { return }
        fileWatcher = FileWatcher(filePath: filePath) { [weak self] in
            self?.loadAndSendMarkdown()
            self?.shareController.documentChanged(path: filePath)
        }
        fileWatcher?.start()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "ready":
            isReady = true
            if let pending = pendingMarkdown {
                let basePath = pendingBasePath
                pendingMarkdown = nil
                pendingBasePath = nil
                sendMarkdown(pending, basePath: basePath)
            }
            if let appDelegate = NSApp.delegate as? AppDelegate {
                applyTheme(appDelegate.resolvedTheme())
            }
        case "openExternal":
            if let urlString = message.body as? String, let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        case "contextMenu":
            if let dict = message.body as? [String: Any] {
                let startLine = dict["startLine"] as? Int
                let endLine = dict["endLine"] as? Int
                if let start = startLine, let end = endLine {
                    cachedLineInfo = LineInfo(startLine: start, endLine: end)
                } else {
                    cachedLineInfo = nil
                }
            } else {
                cachedLineInfo = nil
            }
        case "shortcutKey":
            if let key = message.body as? String {
                handleShortcutKey(key)
            }
        default:
            break
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url {
            if url.isFileURL {
                let ext = url.pathExtension.lowercased()
                if (ext == "md" || ext == "markdown") && navigationAction.navigationType == .linkActivated {
                    WindowManager.shared.openOrFocus(filePath: url.path)
                    decisionHandler(.cancel)
                } else {
                    decisionHandler(.allow)
                }
            } else if url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.cancel)
            }
        } else {
            decisionHandler(.allow)
        }
    }

    private func handleShortcutKey(_ key: String) {
        switch key {
        case "r":
            reloadFile()
        case "c":
            copyRelativePath(nil)
        case "C":
            copyFullPath(nil)
        case "l":
            performCopyRelativePathWithLines(nil)
        case "y":
            performCopyRelativePathWithLinesAndContent(nil)
        case "m":
            copyContent(nil)
        case "s":
            sendToApp()
        case "q":
            window?.performClose(nil)
        case "?":
            showShortcutHelp()
        default:
            break
        }
    }

    deinit {
        fileWatcher?.stop()
    }
}

extension MarkdownWindowController: NSWindowDelegate {
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        onWindowStateChange?(window)
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        onWindowStateChange?(window)
    }

    func windowWillClose(_ notification: Notification) {
        fileWatcher?.stop()
        if let path = filePath {
            shareController.unshare(path: path)
            onWindowClose?(path)
        }
    }
}
