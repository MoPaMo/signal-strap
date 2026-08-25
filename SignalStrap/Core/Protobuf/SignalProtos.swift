import Foundation

/// Hand-written encoders/decoders for the subset of Signal's protobuf messages
/// the companion client exchanges. Field numbers mirror the upstream
/// `Provisioning.proto` and `SignalService.proto` definitions so the bytes are
/// wire-compatible with the real service and the primary device.

// MARK: - Provisioning

/// `ProvisionEnvelope` — the outer, publicly-visible container relayed by the
/// server from the primary device to this (new) linked device.
struct ProvisionEnvelope {
    var publicKey: Data   // field 1: primary device's ephemeral public key
    var body: Data        // field 2: AES-CBC ciphertext (+ HMAC) of ProvisionMessage

    static func decode(_ data: Data) throws -> ProvisionEnvelope {
        var reader = ProtoReader(data)
        var publicKey = Data()
        var body = Data()
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch (field.number, field.wireType) {
            case (1, .lengthDelimited): publicKey = try reader.readBytes()
            case (2, .lengthDelimited): body = try reader.readBytes()
            default: try reader.skip(field.wireType)
            }
        }
        return ProvisionEnvelope(publicKey: publicKey, body: body)
    }
}

/// `ProvisionMessage` — the decrypted payload carrying the account identity this
/// linked device adopts.
struct ProvisionMessage {
    var aciIdentityKeyPublic: Data
    var aciIdentityKeyPrivate: Data
    var pniIdentityKeyPublic: Data
    var pniIdentityKeyPrivate: Data
    var number: String
    var aci: String
    var pni: String
    var provisioningCode: String
    var profileKey: Data
    var readReceipts: Bool
    var masterKey: Data

    static func decode(_ data: Data) throws -> ProvisionMessage {
        var reader = ProtoReader(data)
        var msg = ProvisionMessage(
            aciIdentityKeyPublic: Data(), aciIdentityKeyPrivate: Data(),
            pniIdentityKeyPublic: Data(), pniIdentityKeyPrivate: Data(),
            number: "", aci: "", pni: "", provisioningCode: "",
            profileKey: Data(), readReceipts: false, masterKey: Data())
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: msg.aciIdentityKeyPublic = try reader.readBytes()
            case 2: msg.aciIdentityKeyPrivate = try reader.readBytes()
            case 11: msg.pniIdentityKeyPublic = try reader.readBytes()
            case 12: msg.pniIdentityKeyPrivate = try reader.readBytes()
            case 4: msg.number = try reader.readString()
            case 8: msg.aci = try reader.readString()
            case 10: msg.pni = try reader.readString()
            case 5: msg.provisioningCode = try reader.readString()
            case 6: msg.profileKey = try reader.readBytes()
            case 7: msg.readReceipts = try reader.readVarint() != 0
            case 9: msg.masterKey = try reader.readBytes()
            default: try reader.skip(field.wireType)
            }
        }
        return msg
    }
}

// MARK: - Websocket framing

/// `WebSocketMessage` — Signal multiplexes request/response RPCs over a single
/// websocket using this envelope (see `WebSocketResources.proto`).
struct WebSocketMessage {
    enum MessageType: Int { case unknown = 0, request = 1, response = 2 }

    var type: MessageType
    var request: Request?
    var response: Response?

    struct Request {
        var verb: String
        var path: String
        var body: Data
        var headers: [String]
        var id: UInt64

        func encoded() -> Data {
            var w = ProtoWriter()
            w.appendString(field: 1, value: verb)
            w.appendString(field: 2, value: path)
            if !body.isEmpty { w.appendBytes(field: 3, value: body) }
            for h in headers { w.appendString(field: 5, value: h) }
            w.appendVarint(field: 4, value: id)
            return w.data
        }
    }

    struct Response {
        var id: UInt64
        var status: Int
        var message: String
        var body: Data
        var headers: [String]
    }

    static func request(_ req: Request) -> WebSocketMessage {
        WebSocketMessage(type: .request, request: req, response: nil)
    }

    static func responseOK(id: UInt64) -> WebSocketMessage {
        WebSocketMessage(type: .response, request: nil,
                         response: Response(id: id, status: 200, message: "OK",
                                            body: Data(), headers: []))
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        w.appendVarint(field: 1, value: UInt64(type.rawValue))
        if let request {
            w.appendMessage(field: 2) { inner in
                inner.appendString(field: 1, value: request.verb)
                inner.appendString(field: 2, value: request.path)
                if !request.body.isEmpty { inner.appendBytes(field: 3, value: request.body) }
                for h in request.headers { inner.appendString(field: 5, value: h) }
                inner.appendVarint(field: 4, value: request.id)
            }
        }
        if let response {
            w.appendMessage(field: 3) { inner in
                inner.appendVarint(field: 1, value: response.id)
                inner.appendVarint(field: 2, value: UInt64(response.status))
                inner.appendString(field: 3, value: response.message)
                if !response.body.isEmpty { inner.appendBytes(field: 4, value: response.body) }
                for h in response.headers { inner.appendString(field: 5, value: h) }
            }
        }
        return w.data
    }

    static func decode(_ data: Data) throws -> WebSocketMessage {
        var reader = ProtoReader(data)
        var type = MessageType.unknown
        var request: Request?
        var response: Response?
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1:
                type = MessageType(rawValue: Int(try reader.readVarint())) ?? .unknown
            case 2:
                request = try decodeRequest(try reader.readBytes())
            case 3:
                response = try decodeResponse(try reader.readBytes())
            default:
                try reader.skip(field.wireType)
            }
        }
        return WebSocketMessage(type: type, request: request, response: response)
    }

    private static func decodeRequest(_ data: Data) throws -> Request {
        var reader = ProtoReader(data)
        var req = Request(verb: "", path: "", body: Data(), headers: [], id: 0)
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: req.verb = try reader.readString()
            case 2: req.path = try reader.readString()
            case 3: req.body = try reader.readBytes()
            case 4: req.id = try reader.readVarint()
            case 5: req.headers.append(try reader.readString())
            default: try reader.skip(field.wireType)
            }
        }
        return req
    }

    private static func decodeResponse(_ data: Data) throws -> Response {
        var reader = ProtoReader(data)
        var res = Response(id: 0, status: 0, message: "", body: Data(), headers: [])
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: res.id = try reader.readVarint()
            case 2: res.status = Int(try reader.readVarint())
            case 3: res.message = try reader.readString()
            case 4: res.body = try reader.readBytes()
            case 5: res.headers.append(try reader.readString())
            default: try reader.skip(field.wireType)
            }
        }
        return res
    }
}

// MARK: - Envelope / Content

/// `Envelope` — the server-delivered wrapper around an encrypted message.
struct SignalEnvelope {
    enum EnvelopeType: Int {
        case unknown = 0
        case ciphertext = 1        // Whisper / double-ratchet message
        case prekeyBundle = 3      // PreKeySignalMessage
        case receipt = 5
        case unidentifiedSender = 6 // Sealed sender
    }

    var type: EnvelopeType
    var sourceServiceId: String
    var sourceDevice: UInt32
    var timestamp: UInt64
    var content: Data
    var serverGuid: String

    static func decode(_ data: Data) throws -> SignalEnvelope {
        var reader = ProtoReader(data)
        var env = SignalEnvelope(type: .unknown, sourceServiceId: "", sourceDevice: 0,
                                 timestamp: 0, content: Data(), serverGuid: "")
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: env.type = EnvelopeType(rawValue: Int(try reader.readVarint())) ?? .unknown
            case 11: env.sourceServiceId = try reader.readString()
            case 7: env.sourceDevice = UInt32(try reader.readVarint())
            case 5: env.timestamp = try reader.readVarint()
            case 8: env.content = try reader.readBytes()
            case 9: env.serverGuid = try reader.readString()
            default: try reader.skip(field.wireType)
            }
        }
        return env
    }
}

/// `Content` — the top-level decrypted plaintext message.
struct SignalContent {
    var dataMessage: SignalDataMessage?

    static func decode(_ data: Data) throws -> SignalContent {
        var reader = ProtoReader(data)
        var content = SignalContent(dataMessage: nil)
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: content.dataMessage = try SignalDataMessage.decode(try reader.readBytes())
            default: try reader.skip(field.wireType)
            }
        }
        return content
    }
}

/// `DataMessage` — a user-visible message: body text and/or attachments.
struct SignalDataMessage {
    var body: String
    var timestamp: UInt64
    var attachments: [AttachmentPointer]

    init(body: String = "", timestamp: UInt64 = 0, attachments: [AttachmentPointer] = []) {
        self.body = body
        self.timestamp = timestamp
        self.attachments = attachments
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        if !body.isEmpty { w.appendString(field: 1, value: body) }
        for a in attachments {
            w.appendBytes(field: 2, value: a.encoded())
        }
        w.appendVarint(field: 4, value: timestamp)
        return w.data
    }

    static func decode(_ data: Data) throws -> SignalDataMessage {
        var reader = ProtoReader(data)
        var msg = SignalDataMessage()
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: msg.body = try reader.readString()
            case 2: msg.attachments.append(try AttachmentPointer.decode(try reader.readBytes()))
            case 4: msg.timestamp = try reader.readVarint()
            default: try reader.skip(field.wireType)
            }
        }
        return msg
    }
}

/// `AttachmentPointer` — references an encrypted blob on the CDN.
struct AttachmentPointer {
    var cdnId: UInt64
    var cdnKey: String
    var contentType: String
    var key: Data           // AES + HMAC key material used to decrypt the blob
    var size: UInt32
    var digest: Data
    var fileName: String
    var cdnNumber: UInt32
    var uploadTimestamp: UInt64
    var flags: UInt32        // 1 == voice message

    static let voiceMessageFlag: UInt32 = 1

    init(cdnId: UInt64 = 0, cdnKey: String = "", contentType: String = "",
         key: Data = Data(), size: UInt32 = 0, digest: Data = Data(),
         fileName: String = "", cdnNumber: UInt32 = 0, uploadTimestamp: UInt64 = 0,
         flags: UInt32 = 0) {
        self.cdnId = cdnId; self.cdnKey = cdnKey; self.contentType = contentType
        self.key = key; self.size = size; self.digest = digest
        self.fileName = fileName; self.cdnNumber = cdnNumber
        self.uploadTimestamp = uploadTimestamp; self.flags = flags
    }

    var isVoiceMessage: Bool { flags & Self.voiceMessageFlag != 0 }
    var isImage: Bool { contentType.hasPrefix("image/") }

    func encoded() -> Data {
        var w = ProtoWriter()
        if cdnId != 0 { w.appendVarint(field: 1, value: cdnId) }
        if !contentType.isEmpty { w.appendString(field: 2, value: contentType) }
        if !key.isEmpty { w.appendBytes(field: 3, value: key) }
        if size != 0 { w.appendVarint(field: 4, value: UInt64(size)) }
        if !digest.isEmpty { w.appendBytes(field: 6, value: digest) }
        if !fileName.isEmpty { w.appendString(field: 7, value: fileName) }
        if flags != 0 { w.appendVarint(field: 8, value: UInt64(flags)) }
        if !cdnKey.isEmpty { w.appendString(field: 15, value: cdnKey) }
        if cdnNumber != 0 { w.appendVarint(field: 16, value: UInt64(cdnNumber)) }
        if uploadTimestamp != 0 { w.appendVarint(field: 18, value: uploadTimestamp) }
        return w.data
    }

    static func decode(_ data: Data) throws -> AttachmentPointer {
        var reader = ProtoReader(data)
        var p = AttachmentPointer()
        while !reader.isAtEnd {
            let field = try reader.readTag()
            switch field.number {
            case 1: p.cdnId = try reader.readVarint()
            case 2: p.contentType = try reader.readString()
            case 3: p.key = try reader.readBytes()
            case 4: p.size = UInt32(try reader.readVarint())
            case 6: p.digest = try reader.readBytes()
            case 7: p.fileName = try reader.readString()
            case 8: p.flags = UInt32(try reader.readVarint())
            case 15: p.cdnKey = try reader.readString()
            case 16: p.cdnNumber = UInt32(try reader.readVarint())
            case 18: p.uploadTimestamp = try reader.readVarint()
            default: try reader.skip(field.wireType)
            }
        }
        return p
    }
}
