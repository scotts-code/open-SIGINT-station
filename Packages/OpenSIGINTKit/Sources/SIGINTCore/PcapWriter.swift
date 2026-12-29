// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Writes classic libpcap files (little-endian, microsecond timestamps),
/// the format Wireshark, tcpdump and most tools open.
///
/// Reference: https://www.tcpdump.org/manpages/pcap-savefile.5.html and the
/// link-type list at https://www.tcpdump.org/linktypes.html.
public struct PcapWriter: Sendable {
    /// Raw 802.11 frames with no radio header.
    public static let linkTypeIEEE80211: UInt32 = 105
    /// 802.11 frames behind a radiotap header.
    public static let linkTypeRadiotap: UInt32 = 127
    /// The first of the link types reserved for private use (147 to 162).
    /// Wireshark hands these to whatever dissector the user picks under
    /// Preferences > Protocols > DLT_USER, or to a Lua dissector.
    public static let linkTypeUser0: UInt32 = 147

    public var linkType: UInt32
    /// Largest packet kept; longer ones are cut and keep their original
    /// length in the record header.
    public var snapLength: UInt32
    public private(set) var packetCount = 0
    private var bytes: [UInt8]

    public init(linkType: UInt32, snapLength: UInt32 = 262_144) {
        self.linkType = linkType
        self.snapLength = snapLength
        bytes = []
        bytes.reserveCapacity(1 << 16)
        Self.append32(0xA1B2_C3D4, to: &bytes) // magic, microseconds
        Self.append16(2, to: &bytes) // version 2.4
        Self.append16(4, to: &bytes)
        Self.append32(0, to: &bytes) // thiszone (always 0)
        Self.append32(0, to: &bytes) // sigfigs (always 0)
        Self.append32(snapLength, to: &bytes)
        Self.append32(linkType, to: &bytes)
    }

    /// Adds one packet. `timestamp` is seconds since 1970 (or since any
    /// other start, which Wireshark then shows as a date in 1970);
    /// negative times are written as 0.
    public mutating func append(timestamp: Double, data: [UInt8], originalLength: Int? = nil) {
        let time = max(0, timestamp)
        var seconds = time.rounded(.down)
        var micros = ((time - seconds) * 1e6).rounded()
        if micros >= 1e6 {
            seconds += 1
            micros = 0
        }
        let kept = min(data.count, Int(snapLength))
        Self.append32(UInt32(clamping: Int64(seconds)), to: &bytes)
        Self.append32(UInt32(micros), to: &bytes)
        Self.append32(UInt32(kept), to: &bytes)
        Self.append32(UInt32(clamping: max(originalLength ?? data.count, kept)), to: &bytes)
        bytes += data.prefix(kept)
        packetCount += 1
    }

    /// The file so far.
    public var data: Data { Data(bytes) }

    public func write(to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    static func append16(_ v: UInt16, to out: inout [UInt8]) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8(v >> 8))
    }

    static func append32(_ v: UInt32, to out: inout [UInt8]) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8(v >> 24))
    }
}
