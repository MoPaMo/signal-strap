import Foundation

/// Signal attachments (images, voice notes) travel as opaque blobs on the CDN.
/// Each is AES-256-CBC encrypted with a random key + IV, authenticated with
/// HMAC-SHA256, and integrity-checked with a SHA-256 digest over the whole
/// encrypted file. The 64-byte per-attachment key (32 AES + 32 HMAC) is what
/// gets carried, encrypted, inside the message itself.
enum AttachmentCrypto {

    struct EncryptedAttachment {
        let ciphertext: Data   // iv || aes(ciphertext) || hmac — the CDN blob
        let key: Data          // 64-byte key material (goes in AttachmentPointer.key)
        let digest: Data       // SHA-256 of `ciphertext`
        let plaintextLength: Int
    }

    enum AttachmentError: Error {
        case badDigest
        case badMac
        case shortKey
    }

    static func encrypt(_ plaintext: Data) throws -> EncryptedAttachment {
        let combinedKey = CryptoPrimitives.randomBytes(64)
        let aesKey = combinedKey.prefix(32)
        let macKey = combinedKey.suffix(32)
        let iv = CryptoPrimitives.randomBytes(16)

        let encrypted = try CryptoPrimitives.aesCBCEncrypt(
            key: Data(aesKey), iv: iv, plaintext: plaintext)
        var blob = Data()
        blob.append(iv)
        blob.append(encrypted)
        let mac = CryptoPrimitives.hmacSHA256(key: Data(macKey), data: blob)
        blob.append(mac)

        let digest = CryptoPrimitives.sha256(blob)
        return EncryptedAttachment(ciphertext: blob, key: combinedKey,
                                   digest: digest, plaintextLength: plaintext.count)
    }

    /// Reverses `encrypt`, verifying both the digest and the trailing HMAC before
    /// returning plaintext.
    static func decrypt(ciphertext blob: Data, key combinedKey: Data,
                        digest: Data, plaintextLength: Int?) throws -> Data {
        guard combinedKey.count == 64 else { throw AttachmentError.shortKey }
        if !digest.isEmpty {
            let actual = CryptoPrimitives.sha256(blob)
            guard CryptoPrimitives.constantTimeEquals(actual, digest) else {
                throw AttachmentError.badDigest
            }
        }
        let aesKey = combinedKey.prefix(32)
        let macKey = combinedKey.suffix(32)

        guard blob.count > 16 + 32 else { throw AttachmentError.badMac }
        let macStart = blob.count - 32
        let mac = blob.suffix(32)
        let signed = blob.prefix(macStart)
        let expected = CryptoPrimitives.hmacSHA256(key: Data(macKey), data: Data(signed))
        guard CryptoPrimitives.constantTimeEquals(mac, expected) else {
            throw AttachmentError.badMac
        }

        let iv = signed.prefix(16)
        let ciphertextBytes = signed.dropFirst(16)
        let plaintext = try CryptoPrimitives.aesCBCDecrypt(
            key: Data(aesKey), iv: Data(iv), ciphertext: Data(ciphertextBytes))
        if let plaintextLength, plaintextLength <= plaintext.count {
            return plaintext.prefix(plaintextLength)
        }
        return plaintext
    }
}
