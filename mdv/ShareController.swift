import Foundation

final class ShareController {
    static let shared = ShareController(
        isOpen: { WindowManager.shared.isOpen(path: $0) },
        hostProvider: LocalNetwork.currentShareHost,
        assets: ShareAssets(directory: Bundle.main.resourceURL!))
    static let didChangeNotification = Notification.Name("ShareControllerDidChange")

    enum ShareError: Error, Equatable {
        case notOpen, unreadable, noNetwork, listenerFailed

        var message: String {
            switch self {
            case .notOpen: return "the file is not open in mdv"
            case .unreadable: return "the file could not be read"
            case .noNetwork: return "no local network connection"
            case .listenerFailed: return "could not start the server"
            }
        }
    }

    private struct PendingShare {
        let path: String
        let host: String
        let token: String
        let completion: (Result<URL, ShareError>) -> Void
    }

    private let isOpen: (String) -> Bool
    private let hostProvider: () -> String?
    private let assets: ShareAssets
    private let sourceFilter: ((UInt32) -> Bool)?
    private let registry = ShareRegistry()
    private(set) var server: ShareServer?
    private var port: UInt16?
    private var pending: [PendingShare] = []

    init(isOpen: @escaping (String) -> Bool, hostProvider: @escaping () -> String?,
         assets: ShareAssets, sourceFilter: ((UInt32) -> Bool)? = nil) {
        self.isOpen = isOpen
        self.hostProvider = hostProvider
        self.assets = assets
        self.sourceFilter = sourceFilter
    }

    func share(path: String, completion: @escaping (Result<URL, ShareError>) -> Void) {
        let resolved = WindowManager.resolvePath(path)
        guard isOpen(resolved) else { return completion(.failure(.notOpen)) }
        guard let host = hostProvider() else { return completion(.failure(.noNetwork)) }
        guard let canonical = SharedDocumentReader.canonicalPath(of: resolved),
              let data = SharedDocumentReader.read(path: resolved, canonicalPath: canonical),
              String(data: data, encoding: .utf8) != nil else {
            return completion(.failure(.unreadable))
        }
        let isNew = registry.entry(forPath: resolved) == nil
        let entry = registry.share(path: resolved, canonicalPath: canonical)
        if isNew { postChange() }
        if let port {
            completion(.success(makeURL(host: host, port: port, token: entry.token)))
            return
        }
        pending.append(PendingShare(path: resolved, host: host, token: entry.token, completion: completion))
        startServerIfNeeded()
    }

    func unshare(path: String) {
        let resolved = WindowManager.resolvePath(path)
        guard let entry = registry.unshare(path: resolved) else { return }
        server?.closeEventStreams(token: entry.token)
        let cancelled = pending.filter { $0.path == resolved }
        pending.removeAll { $0.path == resolved }
        if registry.isEmpty {
            server?.stop()
            server = nil
            port = nil
        }
        cancelled.forEach { $0.completion(.failure(.notOpen)) }
        postChange()
    }

    func isShared(path: String) -> Bool {
        registry.entry(forPath: WindowManager.resolvePath(path)) != nil
    }

    func url(forPath path: String) -> URL? {
        guard let entry = registry.entry(forPath: WindowManager.resolvePath(path)),
              let port, let host = hostProvider() else { return nil }
        return makeURL(host: host, port: port, token: entry.token)
    }

    func documentChanged(path: String) {
        guard let entry = registry.entry(forPath: WindowManager.resolvePath(path)) else { return }
        server?.notifyChanged(token: entry.token)
    }

    private func startServerIfNeeded() {
        guard server == nil else { return }
        let router = ShareRouter(registry: registry, assets: assets)
        weak var created: ShareServer?
        let onListenerFailure = { [weak self] in
            guard let self, let created, self.server === created else { return }
            listenerFailed()
        }
        let server = sourceFilter.map {
            ShareServer(router: router, sourceFilter: $0, onListenerFailure: onListenerFailure)
        } ?? ShareServer(router: router, onListenerFailure: onListenerFailure)
        created = server
        self.server = server
        server.start { [weak self, weak server] result in
            guard let self, let server, self.server === server else { return }
            switch result {
            case .success(let port): listenerStarted(port: port)
            case .failure: listenerFailed()
            }
        }
    }

    private func listenerStarted(port: UInt16) {
        self.port = port
        let waiting = pending
        pending.removeAll()
        waiting.forEach { $0.completion(.success(makeURL(host: $0.host, port: port, token: $0.token))) }
    }

    private func listenerFailed() {
        let waiting = pending
        pending.removeAll()
        server?.stop()
        server = nil
        port = nil
        let removed = registry.unshareAll()
        waiting.forEach { $0.completion(.failure(.listenerFailed)) }
        if !removed.isEmpty { postChange() }
    }

    private func makeURL(host: String, port: UInt16, token: String) -> URL {
        URL(string: "http://\(host):\(port)/d/\(token)/")!
    }

    private func postChange() {
        NotificationCenter.default.post(name: ShareController.didChangeNotification, object: self)
    }
}
