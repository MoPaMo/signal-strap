import Foundation
import LibSignalClient

/// Maintains the authenticated websocket and turns inbound envelopes into stored
/// `Message`s. Decryption uses libsignal's session ciphers, dispatched on the
/// envelope type. Attachments are downloaded and cached as they arrive.
///
/// Delivers finished messages to a handler on the main actor so the UI updates.
actor MessageReceiver {
    private let store: SignalProtocolStore
    private let account: Account
    private let attachments: AttachmentService
    private let socket = SignalWebSocket()
    private var pumpTask: Task<Void, Never>?

    /// Called with each decoded incoming message and the sender's service id.
    private let onMessage: @Sendable (Message, _ senderAci: String) async -> Void

    init(store: SignalProtocolStore, account: Account, attachments: AttachmentService,
         onMessage: @escaping @Sendable (Message, String) async -> Void) {
        self.store = store
        self.account = account
        self.attachments = attachments
        self.onMessage = onMessage
    }

    func start() {
        let url = ServiceConfig.serviceWebSocketURL.appendingPathComponent("v1/websocket/")
        Task {
            await socket.connect(url: url, credentials: account.credentials)
            pumpTask = Task { await pump() }
        }
    }

    func stop() {
        pumpTask?.cancel()
        Task { await socket.disconnect() }
    }

    private func pump() async {
        for await request in await socket.inboundRequests {
            // The server pushes incoming messages as PUT /api/v1/message.
            if request.verb == "PUT", request.path.hasPrefix("/api/v1/message") {
                await handleEnvelopeBody(request.body)
            }
            // Always acknowledge so the server advances the queue.
            await socket.acknowledge(requestId: request.id)
        }
    }

    private func handleEnvelopeBody(_ body: Data) async {
        guard let envelope = try? SignalEnvelope.decode(body) else { return }
        do {
            let plaintext = try await decrypt(envelope)
            guard let plaintext else { return }  // receipts and control messages
            let content = try SignalContent.decode(plaintext)
            guard let dataMessage = content.dataMessage else { return }
            await materialize(dataMessage, from: envelope)
        } catch {
            // A decryption failure for one message shouldn't tear down the socket;
            // a production client would request a session reset here.
            NSLog("SignalStrap: failed to decrypt envelope: \(error)")
        }
    }

    /// Runs the appropriate libsignal cipher for the envelope type. Returns the
    /// decrypted `Content` bytes, or nil for message types we don't surface.
    private func decrypt(_ envelope: SignalEnvelope) async throws -> Data? {
        let context = NullContext()
        let address = try ProtocolAddress(name: envelope.sourceServiceId,
                                          deviceId: envelope.sourceDevice)
        switch envelope.type {
        case .ciphertext:
            let message = try SignalMessage(bytes: envelope.content)
            let plaintext = try signalDecrypt(
                message: message, from: address,
                sessionStore: store, identityStore: store, context: context)
            return Data(plaintext)
        case .prekeyBundle:
            let message = try PreKeySignalMessage(bytes: envelope.content)
            let plaintext = try signalDecryptPreKey(
                message: message, from: address,
                sessionStore: store, identityStore: store,
                preKeyStore: store, signedPreKeyStore: store,
                kyberPreKeyStore: store, context: context)
            return Data(plaintext)
        case .receipt:
            return nil
        case .unidentifiedSender:
            // Sealed sender: unwrap to the inner message. Requires the account's
            // sender certificate; surfaced as unsupported until that's wired.
            return nil
        case .unknown:
            return nil
        }
    }

    /// Converts a decoded `DataMessage` into a stored `Message`, downloading any
    /// attachment first.
    private func materialize(_ dataMessage: SignalDataMessage, from envelope: SignalEnvelope) async {
        let sender = envelope.sourceServiceId
        let timestamp = Date(timeIntervalSince1970: TimeInterval(envelope.timestamp) / 1000)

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
