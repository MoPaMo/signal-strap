import Foundation
import LibSignalClient

/// Decrypts the `ProvisionEnvelope` a primary device sends when linking this
/// watch as a companion.
///
/// The flow mirrors Signal's `ProvisioningCipher`:
///  1. This device generates an ephemeral Curve25519 key pair and shows the
///     public key inside the linking QR code.
///  2. The primary device performs ECDH against that public key, expands the
///     shared secret with HKDF into a 32-byte AES key + 32-byte HMAC key, then
///     AES-CBC-encrypts the `ProvisionMessage` and appends an HMAC-SHA256.
///  3. Here we reverse it: verify the version byte + MAC, then decrypt.
struct ProvisioningCipher {
    /// Our ephemeral key pair. The public half is published in the QR code; the
    /// private half decrypts what comes back.
    let ourKeyPair: IdentityKeyPair

    private static let info = Data("TextSecure Provisioning Message".utf8)
    private static let version: UInt8 = 0x01

    init() {
        self.ourKeyPair = IdentityKeyPair.generate()
    }

    /// The raw public key bytes to embed in the linking QR code.
    var publicKeyData: Data {
        Data(ourKeyPair.publicKey.serialize())
    }

    func decrypt(_ envelope: ProvisionEnvelope) throws -> ProvisionMessage {
        let theirPublicKey = try PublicKey(envelope.publicKey)
        let sharedSecret = ourKeyPair.privateKey.keyAgreement(with: theirPublicKey)

        let derived = CryptoPrimitives.hkdf(
            inputKeyMaterial: Data(sharedSecret),
            salt: Data(count: 32),
            info: Self.info,
            outputLength: 64)
        let aesKey = derived.prefix(32)
        let macKey = derived.suffix(32)

        let body = envelope.body
        guard body.count > 1 + 16 + 32 else { throw ProvisioningError.malformed }
        guard body.first == Self.version else { throw ProvisioningError.badVersion }

        let macIndex = body.count - 32
        let mac = body.suffix(32)
        let signed = body.prefix(macIndex)          // version || iv || ciphertext
        let expectedMac = CryptoPrimitives.hmacSHA256(key: Data(macKey), data: Data(signed))
        guard CryptoPrimitives.constantTimeEquals(mac, expectedMac) else {
            throw ProvisioningError.badMac
        }

        let ivStart = body.index(body.startIndex, offsetBy: 1)
        let iv = body[ivStart ..< body.index(ivStart, offsetBy: 16)]
        let ciphertext = body[body.index(ivStart, offsetBy: 16) ..< body.index(body.startIndex, offsetBy: macIndex)]

        let plaintext = try CryptoPrimitives.aesCBCDecrypt(
            key: Data(aesKey), iv: Data(iv), ciphertext: Data(ciphertext))
        return try ProvisionMessage.decode(plaintext)
    }

    enum ProvisioningError: Error {
        case malformed
        case badVersion
        case badMac
    }
}
