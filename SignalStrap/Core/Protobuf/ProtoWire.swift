import Foundation

/// A tiny, dependency-free protobuf wire-format reader/writer.
///
/// Signal's service protocol is defined in `.proto` files. Rather than pull in a
/// full protobuf runtime and codegen toolchain (which is awkward on watchOS), we
/// hand-encode the handful of messages the companion client needs. This only
/// implements the wire types those messages use: varint (0) and
/// length-delimited (2). Fixed32/Fixed64 and groups are intentionally omitted.
enum ProtoWireType: Int {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

struct ProtoWriter {
    private(set) var data = Data()

    mutating func appendVarint(field: Int, value: UInt64) {
        appendTag(field: field, type: .varint)
        appendRawVarint(value)
    }

    mutating func appendBool(field: Int, value: Bool) {
        appendVarint(field: field, value: value ? 1 : 0)
    }

    mutating func appendBytes(field: Int, value: Data) {
        appendTag(field: field, type: .lengthDelimited)
        appendRawVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func appendString(field: Int, value: String) {
        appendBytes(field: field, value: Data(value.utf8))
    }

    /// Embeds a nested message produced by another `ProtoWriter`.
    mutating func appendMessage(field: Int, _ build: (inout ProtoWriter) -> Void) {
        var nested = ProtoWriter()
        build(&nested)
        appendBytes(field: field, value: nested.data)
    }

    private mutating func appendTag(field: Int, type: ProtoWireType) {
        appendRawVarint((UInt64(field) << 3) | UInt64(type.rawValue))
    }

    private mutating func appendRawVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }
}

struct ProtoReader {
    private let data: Data
    private var index: Int

    init(_ data: Data) {
        self.data = data
        self.index = data.startIndex
    }

    var isAtEnd: Bool { index >= data.endIndex }

    struct Field {
        let number: Int
        let wireType: ProtoWireType
    }

    mutating func readTag() throws -> Field {
        let tag = try readRawVarint()
        guard let type = ProtoWireType(rawValue: Int(tag & 0x7)) else {
            throw ProtoError.unsupportedWireType(Int(tag & 0x7))
        }
        return Field(number: Int(tag >> 3), wireType: type)
    }

    mutating func readVarint() throws -> UInt64 {
        try readRawVarint()
    }

    mutating func readBytes() throws -> Data {
        let length = Int(try readRawVarint())
        guard index + length <= data.endIndex else { throw ProtoError.truncated }
        let slice = data.subdata(in: index ..< index + length)
        index += length
        return slice
    }

    mutating func readString() throws -> String {
        String(decoding: try readBytes(), as: UTF8.self)
    }

    /// Skips a field the caller doesn't care about, keeping the reader aligned.
    mutating func skip(_ wireType: ProtoWireType) throws {
        switch wireType {
        case .varint: _ = try readRawVarint()
        case .lengthDelimited: _ = try readBytes()
        case .fixed32: index += 4
        case .fixed64: index += 8
        }
        guard index <= data.endIndex else { throw ProtoError.truncated }
    }

    private mutating func readRawVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard index < data.endIndex else { throw ProtoError.truncated }
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift >= 64 { throw ProtoError.varintOverflow }
        }
        return result
    }

    enum ProtoError: Error {
        case truncated
        case varintOverflow
        case unsupportedWireType(Int)
    }
}
