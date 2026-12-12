import AppKit

// MARK: - Share

extension AppDelegate {
    func addShareMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())
        menu.addItem(withTitle: "Share on Local Network", action: #selector(toggleShareAction(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy Network URL", action: #selector(copyNetworkURLAction(_:)), keyEquivalent: "")
    }

    func validateShareMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        let isToggle = menuItem.action == #selector(toggleShareAction(_:))
        guard isToggle || menuItem.action == #selector(copyNetworkURLAction(_:)) else { return nil }
        guard let window = NSApplication.shared.keyWindow,
              let controller = window.windowController as? MarkdownWindowController,
              let path = controller.filePath else {
            if isToggle { menuItem.state = .off }
            return false
        }
        let isShared = controller.shareController.isShared(path: path)
        if isToggle {
            menuItem.state = isShared ? .on : .off
            return true
        }
        return isShared
    }

    @objc func toggleShareAction(_ sender: Any?) {
        withKeyWindowController { controller in
            guard let path = controller.filePath else { return }
            let shareController = controller.shareController
            if shareController.isShared(path: path) {
                shareController.unshare(path: path)
                return
            }
            shareController.share(path: path) { result in
                switch result {
                case .success(let url): Self.copyToPasteboard(url)
                case .failure(let error): Self.showShareFailedAlert(error)
                }
            }
        }
    }

    @objc func copyNetworkURLAction(_ sender: Any?) {
        withKeyWindowController { controller in
            guard let path = controller.filePath,
                  let url = controller.shareController.url(forPath: path) else { return }
            Self.copyToPasteboard(url)
        }
    }

    static func cliReply(forShareResult result: Result<URL, ShareController.ShareError>) -> CLISocketServer.Reply {
        switch result {
        case .success(let url): return CLISocketServer.Reply(status: 200, body: "\(url.absoluteString)\n")
        case .failure(.notOpen): return CLISocketServer.Reply(status: 404, body: "not open\n")
        case .failure(let error): return CLISocketServer.Reply(status: 503, body: "\(error.message)\n")
        }
    }

    static func shareAlertInformativeText(for error: ShareController.ShareError) -> String {
        error.message.prefix(1).uppercased() + error.message.dropFirst() + "."
    }

    func startCLISocketIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let server = CLISocketServer(socketPath: CLISocketServer.defaultSocketPath) { command, reply in
            Self.handleCLICommand(command, reply: reply)
        }
        do {
            try server.start()
            cliSocketServer = server
        } catch {
            NSLog("Could not start the command line socket: \(error)")
        }
    }

    func stopCLISocket() {
        cliSocketServer?.stop()
        cliSocketServer = nil
    }

    private static func handleCLICommand(
        _ command: CLISocketServer.Command,
        reply: @escaping (CLISocketServer.Reply) -> Void
    ) {
        switch command {
        case .share(let path):
            ShareController.shared.share(path: path) { reply(cliReply(forShareResult: $0)) }
        case .unshare(let path):
            ShareController.shared.unshare(path: path)
            reply(CLISocketServer.Reply(status: 200, body: ""))
        case .renderMermaid(let path, let out):
            renderMermaidReply(path: path, out: out, renderer: MermaidImageRenderer.shared, reply: reply)
        }
    }

    private static func copyToPasteboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
    }

    private static func showShareFailedAlert(_ error: ShareController.ShareError) {
        let alert = NSAlert()
        alert.messageText = "Could not share this document."
        alert.informativeText = shareAlertInformativeText(for: error)
        alert.alertStyle = .warning
        alert.runModal()
    }
}
