import Foundation
import Network

final class CLISocketServer {
    enum Command: Equatable {
        case share(path: String)
        case unshare(path: String)
        case renderMermaid(path: String, out: String)
    }

    struct Reply: Equatable {
        let status: Int
        let body: String
    }

    enum StartError: Error {
        case pathTooLong
        case notReady
    }

    typealias Handler = (Command, @escaping (Reply) -> Void) -> Void

    static let maxPathBytes = 104
    static let headerTimeout: TimeInterval = 5
    static let readyTimeout: TimeInterval = 5

    static var defaultSocketPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("mdv/run/cli.sock").path
    }

    private let socketPath: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.negipo.mdv.cli-socket-server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: CLISocketConnection] = [:]

    init(socketPath: String, handler: @escaping Handler) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        listener?.cancel()
    }

    func start() throws {
        guard socketPath.utf8.count < CLISocketServer.maxPathBytes else { throw StartError.pathTooLong }
        let directory = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        unlink(socketPath)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.unix(path: socketPath)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        var isReady = false
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                isReady = true
                ready.signal()
            case .failed, .cancelled:
                ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            accept(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + CLISocketServer.readyTimeout) == .success, isReady else {
            listener.cancel()
            throw StartError.notReady
        }
        queue.sync { self.listener = listener }
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            let all = connections.values
            connections.removeAll()
            all.forEach { $0.close() }
        }
        unlink(socketPath)
    }

    private func accept(_ connection: NWConnection) {
        let onClose: (CLISocketConnection) -> Void = { [weak self] closed in
            self?.connections.removeValue(forKey: ObjectIdentifier(closed))
        }
        let client = CLISocketConnection(connection: connection, handler: handler, queue: queue, onClose: onClose)
        connections[ObjectIdentifier(client)] = client
        client.start()
    }
}

final class CLISocketConnection {
    private let connection: NWConnection
    private let handler: CLISocketServer.Handler
    private let queue: DispatchQueue
    private let onClose: (CLISocketConnection) -> Void
    private var buffer = Data()
    private var headerTimer: DispatchWorkItem?
    private var isClosed = false
    private var didRespond = false

    init(connection: NWConnection, handler: @escaping CLISocketServer.Handler, queue: DispatchQueue,
         onClose: @escaping (CLISocketConnection) -> Void) {
        self.connection = connection
        self.handler = handler
        self.queue = queue
        self.onClose = onClose
    }

    deinit {
        connection.cancel()
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        let timer = DispatchWorkItem { [weak self] in self?.close() }
        headerTimer = timer
        queue.asyncAfter(deadline: .now() + CLISocketServer.headerTimeout, execute: timer)
        receiveRequest()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        headerTimer?.cancel()
        connection.cancel()
        onClose(self)
    }

    private func receiveRequest() {
        let limit = HTTPRequest.maxHeaderBytes
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { [weak self] data, _, isComplete, error in
            guard let self, !isClosed else { return }
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer) {
            case .complete(let request):
                headerTimer?.cancel()
                dispatch(request)
            case .invalid:
                headerTimer?.cancel()
                send(HTTPResponse.text(400, "bad request\n"))
            case .incomplete:
                if isComplete || error != nil { close() } else { receiveRequest() }
            }
        }
    }

    private func dispatch(_ request: HTTPRequest) {
        guard let command = CLISocketConnection.command(for: request) else {
            send(HTTPResponse.text(400, "bad request\n"))
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.handler(command) { reply in
                self?.queue.async {
                    self?.send(HTTPResponse.text(reply.status, reply.body))
                }
            }
        }
    }

    private static func command(for request: HTTPRequest) -> CLISocketServer.Command? {
        guard request.method == "GET", let path = request.query["path"], !path.isEmpty else { return nil }
        switch request.path {
        case "/share": return .share(path: path)
        case "/unshare": return .unshare(path: path)
        case "/render-mermaid":
            guard let out = request.query["out"], !out.isEmpty else { return nil }
            return .renderMermaid(path: path, out: out)
        default: return nil
        }
    }

    private func send(_ response: HTTPResponse) {
        guard !isClosed, !didRespond else { return }
        didRespond = true
        connection.send(
            content: response.serialized(),
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in self?.close() })
    }
}
