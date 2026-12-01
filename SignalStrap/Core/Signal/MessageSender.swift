import Foundation
import LibSignalClient

/// Encrypts and delivers outgoing messages. For each recipient device it ensures
/// a libsignal session exists (fetching and processing a prekey bundle if not),
/// encrypts the serialized `Content`, and posts the ciphertext bundle to
/// `PUT /v1/messages/{destination}`.
actor MessageSender {
    private let rest: RestClient
    private let store: SignalProtocolStore
    private let account: Account

    init(rest: RestClient, store: SignalProtocolStore, account: Account) {
        self.rest = rest
        self.store = store
        self.account = account
    }

    enum SendError: Error { case noSession, encryptionFailed, mismatchedDevices }

    /// Sends a `DataMessage` to `recipientAci`. Returns the timestamp used, which
    /// doubles as the message's server-side identifier.
    func send(dataMessage: SignalDataMessage, to recipientAci: String) async throws -> UInt64 {
        let timestamp = dataMessage.timestamp == 0
            ? UInt64(Date().timeIntervalSince1970 * 1000)
            : dataMessage.timestamp
        var message = dataMessage
        message.timestamp = timestamp

        // Wrap the DataMessage in a Content envelope.
        var content = ProtoWriter()
        content.appendBytes(field: 1, value: message.encoded())
        let plaintext = content.data

        let deviceMessages = try await encryptForAllDevices(
            plaintext: plaintext, recipientAci: recipientAci, timestamp: timestamp)

        let payload = OutgoingMessageList(
            destination: recipientAci, timestamp: timestamp,
            online: false, urgent: true, messages: deviceMessages)
        let body = try JSONEncoder().encode(payload)

        _ = try await rest.request(
            method: "PUT", path: "v1/messages/\(recipientAci)", body: body,
            credentials: account.credentials)
        return timestamp
    }

    /// Encrypts `plaintext` for every device of the recipient we have (or can
    /// establish) a session with.
    private func encryptForAllDevices(plaintext: Data, recipientAci: String,
                                      timestamp: UInt64) async throws -> [OutgoingMessage] {
        let context = NullContext()
        let deviceIds = try await ensureSessions(recipientAci: recipientAci)

        let localAddress = try ProtocolAddress(name: account.aci, deviceId: account.deviceId)
        var out: [OutgoingMessage] = []
        for deviceId in deviceIds {
            let address = try ProtocolAddress(name: recipientAci, deviceId: deviceId)
            let ciphertext = try signalEncrypt(
                message: plaintext, for: address, localAddress: localAddress,
                sessionStore: store, identityStore: store, context: context)

            let (type, body) = Self.wireType(for: ciphertext)
            out.append(OutgoingMessage(
                type: type,
                destinationDeviceId: deviceId,
                destinationRegistrationId: try registrationId(for: address, context: context),
                content: body.base64EncodedString()))
        }
        return out
    }

    /// Ensures we have sessions for all of the recipient's devices, fetching prekey
    /// bundles for any we don't. Returns the list of device ids.
    private func ensureSessions(recipientAci: String) async throws -> [UInt32] {
        let context = NullContext()
        // Ask the server for the recipient's devices + prekeys.
        let response = try await rest.request(
            method: "GET", path: "v2/keys/\(recipientAci)/*",
            credentials: account.credentials)
        let keyResponse = try JSONDecoder().decode(PreKeyResponse.self, from: response.body)

        let localAddress = try ProtocolAddress(name: account.aci, deviceId: account.deviceId)
        var deviceIds: [UInt32] = []
        for device in keyResponse.devices {
            deviceIds.append(device.deviceId)
            let address = try ProtocolAddress(name: recipientAci, deviceId: device.deviceId)
            if try store.loadSession(for: address, context: context) == nil {
                let bundle = try device.toBundle(identityKey: keyResponse.identityKey,
                                                 registrationId: device.registrationId)
                try processPreKeyBundle(
                    bundle, for: address, ourAddress: localAddress,
                    sessionStore: store, identityStore: store, context: context)
            }
        }
        if deviceIds.isEmpty { throw SendError.noSession }
        return deviceIds
    }

    private func registrationId(for address: ProtocolAddress, context: StoreContext) throws -> UInt32 {
        guard let session = try store.loadSession(for: address, context: context) else { return 0 }
        return (try? session.remoteRegistrationId()) ?? 0
    }

    private static func wireType(for ciphertext: CiphertextMessage) -> (Int, Data) {
        // Envelope type numbers the server expects.
        let serialized = Data(ciphertext.serialize())
        switch ciphertext.messageType {
        case .preKey:  return (3, serialized)   // PREKEY_BUNDLE
        case .whisper: return (1, serialized)   // CIPHERTEXT
        default:       return (1, serialized)
        }
    }
}

// MARK: - Wire models

private struct OutgoingMessageList: Encodable {
    let destination: String
    let timestamp: UInt64
    let online: Bool
    let urgent: Bool
    let messages: [OutgoingMessage]
}

private struct OutgoingMessage: Encodable {
    let type: Int
    let destinationDeviceId: UInt32
    let destinationRegistrationId: UInt32
    let content: String
}

/// Response shape from `GET /v2/keys/{aci}/*`.
private struct PreKeyResponse: Decodable {
    let identityKey: String
    let devices: [Device]

    struct Device: Decodable {
        let deviceId: UInt32
        let registrationId: UInt32
        let signedPreKey: SignedPreKeyElement
        let preKey: PreKeyElement?
        let pqPreKey: SignedPreKeyElement?

        struct PreKeyElement: Decodable { let keyId: UInt32; let publicKey: String }
        struct SignedPreKeyElement: Decodable {
            let keyId: UInt32; let publicKey: String; let signature: String
        }

        func toBundle(identityKey: String, registrationId: UInt32) throws -> PreKeyBundle {
            let identity = try IdentityKey(bytes: Data(base64Encoded: identityKey) ?? Data())
            let signedPub = try PublicKey(Data(base64Encoded: signedPreKey.publicKey) ?? Data())
            let signedSig = Data(base64Encoded: signedPreKey.signature) ?? Data()

            guard let pq = pqPreKey else {
                throw MessageSender.SendError.noSession
            }
            let kyberPub = try KEMPublicKey(Data(base64Encoded: pq.publicKey) ?? Data())
            let kyberSig = Data(base64Encoded: pq.signature) ?? Data()

            // PreKeyBundle has two initializers: one that includes a one-time
            // prekey and one that omits it. The server may return no one-time
            // prekey (they get exhausted), so branch accordingly.
            if let preKey {
                let preKeyPub = try PublicKey(Data(base64Encoded: preKey.publicKey) ?? Data())
                return try PreKeyBundle(
                    registrationId: registrationId,
                    deviceId: deviceId,
                    prekeyId: preKey.keyId,
                    prekey: preKeyPub,
                    signedPrekeyId: signedPreKey.keyId,
                    signedPrekey: signedPub,
                    signedPrekeySignature: signedSig,
                    identity: identity,
                    kyberPrekeyId: pq.keyId,
                    kyberPrekey: kyberPub,
                    kyberPrekeySignature: kyberSig)
            } else {
                return try PreKeyBundle(
                    registrationId: registrationId,
                    deviceId: deviceId,
                    signedPrekeyId: signedPreKey.keyId,
                    signedPrekey: signedPub,
                    signedPrekeySignature: signedSig,
                    identity: identity,
                    kyberPrekeyId: pq.keyId,
                    kyberPrekey: kyberPub,
                    kyberPrekeySignature: kyberSig)
            }
        }
    }
}
