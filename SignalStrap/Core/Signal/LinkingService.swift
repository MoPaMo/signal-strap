import Foundation
import LibSignalClient

/// Drives the "link a new device" flow that provisions this watch as a companion
/// of an existing Signal account.
///
/// Sequence (matching Signal's linking protocol):
///  1. Open the provisioning websocket (`/v1/websocket/provisioning/`).
///  2. The server sends a `PUT /v1/address` request carrying a provisioning
///     **UUID** that identifies this pending link.
///  3. Build a `sgnl://linkdevice?uuid=<uuid>&pub_key=<our ephemeral pubkey>`
///     URL and render it as a QR code on the watch.
///  4. The user scans it with their phone's Signal app (Settings → Linked
///     Devices → Link New Device).
///  5. The phone encrypts a `ProvisionEnvelope` to our ephemeral public key and
///     the server delivers it as a `PUT /v1/message` request on the socket.
///  6. Decrypt it, adopt the account identity, then register this device via
///     `PUT /v1/devices/link` with a fresh set of prekeys.
actor LinkingService {
    private let rest: RestClient
    private let store: SignalProtocolStore
    private let cipher = ProvisioningCipher()

    init(rest: RestClient, store: SignalProtocolStore) {
        self.rest = rest
        self.store = store
    }

    enum LinkingError: Error {
        case noProvisioningUUID
        case timedOut
        case registrationFailed(String)
    }

    struct Progress {
        /// The `sgnl://linkdevice?...` URL to encode into the QR code.
        let qrCodeURL: String
    }

    /// Runs the full flow. `onQRReady` fires as soon as the QR URL is available so
    /// the UI can display it; the returned `Account` is the completed link.
    func link(onQRReady: @Sendable (String) -> Void) async throws -> Account {
        let socket = SignalWebSocket()
        defer { Task { await socket.disconnect() } }

        let provisioningURL = ServiceConfig.serviceWebSocketURL
            .appendingPathComponent("v1/websocket/provisioning/")
        await socket.connect(url: provisioningURL, credentials: nil)

        var provisioningUUID: String?
        var envelope: ProvisionEnvelope?

        // The provisioning socket delivers exactly two server requests: the
        // address (with our UUID) and then the encrypted provisioning message.
        for await request in await socket.inboundRequests {
            await socket.acknowledge(requestId: request.id)

            if request.path.contains("/v1/address") {
                provisioningUUID = try Self.parseProvisioningUUID(request.body)
                guard let uuid = provisioningUUID else { throw LinkingError.noProvisioningUUID }
                let pubKey = cipher.publicKeyData.base64EncodedURLSafe
                let qr = "sgnl://linkdevice?uuid=\(uuid.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? uuid)&pub_key=\(pubKey)"
                onQRReady(qr)
            } else if request.path.contains("/v1/message") {
                envelope = try ProvisionEnvelope.decode(request.body)
                break
            }
        }

        guard let envelope else { throw LinkingError.timedOut }
        let message = try cipher.decrypt(envelope)
        return try await completeRegistration(with: message)
    }

    /// Adopts the identity from the provisioning message and registers this device.
    private func completeRegistration(with message: ProvisionMessage) async throws -> Account {
        // Reconstruct the account identity key pair from the primary's keys.
        let identityKeyPair = try IdentityKeyPair(
            publicKey: try PublicKey(message.aciIdentityKeyPublic),
            privateKey: try PrivateKey(message.aciIdentityKeyPrivate))

        let registrationId = UInt32.random(in: 1 ..< 16380)
        store.installIdentity(identityKeyPair, registrationId: registrationId)

        // Generate our device credentials and prekeys.
        let password = CryptoPrimitives.randomBytes(16).base64EncodedString()
        let prekeys = try await PreKeyManager(store: store).generateInitialBundle()

        // Register with the server. The response assigns our device id.
        let body = LinkDeviceRequest(
            verificationCode: message.provisioningCode,
            accountAttributes: .init(registrationId: registrationId,
                                     name: ServiceConfig.deviceName),
            aciSignedPreKey: prekeys.aciSignedPreKey,
            aciPqLastResortPreKey: prekeys.aciKyberPreKey)
        let payload = try JSONEncoder().encode(body)

        let credentials = RestClient.Credentials(
            username: "\(message.aci).1", password: password)
        let response: RestClient.HTTPResponse
        do {
            response = try await rest.request(
                method: "PUT", path: "v1/devices/link", body: payload,
                credentials: credentials)
        } catch {
            throw LinkingError.registrationFailed("\(error)")
        }

        let linkResponse = try JSONDecoder().decode(LinkDeviceResponse.self, from: response.body)

        let account = Account(
            aci: message.aci, pni: message.pni, number: message.number,
            deviceId: linkResponse.deviceId, password: password,
            profileKey: message.profileKey)
        account.save()

        // Upload the rest of the one-time prekeys now that we have a device id.
        try? await PreKeyManager(store: store).uploadOneTimePreKeys(
            prekeys, account: account, rest: rest)

        return account
    }

    /// The provisioning UUID arrives as a protobuf `ProvisioningUuid { string uuid = 1; }`.
    private static func parseProvisioningUUID(_ body: Data) throws -> String {
        var reader = ProtoReader(body)
        while !reader.isAtEnd {
            let field = try reader.readTag()
            if field.number == 1, field.wireType == .lengthDelimited {
                return try reader.readString()
            }
            try reader.skip(field.wireType)
        }
        throw LinkingError.noProvisioningUUID
    }
}

// MARK: - Wire models for device registration

private struct LinkDeviceRequest: Encodable {
    let verificationCode: String
    let accountAttributes: AccountAttributes
    let aciSignedPreKey: SignedPreKeyJSON
    let aciPqLastResortPreKey: KyberPreKeyJSON

    struct AccountAttributes: Encodable {
        let fetchesMessages = true
        let registrationId: UInt32
        let name: String
        let capabilities = Capabilities()
        struct Capabilities: Encodable {}
    }
}

private struct LinkDeviceResponse: Decodable {
    let deviceId: UInt32
}

private extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?")
        return set
    }()
}

extension Data {
    /// Base64 URL-safe encoding used in the linking QR payload.
    var base64EncodedURLSafe: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
