import Foundation
import Network

final class ShareServer {
    struct Limits {
        var maxConnections = 32
        var headerTimeout: TimeInterval = 5
        var sendTimeout: TimeInterval = 10
        var keepAliveInterval: TimeInterval = 20
    }

    private let router: ShareRouter
    private let limits: Limits
    private let sourceFilter: (UInt32) -> Bool
    private let onListenerFailure: () -> Void
    private let queue = DispatchQueue(label: "com.negipo.mdv.share-server")
    private var listener: NWListener?
    private var isListening = false
    private var startCompletion: ((Result<UInt16, Error>) -> Void)?
    private var connections: [ObjectIdentifier: ShareConnection] = [:]

    init(router: ShareRouter, limits: Limits = Limits(),
         sourceFilter: @escaping (UInt32) -> Bool = {
             LocalNetwork.isAllowedSource($0, interfaces: LocalNetwork.interfaces())
         },
         onListenerFailure: @escaping () -> Void = {}) {
        self.router = router
        self.limits = limits
        self.sourceFilter = sourceFilter
        self.onListenerFailure = onListenerFailure
    }

    deinit {
        listener?.cancel()
    }

    func start(completion: @escaping (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            self?.startListener(completion: completion)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            connections.values.filter { !$0.isClosing }.forEach { $0.close() }
        }
    }

    func notifyChanged(token: String) {
        queue.async { [weak self] in
            self?.streams(for: token).forEach { $0.sendEvent("event: change\ndata: 1\n\n") }
        }
    }

    func closeEventStreams(token: String) {
        queue.async { [self] in
            streams(for: token).forEach { $0.closeAfterSending("event: gone\ndata: 1\n\n") }
        }
    }

    func listenerStateDidChange(_ state: NWListener.State) {
        queue.async { [self] in
            applyListenerState(state)
        }
    }

    static func ipv4Address(of endpoint: NWEndpoint) -> UInt32? {
        guard case .hostPort(host: .ipv4(let address), port: _) = endpoint else { return nil }
        return address.rawValue.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func streams(for token: String) -> [ShareConnection] {
        connections.values.filter { $0.eventToken == token }
    }

    private func finishStart(_ result: Result<UInt16, Error>) {
        guard let completion = startCompletion else { return }
        startCompletion = nil
        DispatchQueue.main.async { completion(result) }
    }

    private func applyListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener?.port else { return }
            isListening = true
            finishStart(.success(port.rawValue))
        case .waiting(let error), .failed(let error):
            guard let current = listener else { return }
            current.cancel()
            listener = nil
            if isListening {
                DispatchQueue.main.async { [onListenerFailure] in onListenerFailure() }
            } else {
                finishStart(.failure(error))
            }
        case .cancelled:
            finishStart(.failure(NWError.posix(.ECANCELED)))
        default:
            break
        }
    }

    private func startListener(completion: @escaping (Result<UInt16, Error>) -> Void) {
        startCompletion = completion
        let parameters = NWParameters.tcp
        if let options = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            options.version = .v4
        }
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: .any)
        } catch {
            finishStart(.failure(error))
            return
        }
        listener.stateUpdateHandler = { [weak self] state in
            self?.applyListenerState(state)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        guard let address = ShareServer.ipv4Address(of: connection.endpoint), sourceFilter(address),
              connections.count < limits.maxConnections else {
            connection.cancel()
            return
        }
        let onClose: (ShareConnection) -> Void = { [weak self] closed in
            self?.connections.removeValue(forKey: ObjectIdentifier(closed))
        }
        let client = ShareConnection(
            connection: connection, router: router, limits: limits, queue: queue, onClose: onClose)
        connections[ObjectIdentifier(client)] = client
        client.start()
    }
}

final class ShareConnection {
    static let pieceSize = 65_536

    private let connection: NWConnection
    private let router: ShareRouter
    private let limits: ShareServer.Limits
    private let queue: DispatchQueue
    private let onClose: (ShareConnection) -> Void
    private var buffer = Data()
    private var headerTimer: DispatchWorkItem?
    private var pingTimer: DispatchSourceTimer?
    private var isClosed = false
    private(set) var isClosing = false
    private(set) var eventToken: String?

    init(connection: NWConnection, router: ShareRouter, limits: ShareServer.Limits, queue: DispatchQueue,
         onClose: @escaping (ShareConnection) -> Void) {
        self.connection = connection
        self.router = router
        self.limits = limits
        self.queue = queue
        self.onClose = onClose
    }

    deinit {
        pingTimer?.cancel()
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
        headerTimer = schedule(after: limits.headerTimeout) { [weak self] in self?.close() }
        receiveRequest()
    }

    func sendEvent(_ text: String) {
        guard !isClosing else { return }
        send(Data(text.utf8)) {}
    }

    func closeAfterSending(_ text: String) {
        guard !isClosed, !isClosing else { return }
        isClosing = true
        pingTimer?.cancel()
        send(Data(text.utf8)) { self.close() }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        headerTimer?.cancel()
        pingTimer?.cancel()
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
                respond(to: router.route(request))
            case .invalid:
                headerTimer?.cancel()
                sendInPieces(HTTPResponse(status: 400).serialized())
            case .incomplete:
                if isComplete || error != nil { close() } else { receiveRequest() }
            }
        }
    }

    private func respond(to route: ShareRoute) {
        switch route {
        case .response(let response):
            sendInPieces(response.serialized())
        case .events(let token):
            eventToken = token
            var head = HTTPResponse.eventStreamHead()
            head.append(Data("retry: 2000\n\n".utf8))
            send(head) { [weak self] in self?.startEventStream() }
        }
    }

    private func startEventStream() {
        guard !isClosing else { return }
        watchForPeerClose()
        let interval = limits.keepAliveInterval
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.sendEvent(": ping\n\n") }
        timer.resume()
        pingTimer = timer
    }

    private func watchForPeerClose() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self, !isClosed else { return }
            if isComplete || error != nil { close() } else { watchForPeerClose() }
        }
    }

    private func sendInPieces(_ data: Data, from offset: Int = 0) {
        let end = min(offset + ShareConnection.pieceSize, data.count)
        let isLast = end == data.count
        let piece = data.subdata(in: data.startIndex + offset..<data.startIndex + end)
        send(piece, context: .defaultStream, isComplete: isLast) { [weak self] in
            if isLast { self?.close() } else { self?.sendInPieces(data, from: end) }
        }
    }

    private func send(
        _ data: Data,
        context: NWConnection.ContentContext = .defaultMessage,
        isComplete: Bool = false,
        then next: @escaping () -> Void
    ) {
        guard !isClosed else { return }
        let timer = schedule(after: limits.sendTimeout) { [weak self] in self?.close() }
        connection.send(
            content: data,
            contentContext: context,
            isComplete: isComplete,
            completion: .contentProcessed { [weak self] error in
                timer.cancel()
                guard let self, !isClosed else { return }
                if error != nil { close() } else { next() }
            })
    }

    private func schedule(after interval: TimeInterval, _ action: @escaping () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + interval, execute: item)
        return item
    }
}
