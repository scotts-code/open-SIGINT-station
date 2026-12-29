// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads classic libpcap files, the format ESP32 Marauder writes to the
/// Flipper's SD card. Marauder writes link type 105 (raw 802.11 frames, no
/// radio header) and stamps packets with the time since the board started.
/// Files from other tools with link type 127 (radiotap) also work and add
/// signal strength and channel per packet.
///
/// Reference: https://www.tcpdump.org/manpages/pcap-savefile.5.html
public struct PcapFile: Sendable {
    public struct Record: Sendable {
        /// Seconds, as stored (since 1970, or since boot for Marauder).
        public var timestamp: Double
        public var data: [UInt8]
        /// Length on the wire, which can exceed `data.count` if truncated.
        public var originalLength: Int
    }

    public enum ReadError: Error, Equatable {
        case notPcap
        case unsupportedVersion(Int, Int)
    }

    public var linkType: UInt32
    public var records: [Record]
    /// True when the file ends partway through a record, as happens when a
    /// capture is cut off by power loss. The complete records are kept.
    public var truncated: Bool

    public static let linkTypeIEEE80211: UInt32 = 105
    public static let linkTypeRadiotap: UInt32 = 127

    public init(bytes: [UInt8]) throws {
        guard bytes.count >= 24 else { throw ReadError.notPcap }
        let magicLE = Self.u32(bytes, 0, bigEndian: false)
        let bigEndian: Bool
        let nanoseconds: Bool
        switch magicLE {
        case 0xA1B2_C3D4: (bigEndian, nanoseconds) = (false, false)
        case 0xA1B2_3C4D: (bigEndian, nanoseconds) = (false, true)
        case 0xD4C3_B2A1: (bigEndian, nanoseconds) = (true, false)
        case 0x4D3C_B2A1: (bigEndian, nanoseconds) = (true, true)
        default: throw ReadError.notPcap
        }
        let major = Int(Self.u16(bytes, 4, bigEndian: bigEndian)), minor = Int(Self.u16(bytes, 6, bigEndian: bigEndian))
        guard major == 2 else { throw ReadError.unsupportedVersion(major, minor) }
        linkType = Self.u32(bytes, 20, bigEndian: bigEndian) & 0x0FFF_FFFF
        records = []
        truncated = false
        var offset = 24
        while offset < bytes.count {
            guard bytes.count - offset >= 16 else { truncated = true; break }
            let seconds = Double(Self.u32(bytes, offset, bigEndian: bigEndian))
            let fraction = Double(Self.u32(bytes, offset + 4, bigEndian: bigEndian)) * (nanoseconds ? 1e-9 : 1e-6)
            let included = Int(Self.u32(bytes, offset + 8, bigEndian: bigEndian))
            let original = Int(Self.u32(bytes, offset + 12, bigEndian: bigEndian))
            offset += 16
            guard included <= bytes.count - offset else { truncated = true; break }
            records.append(Record(timestamp: seconds + fraction, data: Array(bytes[offset..<(offset + included)]), originalLength: original))
            offset += included
        }
    }

    static func u16(_ b: [UInt8], _ i: Int, bigEndian: Bool) -> UInt16 {
        bigEndian ? UInt16(b[i]) << 8 | UInt16(b[i + 1]) : UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    static func u32(_ b: [UInt8], _ i: Int, bigEndian: Bool) -> UInt32 {
        bigEndian
            ? UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
            : UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

/// The radiotap header fields this app uses.
struct RadiotapInfo {
    var length: Int
    var channelMHz: Int?
    var signalDBm: Int?
    /// The frame ends with its 4-byte FCS.
    var hasFCS: Bool

    /// Parses the header. Fields are packed in bit order, each aligned to
    /// its natural size (https://www.radiotap.org).
    init?(_ b: [UInt8]) {
        guard b.count >= 8, b[0] == 0 else { return nil }
        length = Int(b[2]) | Int(b[3]) << 8
        guard length >= 8, length <= b.count else { return nil }
        var present = [UInt32]()
        var p = 4
        repeat {
            guard p + 4 <= length else { return nil }
            present.append(PcapFile.u32(b, p, bigEndian: false))
            p += 4
        } while present.last! & 0x8000_0000 != 0
        let first = present[0]
        hasFCS = false
        // (alignment, size) of fields 0 to 5: TSFT, flags, rate, channel,
        // FHSS, antenna signal.
        let layout: [(Int, Int)] = [(8, 8), (1, 1), (1, 1), (2, 4), (1, 2), (1, 1)]
        for (bit, (align, size)) in layout.enumerated() where first & (1 << UInt32(bit)) != 0 {
            p = (p + align - 1) / align * align
            guard p + size <= length else { return nil }
            switch bit {
            case 1: hasFCS = b[p] & 0x10 != 0
            case 3: channelMHz = Int(PcapFile.u16(b, p, bigEndian: false))
            case 5: signalDBm = Int(Int8(bitPattern: b[p]))
            default: break
            }
            p += size
        }
    }
}

/// Reads 802.11 management frames: beacons, probe responses and probe
/// requests. Data frames are skipped without being read: Wi-Fi payloads
/// are identification only (requirement N-12).
enum IEEE80211 {
    static func observation(frame: [UInt8], rssi: Int?, channelFromRadio: Int?, time: Double?) -> WiFiObservation? {
        guard frame.count >= 24 else { return nil }
        let type = (frame[0] >> 2) & 0x3
        let subtype = frame[0] >> 4
        guard type == 0 else { return nil } // management only
        let transmitter = MACAddress(bytes: Array(frame[10..<16]))
        switch subtype {
        case 8, 5: // beacon, probe response
            guard frame.count >= 36 else { return nil }
            let capability = UInt16(frame[34]) | UInt16(frame[35]) << 8
            let ies = elements(Array(frame[36...]))
            var obs = WiFiObservation(
                kind: subtype == 8 ? .beacon : .probeResponse, address: transmitter, ssid: ssid(ies),
                channel: dsChannel(ies) ?? channelFromRadio, rssiDBm: rssi, time: time
            )
            obs.security = security(ies, privacy: capability & 0x0010 != 0)
            return obs
        case 4: // probe request
            let ies = elements(Array(frame[24...]))
            return WiFiObservation(kind: .probeRequest, address: transmitter, ssid: ssid(ies), channel: channelFromRadio ?? dsChannel(ies), rssiDBm: rssi, time: time)
        default:
            return nil
        }
    }

    /// Information elements: id, length, value. Stops quietly at a
    /// truncated element (the trailing FCS often looks like one).
    static func elements(_ body: [UInt8]) -> [UInt8: [UInt8]] {
        var out: [UInt8: [UInt8]] = [:]
        var vendor: [[UInt8]] = []
        var i = 0
        while i + 2 <= body.count {
            let id = body[i], length = Int(body[i + 1])
            guard i + 2 + length <= body.count else { break }
            let value = Array(body[(i + 2)..<(i + 2 + length)])
            if id == 221 { vendor.append(value) } else if out[id] == nil { out[id] = value }
            i += 2 + length
        }
        // Keep only the WPA vendor element (Microsoft OUI 00:50:F2, type 1).
        if let wpa = vendor.first(where: { $0.count >= 4 && $0[0] == 0x00 && $0[1] == 0x50 && $0[2] == 0xF2 && $0[3] == 0x01 }) {
            out[221] = wpa
        }
        return out
    }

    /// The SSID, nil when absent, empty or all zero bytes (hidden).
    static func ssid(_ ies: [UInt8: [UInt8]]) -> String? {
        guard let raw = ies[0], !raw.isEmpty, raw.contains(where: { $0 != 0 }) else { return nil }
        return String(decoding: raw, as: UTF8.self)
    }

    static func dsChannel(_ ies: [UInt8: [UInt8]]) -> Int? {
        guard let ds = ies[3], ds.count == 1 else { return nil }
        return Int(ds[0])
    }

    /// RSN with SAE (AKM 8) is WPA3, otherwise RSN is WPA2; the WPA vendor
    /// element is WPA; the privacy bit alone is WEP.
    static func security(_ ies: [UInt8: [UInt8]], privacy: Bool) -> WiFiSecurity {
        if let rsn = ies[48] {
            return rsnAKMs(rsn).contains(8) ? .wpa3 : .wpa2
        }
        if ies[221] != nil { return .wpa }
        return privacy ? .wep : .open
    }

    /// AKM suite types from an RSN element: version (2), group cipher (4),
    /// pairwise count (2) and suites (4 each), AKM count (2) and suites.
    static func rsnAKMs(_ rsn: [UInt8]) -> [UInt8] {
        var p = 6
        guard rsn.count >= p + 2 else { return [] }
        let pairwise = Int(rsn[p]) | Int(rsn[p + 1]) << 8
        p += 2 + 4 * pairwise
        guard rsn.count >= p + 2 else { return [] }
        let akms = Int(rsn[p]) | Int(rsn[p + 1]) << 8
        p += 2
        var out: [UInt8] = []
        for k in 0..<akms where rsn.count >= p + 4 * k + 4 {
            out.append(rsn[p + 4 * k + 3])
        }
        return out
    }
}

/// Imports a pcap of Wi-Fi management frames.
public enum WiFiPcapImporter {
    public struct Result: Sendable {
        public var observations: [WiFiObservation]
        /// Frames that were not beacons or probes (data, control, others).
        public var framesSkipped: Int
        public var truncated: Bool
    }

    public enum ImportError: Error, Equatable {
        /// Only raw 802.11 (105) and radiotap (127) captures are supported.
        case unsupportedLinkType(UInt32)
    }

    public static func load(_ bytes: [UInt8]) throws -> Result {
        let file = try PcapFile(bytes: bytes)
        guard file.linkType == PcapFile.linkTypeIEEE80211 || file.linkType == PcapFile.linkTypeRadiotap else {
            throw ImportError.unsupportedLinkType(file.linkType)
        }
        let start = file.records.first?.timestamp ?? 0
        var observations: [WiFiObservation] = []
        var skipped = 0
        for record in file.records {
            var frame = record.data
            var rssi: Int?
            var channel: Int?
            if file.linkType == PcapFile.linkTypeRadiotap {
                guard let radio = RadiotapInfo(frame) else { skipped += 1; continue }
                rssi = radio.signalDBm
                channel = radio.channelMHz.flatMap { WiFiChannel.channel(frequencyMHz: Double($0)) }
                frame = Array(frame[radio.length...])
                if radio.hasFCS, frame.count >= 4 { frame.removeLast(4) }
            }
            if let obs = IEEE80211.observation(frame: frame, rssi: rssi, channelFromRadio: channel, time: record.timestamp - start) {
                observations.append(obs)
            } else {
                skipped += 1
            }
        }
        return Result(observations: observations, framesSkipped: skipped, truncated: file.truncated)
    }
}
