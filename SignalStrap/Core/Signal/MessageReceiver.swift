import Foundation
import LibSignalClient

/// Maintains the authenticated websocket and turns inbound envelopes into stored
/// `Message`s, using the same fetch model as Signal Desktop: there is no push.
/// While connected, the server streams whatever has been queued for this device
/// as `PUT /api/v1/message` requests and then sends a `PUT /api/v1/queue/empty`
/// marker once the backlog is drained; the client acknowledges each so the server
/// advances the queue, and sends periodic keepalives to hold the socket open.
///
/// Two drive modes share that machinery:
///  - `start()` — foreground: connect and stay connected (with keepalive), so new
///    messages arrive live for as long as the app is in use.
///  - `fetchAndDrain(maxSeconds:)` — a one-shot used by watchOS background refresh:
///    connect, drain until the queue-empty marker (or a deadline), then disconnect.
///
/// Decryption uses libsignal's session ciphers, dispatched on the envelope type —
/// including sealed sender (unidentified sender), Signal's default inbound path,
/// where the sender identity is recovered from the decrypted sender certificate
/// rather than the envelope. Attachments are downloaded and cached as they arrive.
///
/// Delivers finished messages to a handler on the main actor so the UI updates.
actor MessageReceiver {
    enum ConnectionState: String, Sendable {
        case offline        // no socket
        case connecting     // socket opening
        case connected      // socket up, backlog still draining
        case caughtUp       // queue-empty marker received
    }

    private let store: SignalProtocolStore
    private let account: Account
    private let attachments: AttachmentService
    private var socket: SignalWebSocket?
    private var pumpTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?

    /// Keepalive cadence. Signal's socket idles out after ~60s, so we ping inside that.
    private static let keepAliveInterval: TimeInterval = 30

    /// Called with each decoded incoming message and the sender's service id.
    private let onMessage: @Sendable (Message, _ senderAci: String) async -> Void
    /// Called whenever the connection state changes, so the UI can reflect it.
    private let onState: @Sendable (ConnectionState) async -> Void

    /// Resumed when the queue-empty marker arrives, so a one-shot drain can finish.
    private var queueEmptyContinuation: CheckedContinuation<Void, Never>?

    init(store: SignalProtocolStore, account: Account, attachments: AttachmentService,
         onMessage: @escaping @Sendable (Message, String) async -> Void,
         onState: @escaping @Sendable (ConnectionState) async -> Void = { _ in }) {
        self.store = store
        self.account = account
        self.attachments = attachments
        self.onMessage = onMessage
        self.onState = onState
    }

    // MARK: Foreground (stay-connected) mode

    func start() {
        guard socket == nil else { return }  // already connected
        connect(keepAlive: true)
    }

    func stop() {
        teardown()
    }

    // MARK: Background refresh (one-shot drain) mode

    /// Connects, drains the queue until the server's queue-empty marker arrives or
    /// `maxSeconds` elapses, then disconnects. Used from a watchOS background-refresh
    /// task so the watch catches up on messages without being open.
    func fetchAndDrain(maxSeconds: TimeInterval) async {
        connect(keepAlive: false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queueEmptyContinuation = continuation
            // Safety deadline so a stalled socket can't hang the background task.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(maxSeconds * 1_000_000_000))
                await self?.finishDrain()
            }
        }
        teardown()
    }

    private func finishDrain() {
        queueEmptyContinuation?.resume()
        queueEmptyContinuation = nil
    }

    // MARK: Connection

    private func connect(keepAlive: Bool) {
        let socket = SignalWebSocket()
        self.socket = socket
        let url = ServiceConfig.serviceWebSocketURL.appendingPathComponent("v1/websocket/")
        Task {
            await notify(.connecting)
            await socket.connect(url: url, credentials: account.credentials)
            await notify(.connected)
            pumpTask = Task { await pump(socket) }
            if keepAlive { keepAliveTask = Task { await runKeepAlive(socket) } }
        }
    }

    private func teardown() {
        pumpTask?.cancel(); pumpTask = nil
        keepAliveTask?.cancel(); keepAliveTask = nil
        let socket = self.socket
        self.socket = nil
        finishDrain()
        Task {
            await socket?.disconnect()
            await notify(.offline)
        }
    }

    private func notify(_ state: ConnectionState) async {
        await onState(state)
    }

    private func runKeepAlive(_ socket: SignalWebSocket) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.keepAliveInterval * 1_000_000_000))
            if Task.isCancelled { return }
            _ = try? await socket.send(verb: "GET", path: "/v1/keepalive")
        }
    }

    private func pump(_ socket: SignalWebSocket) async {
        for await request in await socket.inboundRequests {
            if request.verb == "PUT", request.path.hasPrefix("/api/v1/message") {
                await handleEnvelopeBody(request.body)
            } else if request.path.hasPrefix("/api/v1/queue/empty") {
                // Backlog drained: the device is now caught up.
                await notify(.caughtUp)
                finishDrain()
            }
            // Always acknowledge so the server advances / clears the queue.
            await socket.acknowledge(requestId: request.id)
        }
    }

    private func handleEnvelopeBody(_ body: Data) async {
        guard let envelope = try? SignalEnvelope.decode(body) else { return }
        do {
            guard let decrypted = try decrypt(envelope) else { return }  // receipts / control
            let content = try SignalContent.decode(decrypted.plaintext)
            guard let dataMessage = content.dataMessage else { return }
            await materialize(dataMessage, senderServiceId: decrypted.senderServiceId,
                              timestampMs: envelope.timestamp)
        } catch {
            // A decryption failure for one message shouldn't tear down the socket;
            // a production client would request a session reset here.
            NSLog("SignalStrap: failed to decrypt envelope: \(error)")
        }
    }

    /// The plaintext `Content` bytes plus the resolved sender. For sealed-sender
    /// envelopes the sender is not in the envelope — it comes from the decrypted
    /// sender certificate — so decryption must surface it here.
    private struct Decrypted {
        let plaintext: Data
        let senderServiceId: String
        let senderDevice: UInt32
    }

    /// Signal's production trust root for unidentified-sender (sealed-sender)
    /// certificates. A 33-byte Curve25519 public key, base64-encoded.
    private static let unidentifiedSenderTrustRoot: PublicKey = {
        let raw = Data(base64Encoded: "BXu6QIKVz5MA8gstzfOgRQGqyLqOwNKHL6INkv3IHWMF")!
        // swiftlint:disable:next force_try
        return try! PublicKey(raw)
    }()

    enum ReceiverError: Error { case invalidSenderCertificate }

    /// Runs the appropriate libsignal cipher for the envelope type. Returns the
    /// decrypted `Content` bytes + sender, or nil for message types we don't surface.
    private func decrypt(_ envelope: SignalEnvelope) throws -> Decrypted? {
        let context = NullContext()
        let localAddress = try self.localAddress()
        switch envelope.type {
        case .ciphertext:
            let address = try ProtocolAddress(name: envelope.sourceServiceId,
                                              deviceId: envelope.sourceDevice)
            let message = try SignalMessage(bytes: envelope.content)
            let plaintext = try signalDecrypt(
                message: message, from: address, to: localAddress,
                sessionStore: store, identityStore: store, context: context)
            return Decrypted(plaintext: plaintext,
                             senderServiceId: envelope.sourceServiceId,
                             senderDevice: envelope.sourceDevice)
        case .prekeyBundle:
            let address = try ProtocolAddress(name: envelope.sourceServiceId,
                                              deviceId: envelope.sourceDevice)
            let message = try PreKeySignalMessage(bytes: envelope.content)
            let plaintext = try signalDecryptPreKey(
                message: message, from: address, localAddress: localAddress,
                sessionStore: store, identityStore: store,
                preKeyStore: store, signedPreKeyStore: store,
                kyberPreKeyStore: store, context: context)
            return Decrypted(plaintext: plaintext,
                             senderServiceId: envelope.sourceServiceId,
                             senderDevice: envelope.sourceDevice)
        case .unidentifiedSender:
            return try decryptSealedSender(envelope, context: context)
        case .receipt, .unknown:
            return nil
        }
    }

    /// This device's own address — required by the 0.108.x decrypt/encrypt APIs.
    private func localAddress() throws -> ProtocolAddress {
        try ProtocolAddress(name: account.aci, deviceId: account.deviceId)
    }

    /// Sealed sender: decrypt the outer layer to a `UnidentifiedSenderMessageContent`,
    /// validate the sender certificate, then decrypt the inner message with the
    /// cipher matching its type. The sender identity comes from the certificate,
    /// since the envelope deliberately omits it.
    private func decryptSealedSender(_ envelope: SignalEnvelope,
                                     context: StoreContext) throws -> Decrypted? {
        let usmc = try UnidentifiedSenderMessageContent(
            message: envelope.content, identityStore: store, context: context)

        let certificate = usmc.senderCertificate
        let validationTime = envelope.timestamp == 0
            ? UInt64(Date().timeIntervalSince1970 * 1000)
            : envelope.timestamp
        guard try certificate.validate(trustRoot: Self.unidentifiedSenderTrustRoot,
                                       time: validationTime) else {
            throw ReceiverError.invalidSenderCertificate
        }

        let senderServiceId = certificate.senderUuid
        let senderDevice = certificate.deviceId
        let sender = try ProtocolAddress(name: senderServiceId, deviceId: senderDevice)
        let localAddress = try self.localAddress()

        let plaintext: Data
        switch usmc.messageType {
        case .whisper:
            let message = try SignalMessage(bytes: usmc.contents)
            plaintext = try signalDecrypt(
                message: message, from: sender, to: localAddress,
                sessionStore: store, identityStore: store, context: context)
        case .preKey:
            let message = try PreKeySignalMessage(bytes: usmc.contents)
            plaintext = try signalDecryptPreKey(
                message: message, from: sender, localAddress: localAddress,
                sessionStore: store, identityStore: store,
                preKeyStore: store, signedPreKeyStore: store,
                kyberPreKeyStore: store, context: context)
        case .senderKey:
            // Group message delivered via a sender key.
            plaintext = try groupDecrypt(usmc.contents, from: sender, store: store, context: context)
        default:
            // Plaintext content (e.g. decryption-error receipts) — nothing to show.
            return nil
        }
        return Decrypted(plaintext: plaintext,
                         senderServiceId: senderServiceId, senderDevice: senderDevice)
    }

    /// Converts a decoded `DataMessage` into a stored `Message`, downloading any
    /// attachment first.
    private func materialize(_ dataMessage: SignalDataMessage, senderServiceId sender: String,
                             timestampMs: UInt64) async {
        let timestamp = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000)

        if let attachment = dataMessage.attachments.first {
            let kind: Message.Kind = attachment.isVoiceMessage ? .voice
                : (attachment.isImage ? .image : .text)
            var message = Message(
                conversationId: sender, direction: .incoming, kind: kind,
                body: dataMessage.body, timestamp: timestamp, deliveryState: .received,
                attachmentContentType: attachment.contentType)
            if let filename = try? await attachments.download(attachment) {
                message.attachmentFilename = filename
            }
            await onMessage(message, sender)
        } else if !dataMessage.body.isEmpty {
            let message = Message(
                conversationId: sender, direction: .incoming, kind: .text,
                body: dataMessage.body, timestamp: timestamp, deliveryState: .received)
            await onMessage(message, sender)
        }
    }
}
