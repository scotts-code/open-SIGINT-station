// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A Meshtastic node number, shown as "!" and eight hex digits.
public struct MeshtasticNodeID: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: UInt32

    public init(_ rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let broadcast = MeshtasticNodeID(0xFFFF_FFFF)

    public var isBroadcast: Bool { self == .broadcast }

    public var description: String { String(format: "!%08x", rawValue) }

    public static func < (a: MeshtasticNodeID, b: MeshtasticNodeID) -> Bool { a.rawValue < b.rawValue }
}

/// The 16-byte header in front of every Meshtastic packet on air. It is
/// never encrypted, so it can be read without any key.
///
/// Layout (src/mesh/RadioInterface.h, PacketHeader), little-endian:
///
/// | Bytes | Field |
/// |-------|-------|
/// | 0-3   | destination node, 0xFFFFFFFF for broadcast |
/// | 4-7   | sender node |
/// | 8-11  | packet ID |
/// | 12    | flags: hop limit (bits 0-2), want ack (3), via MQTT (4), hop start (5-7) |
/// | 13    | channel hash |
/// | 14    | next hop (last byte of a node number) |
/// | 15    | relay node (last byte of a node number) |
public struct MeshtasticPacketHeader: Equatable, Sendable {
    public var destination: MeshtasticNodeID
    public var sender: MeshtasticNodeID
    public var packetID: UInt32
    public var hopLimit: Int
    public var wantAck: Bool
    public var viaMQTT: Bool
    /// The hop limit the packet started with; 0 from firmware older than 2.3.
    public var hopStart: Int
    public var channelHash: UInt8
    public var nextHop: UInt8
    public var relayNode: UInt8

    public static let size = 16

    public init(
        destination: MeshtasticNodeID, sender: MeshtasticNodeID, packetID: UInt32, hopLimit: Int, wantAck: Bool = false,
        viaMQTT: Bool = false, hopStart: Int, channelHash: UInt8, nextHop: UInt8 = 0, relayNode: UInt8 = 0
    ) {
        self.destination = destination
        self.sender = sender
        self.packetID = packetID
        self.hopLimit = hopLimit
        self.wantAck = wantAck
        self.viaMQTT = viaMQTT
        self.hopStart = hopStart
        self.channelHash = channelHash
        self.nextHop = nextHop
        self.relayNode = relayNode
    }

    public init?(bytes: [UInt8]) {
        guard bytes.count >= Self.size else { return nil }
        func u32(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
        }
        destination = MeshtasticNodeID(u32(0))
        sender = MeshtasticNodeID(u32(4))
        packetID = u32(8)
        let flags = bytes[12]
        hopLimit = Int(flags & 0x07)
        wantAck = flags & 0x08 != 0
        viaMQTT = flags & 0x10 != 0
        hopStart = Int(flags >> 5)
        channelHash = bytes[13]
        nextHop = bytes[14]
        relayNode = bytes[15]
    }

    public var bytes: [UInt8] {
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { (i: UInt32) -> UInt8 in UInt8((v >> (8 * i)) & 0xFF) } }
        let ack: UInt8 = wantAck ? 0x08 : 0
        let mqtt: UInt8 = viaMQTT ? 0x10 : 0
        let hops: UInt8 = UInt8(hopLimit & 7)
        let start: UInt8 = UInt8(hopStart & 7) << 5
        let flags: UInt8 = hops | ack | mqtt | start
        var out: [UInt8] = le(destination.rawValue)
        out += le(sender.rawValue)
        out += le(packetID)
        out += [flags, channelHash, nextHop, relayNode]
        return out
    }

    /// Hops already taken, when the sender's firmware reports hop start.
    public var hopsTaken: Int? {
        hopStart > 0 && hopStart >= hopLimit ? hopStart - hopLimit : nil
    }
}

/// Meshtastic application port numbers (portnums.proto), the ones the app
/// names; others are kept as raw values.
public enum MeshtasticPort: Equatable, Sendable, CustomStringConvertible {
    case textMessage
    case position
    case nodeInfo
    case routing
    case admin
    case waypoint
    case rangeTest
    case telemetry
    case traceroute
    case neighborInfo
    case mapReport
    case other(Int)

    public init(rawValue: Int) {
        switch rawValue {
        case 1: self = .textMessage
        case 3: self = .position
        case 4: self = .nodeInfo
        case 5: self = .routing
        case 6: self = .admin
        case 8: self = .waypoint
        case 66: self = .rangeTest
        case 67: self = .telemetry
        case 70: self = .traceroute
        case 71: self = .neighborInfo
        case 73: self = .mapReport
        default: self = .other(rawValue)
        }
    }

    public var rawValue: Int {
        switch self {
        case .textMessage: return 1
        case .position: return 3
        case .nodeInfo: return 4
        case .routing: return 5
        case .admin: return 6
        case .waypoint: return 8
        case .rangeTest: return 66
        case .telemetry: return 67
        case .traceroute: return 70
        case .neighborInfo: return 71
        case .mapReport: return 73
        case .other(let v): return v
        }
    }

    public var description: String {
        switch self {
        case .textMessage: return "text message"
        case .position: return "position"
        case .nodeInfo: return "node info"
        case .routing: return "routing"
        case .admin: return "admin"
        case .waypoint: return "waypoint"
        case .rangeTest: return "range test"
        case .telemetry: return "telemetry"
        case .traceroute: return "traceroute"
        case .neighborInfo: return "neighbor info"
        case .mapReport: return "map report"
        case .other(let v): return "port \(v)"
        }
    }
}

/// The decrypted body of a packet (mesh.proto, message Data).
public struct MeshtasticData: Equatable, Sendable {
    public var port: MeshtasticPort
    public var payload: [UInt8]
    public var wantResponse: Bool
    public var requestID: UInt32?
    public var replyID: UInt32?

    public init(port: MeshtasticPort, payload: [UInt8], wantResponse: Bool = false, requestID: UInt32? = nil, replyID: UInt32? = nil) {
        self.port = port
        self.payload = payload
        self.wantResponse = wantResponse
        self.requestID = requestID
        self.replyID = replyID
    }

    /// Parses a Data message. Throws on malformed protobuf, which is also
    /// how a wrong key shows up, since AES-CTR has no integrity check.
    init(protobuf bytes: [UInt8]) throws {
        var port: MeshtasticPort?
        var payload: [UInt8] = []
        var wantResponse = false
        var requestID: UInt32?, replyID: UInt32?
        for (number, value) in try ProtobufReader.fields(bytes) {
            switch number {
            case 1:
                guard case .varint(let v) = value, v <= 511 else { throw ProtobufReader.WireError.truncated }
                port = MeshtasticPort(rawValue: Int(v))
            case 2: payload = value.bytes ?? []
            case 3: wantResponse = value.bool ?? false
            case 6: requestID = value.uint32
            case 7: replyID = value.uint32
            default: break
            }
        }
        guard let port, port != .other(0) else { throw ProtobufReader.WireError.truncated }
        self.init(port: port, payload: payload, wantResponse: wantResponse, requestID: requestID, replyID: replyID)
    }

    var protobuf: [UInt8] {
        var w = ProtobufWriter()
        w.varint(1, UInt64(port.rawValue))
        w.bytes(2, payload)
        if wantResponse { w.varint(3, 1) }
        if let requestID { w.fixed32(6, requestID) }
        if let replyID { w.fixed32(7, replyID) }
        return w.bytes
    }
}

/// What a node says about itself (mesh.proto, message User).
public struct MeshtasticUser: Equatable, Sendable {
    public var id: String
    public var longName: String
    public var shortName: String
    /// HardwareModel enum value.
    public var hardwareModel: Int
    /// Config.DeviceConfig.Role enum value.
    public var role: Int
    public var isLicensed: Bool
    public var hasPublicKey: Bool

    public init(id: String, longName: String, shortName: String, hardwareModel: Int = 0, role: Int = 0, isLicensed: Bool = false, hasPublicKey: Bool = false) {
        self.id = id
        self.longName = longName
        self.shortName = shortName
        self.hardwareModel = hardwareModel
        self.role = role
        self.isLicensed = isLicensed
        self.hasPublicKey = hasPublicKey
    }

    init(protobuf bytes: [UInt8]) throws {
        self.init(id: "", longName: "", shortName: "")
        for (number, value) in try ProtobufReader.fields(bytes) {
            switch number {
            case 1: id = value.string ?? ""
            case 2: longName = value.string ?? ""
            case 3: shortName = value.string ?? ""
            case 5: hardwareModel = Int(value.uint64 ?? 0)
            case 6: isLicensed = value.bool ?? false
            case 7: role = Int(value.uint64 ?? 0)
            case 8: hasPublicKey = !(value.bytes ?? []).isEmpty
            default: break
            }
        }
    }

    var protobuf: [UInt8] {
        var w = ProtobufWriter()
        w.string(1, id)
        w.string(2, longName)
        w.string(3, shortName)
        if hardwareModel != 0 { w.varint(5, UInt64(hardwareModel)) }
        if isLicensed { w.varint(6, 1) }
        if role != 0 { w.varint(7, UInt64(role)) }
        return w.bytes
    }
}

/// A node's reported position (mesh.proto, message Position): degrees as
/// integers scaled by 1e7. Only ever decoded from channels the user is a
/// member of, and never written to recordings or the repository.
public struct MeshtasticPosition: Equatable, Sendable {
    public var latitudeE7: Int32?
    public var longitudeE7: Int32?
    public var altitudeMetres: Int32?
    /// Seconds since 1970, from the node's clock.
    public var time: UInt32?
    public var precisionBits: Int?

    public var latitudeDegrees: Double? { latitudeE7.map { Double($0) * 1e-7 } }
    public var longitudeDegrees: Double? { longitudeE7.map { Double($0) * 1e-7 } }

    public init(latitudeE7: Int32? = nil, longitudeE7: Int32? = nil, altitudeMetres: Int32? = nil, time: UInt32? = nil, precisionBits: Int? = nil) {
        self.latitudeE7 = latitudeE7
        self.longitudeE7 = longitudeE7
        self.altitudeMetres = altitudeMetres
        self.time = time
        self.precisionBits = precisionBits
    }

    init(protobuf bytes: [UInt8]) throws {
        self.init()
        for (number, value) in try ProtobufReader.fields(bytes) {
            switch number {
            case 1: latitudeE7 = value.sfixed32
            case 2: longitudeE7 = value.sfixed32
            case 3: altitudeMetres = value.int32
            case 4: time = value.uint32
            case 23: precisionBits = value.uint64.map(Int.init)
            default: break
            }
        }
    }

    var protobuf: [UInt8] {
        var w = ProtobufWriter()
        if let latitudeE7 { w.fixed32(1, UInt32(bitPattern: latitudeE7)) }
        if let longitudeE7 { w.fixed32(2, UInt32(bitPattern: longitudeE7)) }
        if let altitudeMetres { w.varint(3, UInt64(bitPattern: Int64(altitudeMetres))) }
        if let time { w.fixed32(4, time) }
        return w.bytes
    }
}
