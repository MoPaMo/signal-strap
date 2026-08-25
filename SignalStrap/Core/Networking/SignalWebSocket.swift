import Foundation

/// A persistent websocket to a Signal endpoint. Signal frames each RPC as a
/// binary `WebSocketMessage` protobuf: the server pushes `request` frames (e.g.
/// an incoming message envelope on `PUT /api/v1/message`) and the client replies
/// with `response` frames. The client can also originate requests.
///
/// Used in two modes:
///  - **Provisioning:** unauthenticated, to `/v1/websocket/provisioning/`, to
///    receive the primary device's provisioning message during QR linking.
///  - **Authenticated:** to `/v1/websocket/` with device credentials, to receive
///    the live message stream once linked.
actor SignalWebSocket {
    enum SocketError: Error { case notConnected, closed }

    private var task: URLSessionWebSocketTask?
    private let session: URLSession
    private var receiveLoop: Task<Void, Never>?

    /// Async stream of inbound server-originated requests (envelopes, etc.).
    private var requestContinuation: AsyncStream<WebSocketMessage.Request>.Continuation?
    let inboundRequests: AsyncStream<WebSocketMessage.Request>

    /// Pending client-originated requests awaiting a matching response id.
    private var pendingResponses: [UInt64: CheckedContinuation<WebSocketMessage.Response, Error>] = [:]
    private var nextRequestId: UInt64 = 1

    init(session: URLSession = URLSession(configuration: .default)) {
        self.session = session
        var continuation: AsyncStream<WebSocketMessage.Request>.Continuation!
        self.inboundRequests = AsyncStream { continuation = $0 }
        self.requestContinuation = continuation
    }

    func connect(url: URL, credentials: RestClient.Credentials?) {
        var request = URLRequest(url: url)
        request.setValue(ServiceConfig.userAgent, forHTTPHeaderField: "X-Signal-Agent")
        if let credentials {
            let token = "\(credentials.username):\(credentials.password)"
            let encoded = Data(token.utf8).base64EncodedString()
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
        let task = session.webSocketTask(with: request)
        self.task = task
        task.resume()
        receiveLoop = Task { await runReceiveLoop() }
    }

    func disconnect() {
        receiveLoop?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        for (_, cont) in pendingResponses {
            cont.resume(throwing: SocketError.closed)
        }
        pendingResponses.removeAll()
    }

    /// Sends a client-originated request and awaits the server's response frame.
    func send(verb: String, path: String, body: Data = Data(),
              headers: [String] = []) async throws -> WebSocketMessage.Response {
        guard let task else { throw SocketError.notConnected }
        let id = nextRequestId
        nextRequestId += 1
        let message = WebSocketMessage.request(
            .init(verb: verb, path: path, body: body, headers: headers, id: id))
        return try await withCheckedThrowingContinuation { continuation in
            pendingResponses[id] = continuation
            Task {
                do {
                    try await task.send(.data(message.encoded()))
                } catch {
                    pendingResponses[id] = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Acknowledges a server request so the server dequeues the message.
    func acknowledge(requestId: UInt64) async {
        guard let task else { return }
        let ack = WebSocketMessage.responseOK(id: requestId)
        try? await task.send(.data(ack.encoded()))
    }

    private func runReceiveLoop() async {
        while let task, !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case let .data(data):
                    await handle(data)
                case let .string(string):
                    await handle(Data(string.utf8))
                @unknown default:
                    break
                }
            } catch {
                requestContinuation?.finish()
                break
            }
        }
    }

    private func handle(_ data: Data) async {
        guard let message = try? WebSocketMessage.decode(data) else { return }
        switch message.type {
        case .request:
            if let request = message.request {
                requestContinuation?.yield(request)
            }
        case .response:
            if let response = message.response,
               let continuation = pendingResponses.removeValue(forKey: response.id) {
                continuation.resume(returning: response)
            }
        case .unknown:
            break
        }
    }
}
