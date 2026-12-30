// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A minimal reader for the protocol buffers wire format: enough to read
/// the few Meshtastic messages the app shows, with no generated code and no
/// dependency. Unknown fields are skipped, as the format intends.
///
/// Reference: https://protobuf.dev/programming-guides/encoding/
struct ProtobufReader {
    enum WireError: Error, Equatable {
        case truncated
        case varintTooLong
        case unsupportedWireType(Int)
    }

    enum Value: Equatable {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes([UInt8])
        case fixed32(UInt32)

        var uint64: UInt64? {
            switch self {
            case .varint(let v), .fixed64(let v): return v
            case .fixed32(let v): return UInt64(v)
            case .bytes: return nil
            }
        }

        var uint32: UInt32? { uint64.map { UInt32(truncatingIfNeeded: $0) } }

        /// int32 fields are sent as sign-extended varints.
        var int32: Int32? { uint64.map { Int32(truncatingIfNeeded: $0) } }

        /// sint32 fields are ZigZag encoded.
        var sint32: Int32? {
            guard case .varint(let v) = self else { return nil }
            let u = UInt32(truncatingIfNeeded: v)
            return Int32(bitPattern: (u >> 1) ^ (0 &- (u & 1)))
        }

        /// sfixed32 fields.
        var sfixed32: Int32? {
            guard case .fixed32(let v) = self else { return nil }
            return Int32(bitPattern: v)
        }

        var bool: Bool? { uint64.map { $0 != 0 } }

        var bytes: [UInt8]? {
            if case .bytes(let b) = self { return b }
            return nil
        }

        /// UTF-8 text, with invalid sequences replaced.
        var string: String? { bytes.map { String(decoding: $0, as: UTF8.self) } }
    }

    private let data: [UInt8]
    private var position = 0

    init(_ data: [UInt8]) {
        self.data = data
    }

    /// Reads every field, in order.
    static func fields(_ data: [UInt8]) throws -> [(number: Int, value: Value)] {
        var reader = ProtobufReader(data)
        var out: [(Int, Value)] = []
        while let field = try reader.next() { out.append(field) }
        return out
    }

    mutating func next() throws -> (number: Int, value: Value)? {
        guard position < data.count else { return nil }
        let key = try varint()
        let number = Int(key >> 3)
        guard number > 0 else { throw WireError.unsupportedWireType(Int(key & 7)) }
        switch key & 7 {
        case 0:
            return (number, .varint(try varint()))
        case 1:
            return (number, .fixed64(try little(8)))
        case 2:
            let length = try varint()
            guard length <= UInt64(data.count - position) else { throw WireError.truncated }
            let bytes = Array(data[position..<(position + Int(length))])
            position += Int(length)
            return (number, .bytes(bytes))
        case 5:
            return (number, .fixed32(UInt32(try little(4))))
        default:
            throw WireError.unsupportedWireType(Int(key & 7))
        }
    }

    private mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard position < data.count else { throw WireError.truncated }
            let byte = data[position]
            position += 1
            guard shift < 64 else { throw WireError.varintTooLong }
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    private mutating func little(_ count: Int) throws -> UInt64 {
        guard data.count - position >= count else { throw WireError.truncated }
        var v: UInt64 = 0
        for i in 0..<count { v |= UInt64(data[position + i]) << (8 * UInt64(i)) }
        position += count
        return v
    }
}

/// The matching writer, used to build synthetic packets for tests.
struct ProtobufWriter {
    private(set) var bytes: [UInt8] = []

    mutating func varint(_ field: Int, _ value: UInt64) {
        key(field, 0)
        raw(value)
    }

    mutating func fixed32(_ field: Int, _ value: UInt32) {
        key(field, 5)
        for i in 0..<4 { bytes.append(UInt8(value >> (8 * UInt32(i)) & 0xFF)) }
    }

    mutating func bytes(_ field: Int, _ value: [UInt8]) {
        key(field, 2)
        raw(UInt64(value.count))
        bytes += value
    }

    mutating func string(_ field: Int, _ value: String) {
        bytes(field, Array(value.utf8))
    }

    private mutating func key(_ field: Int, _ wireType: UInt64) {
        raw(UInt64(field) << 3 | wireType)
    }

    private mutating func raw(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            bytes.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        bytes.append(UInt8(v))
    }
}
