import Foundation
import LibSignalClient

/// A persistent implementation of the LibSignalClient store protocols. libsignal
/// owns the Double Ratchet / X3DH state machine; our job is to durably persist
/// the records it hands us (identities, sessions, prekeys) and give them back on
/// demand. Records are stored as base64 blobs inside keychain-backed dictionaries
/// so ratchet state survives app restarts — essential for a watch that receives
/// messages in the background.
///
/// Targets the LibSignalClient API as of the 0.60.x package pinned in project.yml.
final class SignalProtocolStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore,
                                 KyberPreKeyStore, SessionStore, SenderKeyStore, @unchecked Sendable {

    private let lock = NSRecursiveLock()

    // Backing key/value blobs, one namespace per record kind.
    private var identityKeyPairData: Data?
    private var registrationId: UInt32
    private var identities: [String: Data]      // address -> serialized IdentityKey
    private var sessions: [String: Data]         // address -> serialized SessionRecord
    private var preKeys: [UInt32: Data]
    private var signedPreKeys: [UInt32: Data]
    private var kyberPreKeys: [UInt32: Data]
    private var kyberPreKeysUsed: Set<UInt32>
    private var senderKeys: [String: Data]       // "addr|distributionId" -> SenderKeyRecord

    private enum Key {
        static let identityKeyPair = "protocol.identityKeyPair"
        static let registrationId = "protocol.registrationId"
        static let identities = "protocol.identities"
        static let sessions = "protocol.sessions"
        static let preKeys = "protocol.preKeys"
        static let signedPreKeys = "protocol.signedPreKeys"
        static let kyberPreKeys = "protocol.kyberPreKeys"
        static let kyberUsed = "protocol.kyberUsed"
        static let senderKeys = "protocol.senderKeys"
    }

    init() {
        identityKeyPairData = Keychain.data(for: Key.identityKeyPair)
        registrationId = Keychain.codable(UInt32.self, for: Key.registrationId) ?? 0
        identities = Self.loadStringMap(Key.identities)
        sessions = Self.loadStringMap(Key.sessions)
        preKeys = Self.loadUIntMap(Key.preKeys)
        signedPreKeys = Self.loadUIntMap(Key.signedPreKeys)
        kyberPreKeys = Self.loadUIntMap(Key.kyberPreKeys)
        kyberPreKeysUsed = Set(Keychain.codable([UInt32].self, for: Key.kyberUsed) ?? [])
        senderKeys = Self.loadStringMap(Key.senderKeys)
    }

    // MARK: Bootstrap (called once during linking)

    /// Installs the account identity received from the primary device and a fresh
    /// registration id for this linked device.
    func installIdentity(_ identityKeyPair: IdentityKeyPair, registrationId: UInt32) {
        lock.lock(); defer { lock.unlock() }
        let data = Data(identityKeyPair.serialize())
        identityKeyPairData = data
        self.registrationId = registrationId
        Keychain.set(data, for: Key.identityKeyPair)
        Keychain.setCodable(registrationId, for: Key.registrationId)
    }

    var isBootstrapped: Bool { identityKeyPairData != nil }

    // MARK: IdentityKeyStore

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair {
        lock.lock(); defer { lock.unlock() }
        guard let data = identityKeyPairData else { throw SignalError.invalidState("no identity key pair") }
        return try IdentityKeyPair(bytes: data)
    }

    func localRegistrationId(context: StoreContext) throws -> UInt32 {
        registrationId
    }

    func saveIdentity(_ identity: IdentityKey, for address: ProtocolAddress,
                      context: StoreContext) throws -> IdentityChange {
        lock.lock(); defer { lock.unlock() }
        let key = address.stringKey
        let serialized = Data(identity.publicKey.serialize())
        let previous = identities[key]
        identities[key] = serialized
        Self.persistStringMap(identities, Key.identities)
        if let previous, previous != serialized {
            return .replacedExisting
        }
        return .newOrUnchanged
    }

    func isTrustedIdentity(_ identity: IdentityKey, for address: ProtocolAddress,
                           direction: Direction, context: StoreContext) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        // Trust-on-first-use: unknown identities are trusted; a known identity is
        // trusted only if it matches what we stored. A production client would
        // surface a safety-number-change warning here instead of silently trusting.
        guard let stored = identities[address.stringKey] else { return true }
        return stored == Data(identity.publicKey.serialize())
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        lock.lock(); defer { lock.unlock() }
        guard let data = identities[address.stringKey] else { return nil }
        return try IdentityKey(bytes: data)
    }

    // MARK: SessionStore

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        lock.lock(); defer { lock.unlock() }
        guard let data = sessions[address.stringKey] else { return nil }
        return try SessionRecord(bytes: data)
    }

    func loadExistingSessions(for addresses: [ProtocolAddress],
                              context: StoreContext) throws -> [SessionRecord] {
        try addresses.map { address in
            guard let record = try loadSession(for: address, context: context) else {
                throw SignalError.sessionNotFound("\(address)")
            }
            return record
        }
    }

    func storeSession(_ record: SessionRecord, for address: ProtocolAddress,
                      context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        sessions[address.stringKey] = Data(record.serialize())
        Self.persistStringMap(sessions, Key.sessions)
    }

    // MARK: PreKeyStore

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        lock.lock(); defer { lock.unlock() }
        guard let data = preKeys[id] else { throw SignalError.invalidKeyIdentifier("prekey \(id)") }
        return try PreKeyRecord(bytes: data)
    }

    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        preKeys[id] = Data(record.serialize())
        Self.persistUIntMap(preKeys, Key.preKeys)
    }

    func removePreKey(id: UInt32, context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        preKeys[id] = nil
        Self.persistUIntMap(preKeys, Key.preKeys)
    }

    // MARK: SignedPreKeyStore

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> SignedPreKeyRecord {
        lock.lock(); defer { lock.unlock() }
        guard let data = signedPreKeys[id] else { throw SignalError.invalidKeyIdentifier("signed prekey \(id)") }
        return try SignedPreKeyRecord(bytes: data)
    }

    func storeSignedPreKey(_ record: SignedPreKeyRecord, id: UInt32, context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        signedPreKeys[id] = Data(record.serialize())
        Self.persistUIntMap(signedPreKeys, Key.signedPreKeys)
    }

    // MARK: KyberPreKeyStore

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        lock.lock(); defer { lock.unlock() }
        guard let data = kyberPreKeys[id] else { throw SignalError.invalidKeyIdentifier("kyber prekey \(id)") }
        return try KyberPreKeyRecord(bytes: data)
    }

    func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        kyberPreKeys[id] = Data(record.serialize())
        Self.persistUIntMap(kyberPreKeys, Key.kyberPreKeys)
    }

    func markKyberPreKeyUsed(id: UInt32, signedPreKeyId: UInt32, baseKey: PublicKey,
                             context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        // One-time Kyber prekeys are single-use; a last-resort key is reused. We
        // record the id as consumed (last-resort reuse is handled server-side).
        kyberPreKeysUsed.insert(id)
        Keychain.setCodable(Array(kyberPreKeysUsed), for: Key.kyberUsed)
    }

    // MARK: SenderKeyStore

    func storeSenderKey(from sender: ProtocolAddress, distributionId: UUID,
                        record: SenderKeyRecord, context: StoreContext) throws {
        lock.lock(); defer { lock.unlock() }
        senderKeys[senderKeyKey(sender, distributionId)] = Data(record.serialize())
        Self.persistStringMap(senderKeys, Key.senderKeys)
    }

    func loadSenderKey(from sender: ProtocolAddress, distributionId: UUID,
                       context: StoreContext) throws -> SenderKeyRecord? {
        lock.lock(); defer { lock.unlock() }
        guard let data = senderKeys[senderKeyKey(sender, distributionId)] else { return nil }
        return try SenderKeyRecord(bytes: data)
    }

    private func senderKeyKey(_ address: ProtocolAddress, _ distributionId: UUID) -> String {
        "\(address.stringKey)|\(distributionId.uuidString)"
    }

    // MARK: Persistence helpers

    private static func loadStringMap(_ key: String) -> [String: Data] {
        (Keychain.codable([String: String].self, for: key) ?? [:])
            .compactMapValues { Data(base64Encoded: $0) }
    }

    private static func persistStringMap(_ map: [String: Data], _ key: String) {
        Keychain.setCodable(map.mapValues { $0.base64EncodedString() }, for: key)
    }

    private static func loadUIntMap(_ key: String) -> [UInt32: Data] {
        var out: [UInt32: Data] = [:]
        for (k, v) in Keychain.codable([String: String].self, for: key) ?? [:] {
            if let id = UInt32(k), let data = Data(base64Encoded: v) { out[id] = data }
        }
        return out
    }

    private static func persistUIntMap(_ map: [UInt32: Data], _ key: String) {
        var out: [String: String] = [:]
        for (k, v) in map { out[String(k)] = v.base64EncodedString() }
        Keychain.setCodable(out, for: key)
    }

    /// Wipes all protocol state — used when the user unlinks the watch.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        identityKeyPairData = nil; registrationId = 0
        identities = [:]; sessions = [:]; preKeys = [:]
        signedPreKeys = [:]; kyberPreKeys = [:]; kyberPreKeysUsed = []; senderKeys = [:]
        for key in [Key.identityKeyPair, Key.registrationId, Key.identities, Key.sessions,
                    Key.preKeys, Key.signedPreKeys, Key.kyberPreKeys, Key.kyberUsed, Key.senderKeys] {
            Keychain.remove(for: key)
        }
    }
}

private extension ProtocolAddress {
    var stringKey: String { "\(name).\(deviceId)" }
}
