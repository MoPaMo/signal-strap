import Foundation

/// Uploads and downloads attachment blobs on Signal's CDN. Outgoing media is
/// encrypted (see `AttachmentCrypto`) before upload; incoming media is fetched
/// then decrypted and written to the local media cache.
actor AttachmentService {
    private let rest: RestClient
    private let session: URLSession

    init(rest: RestClient, session: URLSession = .shared) {
        self.rest = rest
        self.session = session
    }

    // MARK: Upload

    /// Encrypts `plaintext`, obtains a CDN upload slot, uploads, and returns the
    /// `AttachmentPointer` to embed in the outgoing message.
    func upload(plaintext: Data, contentType: String, account: Account,
                isVoiceMessage: Bool, fileName: String) async throws -> AttachmentPointer {
        let encrypted = try AttachmentCrypto.encrypt(plaintext)

        // Request an upload form. Signal's CDN3 (TUS-based) returns the key and a
        // signed upload location; CDN2 returns a pre-signed form.
        let formResponse = try await rest.request(
            method: "GET", path: "v4/attachments/form/upload",
            credentials: account.credentials)
        let form = try JSONDecoder().decode(UploadForm.self, from: formResponse.body)

        try await uploadBlob(encrypted.ciphertext, using: form)

        return AttachmentPointer(
            cdnId: form.cdnId ?? 0,
            cdnKey: form.key,
            contentType: contentType,
            key: encrypted.key,
            size: UInt32(encrypted.plaintextLength),
            digest: encrypted.digest,
            fileName: fileName,
            cdnNumber: form.cdn,
            uploadTimestamp: 0,
            flags: isVoiceMessage ? AttachmentPointer.voiceMessageFlag : 0)
    }

    private func uploadBlob(_ blob: Data, using form: UploadForm) async throws {
        var request = URLRequest(url: URL(string: form.signedUploadLocation)!)
        request.httpMethod = "PUT"
        for (key, value) in form.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = blob
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw AttachmentError.uploadFailed
        }
    }

    // MARK: Download

    /// Downloads an attachment blob, verifies + decrypts it, and caches the
    /// plaintext. Returns the local cache filename.
    func download(_ pointer: AttachmentPointer) async throws -> String {
        let cdnBase = ServiceConfig.cdnURL(for: pointer.cdnNumber)
        let path: String
        if !pointer.cdnKey.isEmpty {
            path = "attachments/\(pointer.cdnKey)"
        } else {
            path = "attachments/\(pointer.cdnId)"
        }
        let url = cdnBase.appendingPathComponent(path)

        var request = URLRequest(url: url)
        request.setValue(ServiceConfig.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw AttachmentError.downloadFailed
        }

        let plaintext = try AttachmentCrypto.decrypt(
            ciphertext: data, key: pointer.key, digest: pointer.digest,
            plaintextLength: Int(pointer.size))

        return try MediaCache.store(plaintext, fileExtension: pointer.fileExtension)
    }

    enum AttachmentError: Error { case uploadFailed, downloadFailed }
}

/// CDN upload slot returned by `GET /v4/attachments/form/upload`.
private struct UploadForm: Decodable {
    let cdn: UInt32
    let key: String
    let signedUploadLocation: String
    let headers: [String: String]
    /// CDN2 style numeric id (absent on CDN3).
    let cdnId: UInt64?
}

private extension AttachmentPointer {
    var fileExtension: String {
        switch contentType {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "audio/aac", "audio/mp4", "audio/m4a": return "m4a"
        case "audio/mpeg": return "mp3"
        default:
            if isVoiceMessage { return "m4a" }
            return contentType.split(separator: "/").last.map(String.init) ?? "bin"
        }
    }
}
