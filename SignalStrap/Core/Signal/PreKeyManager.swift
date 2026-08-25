import Foundation
import LibSignalClient

/// JSON shapes the server expects for prekey upload/registration. Keys are
/// base64-encoded serialized public keys / signatures.
struct SignedPreKeyJSON: Codable {
    let keyId: UInt32
    let publicKey: String
    let signature: String
}

struct KyberPreKeyJSON: Codable {
    let keyId: UInt32
    let publicKey: String
    let signature: String
}

struct OneTimePreKeyJSON: Codable {
    let keyId: UInt32
    let publicKey: String
}

/// Generates and uploads the X3DH prekey material this device publishes so others
/// can start sessions with it. Uses libsignal to create records and persists them
/// in the protocol store; the public halves are what get uploaded.
struct PreKeyManager {
    let store: SignalProtocolStore

    struct GeneratedBundle {
        let aciSignedPreKey: SignedPreKeyJSON
        let aciKyberPreKey: KyberPreKeyJSON
        let oneTimePreKeys: [OneTimePreKeyJSON]
        let oneTimeKyberPreKeys: [KyberPreKeyJSON]
    }

    private static let oneTimePreKeyCount = 100

    func generateInitialBundle() async throws -> GeneratedBundle {
        let context = NullContext()
        let identityKeyPair = try store.identityKeyPair(context: context)

        // Signed prekey (Curve25519), signed by the identity key.
        let signedId = UInt32.random(in: 1 ..< 0xFFFFFF)
        let signedKeyPair = PrivateKey.generate()
        let signedSignature = identityKeyPair.privateKey.generateSignature(
            message: signedKeyPair.publicKey.serialize())
        let signedRecord = try SignedPreKeyRecord(
            id: signedId,
            timestamp: 0,
            privateKey: signedKeyPair,
            signature: signedSignature)
        try store.storeSignedPreKey(signedRecord, id: signedId, context: context)

        // Last-resort Kyber prekey (post-quantum). libsignal generates the KEM
        // key pair; we sign its public key with the identity key ourselves.
        let kyberId = UInt32.random(in: 1 ..< 0xFFFFFF)
        let kyber = try makeKyberRecord(id: kyberId, identityKey: identityKeyPair.privateKey,
                                        context: context)

        // One-time Curve25519 prekeys.
        var oneTime: [OneTimePreKeyJSON] = []
        for _ in 0 ..< Self.oneTimePreKeyCount {
            let id = UInt32.random(in: 1 ..< 0xFFFFFF)
            let keyPair = PrivateKey.generate()
            let record = try PreKeyRecord(id: id, publicKey: keyPair.publicKey, privateKey: keyPair)
            try store.storePreKey(record, id: id, context: context)
            oneTime.append(OneTimePreKeyJSON(
                keyId: id, publicKey: Data(keyPair.publicKey.serialize()).base64EncodedString()))
        }

        // One-time Kyber prekeys.
        var oneTimeKyber: [KyberPreKeyJSON] = []
        for _ in 0 ..< Self.oneTimePreKeyCount {
            let id = UInt32.random(in: 1 ..< 0xFFFFFF)
            let kyberOneTime = try makeKyberRecord(id: id, identityKey: identityKeyPair.privateKey,
                                                   context: context)
            oneTimeKyber.append(kyberOneTime.json)
        }

        return GeneratedBundle(
            aciSignedPreKey: SignedPreKeyJSON(
                keyId: signedId,
                publicKey: Data(signedKeyPair.publicKey.serialize()).base64EncodedString(),
                signature: Data(signedSignature).base64EncodedString()),
            aciKyberPreKey: kyber.json,
            oneTimePreKeys: oneTime,
            oneTimeKyberPreKeys: oneTimeKyber)
    }

    /// Builds a Kyber prekey record signed by the identity key, persists it, and
    /// returns the record alongside its upload JSON.
    private func makeKyberRecord(id: UInt32, identityKey: PrivateKey,
                                 context: StoreContext) throws -> (record: KyberPreKeyRecord, json: KyberPreKeyJSON) {
        let keyPair = KEMKeyPair.generate()
        let signature = identityKey.generateSignature(message: keyPair.publicKey.serialize())
        let record = try KyberPreKeyRecord(id: id, timestamp: 0, keyPair: keyPair, signature: signature)
        try store.storeKyberPreKey(record, id: id, context: context)
        let json = KyberPreKeyJSON(
            keyId: id,
            publicKey: Data(keyPair.publicKey.serialize()).base64EncodedString(),
            signature: Data(signature).base64EncodedString())
        return (record, json)
    }

    /// Uploads the one-time prekeys to `PUT /v2/keys` for the ACI identity.
    func uploadOneTimePreKeys(_ bundle: GeneratedBundle, account: Account,
                              rest: RestClient) async throws {
        struct Payload: Encodable {
            let preKeys: [OneTimePreKeyJSON]
            let pqPreKeys: [KyberPreKeyJSON]
            let signedPreKey: SignedPreKeyJSON
            let pqLastResortPreKey: KyberPreKeyJSON
        }
        let payload = Payload(
            preKeys: bundle.oneTimePreKeys,
            pqPreKeys: bundle.oneTimeKyberPreKeys,
            signedPreKey: bundle.aciSignedPreKey,
            pqLastResortPreKey: bundle.aciKyberPreKey)
        let body = try JSONEncoder().encode(payload)
        _ = try await rest.request(
            method: "PUT", path: "v2/keys?identity=aci", body: body,
            credentials: account.credentials)
    }
}

/// A no-op `StoreContext`. libsignal uses the context to thread a transaction
/// through store calls; our keychain-backed store persists eagerly, so an empty
/// context is sufficient.
struct NullContext: StoreContext {}
