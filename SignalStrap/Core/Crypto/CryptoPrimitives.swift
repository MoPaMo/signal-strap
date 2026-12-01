import Foundation
import CryptoKit
import CommonCrypto

/// Shared symmetric-crypto helpers used by provisioning and the attachment
/// pipeline. Signal encrypts these payloads with AES-256-CBC and authenticates
/// them with HMAC-SHA256 over a key expanded via HKDF — none of which CryptoKit
/// exposes for CBC directly, so AES-CBC is implemented on top of CommonCrypto.
enum CryptoPrimitives {

    enum CryptoError: Error {
        case badMac
        case badPadding
        case encryptionFailed
        case invalidKeyLength
    }

    // MARK: HKDF

    /// HKDF-SHA256 expansion. Signal's provisioning uses a zero-filled salt and a
    /// fixed info string.
    static func hkdf(inputKeyMaterial ikm: Data, salt: Data, info: Data, outputLength: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt,
            info: info,
            outputByteCount: outputLength)
        return key.withUnsafeBytes { Data($0) }
    }

    // MARK: HMAC

    static func hmacSHA256(key: Data, data: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(mac)
    }

    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0 ..< a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    // MARK: SHA-256

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    // MARK: AES-256-CBC (PKCS#7)

    static func aesCBCEncrypt(key: Data, iv: Data, plaintext: Data) throws -> Data {
        try aesCBC(operation: kCCEncrypt, key: key, iv: iv, input: plaintext)
    }

    static func aesCBCDecrypt(key: Data, iv: Data, ciphertext: Data) throws -> Data {
        try aesCBC(operation: kCCDecrypt, key: key, iv: iv, input: ciphertext)
    }

    private static func aesCBC(operation: Int, key: Data, iv: Data, input: Data) throws -> Data {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128 else {
            throw CryptoError.invalidKeyLength
        }
        var outputLength = 0
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let status = output.withUnsafeMutableBytes { outputPtr in
            input.withUnsafeBytes { inputPtr in
                iv.withUnsafeBytes { ivPtr in
                    key.withUnsafeBytes { keyPtr in
                        CCCrypt(
                            CCOperation(operation),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            inputPtr.baseAddress, inputPtr.count,
                            outputPtr.baseAddress, outputPtr.count,
                            &outputLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw CryptoError.encryptionFailed }
        output.removeSubrange(outputLength ..< output.count)
        return output
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
}
