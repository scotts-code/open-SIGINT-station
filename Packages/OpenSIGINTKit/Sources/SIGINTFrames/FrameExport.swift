// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Whether decoded bits may be written to disk. Off by default: bits are
/// shown in the Bits window and forgotten when it closes. Turning it on
/// shows `warning` first.
public struct BitsSaving: Codable, Sendable, Equatable {
    public var enabled: Bool

    public init(enabled: Bool = false) {
        self.enabled = enabled
    }

    public static let warning = """
        Saved bits can identify devices and the people who own them. On 315 and 433.92 MHz, weather \
        stations share the band with car key fobs, garage door remotes and tire pressure sensors, whose \
        IDs can follow a car. Save only signals from your own devices, keep the files out of the \
        repository, and never use saved codes to transmit.
        """
}

/// Writes frames as CSV or as a pcap for Wireshark. Every export checks
/// `BitsSaving` first.
public enum FrameExport {
    public enum ExportError: Error, Equatable {
        /// Saving bits is off (Settings > Save decoded bits).
        case savingOff
    }

    /// One line per frame: index, start time (s), duration (s), chip count,
    /// bit count, code errors, hex and bits.
    public static func csv(_ messages: [FrameMessage], sampleRate: Double, saving: BitsSaving) throws -> String {
        guard saving.enabled else { throw ExportError.savingOff }
        var lines = ["index,start_s,duration_s,chips,bits,code_errors,hex,bit_string"]
        for m in messages {
            lines.append(String(format: "%d,%.6f,%.6f,%d,%d,%d,%@,%@", m.index, Double(m.start) / sampleRate,
                                Double(m.end - m.start) / sampleRate, m.chipCount, m.bits.count, m.codeErrors,
                                m.bits.hexString, m.bits.bitString))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The pcap header each frame starts with, before its bits:
    ///
    /// | Bytes | Field |
    /// |---|---|
    /// | 0-3 | magic "OSSB" |
    /// | 4 | version (1) |
    /// | 5 | modulation (0 unknown, 1 OOK, 2 ASK, 3 FSK, 4 BPSK) |
    /// | 6-7 | header length (32), little-endian |
    /// | 8-15 | RF center frequency, hertz, float64 little-endian |
    /// | 16-19 | chip rate, chips per second, float32 little-endian |
    /// | 20-23 | bit count, uint32 little-endian |
    /// | 24-27 | frame index, uint32 little-endian |
    /// | 28-29 | code errors, uint16 little-endian |
    /// | 30-31 | reserved (0) |
    ///
    /// The bits follow packed most significant bit first, the last byte
    /// padded with zeros. `Tools/wireshark/oss_bits.lua` dissects it.
    public static let headerLength = 32

    /// Frames as pcap, link type USER0 (147), one packet per frame, timed
    /// from `startTime` (seconds since 1970) plus the frame's start.
    public static func pcap(_ messages: [FrameMessage], sampleRate: Double, startTime: Double, centerFrequency: Double,
                            symbolRate: Double?, modulation: FrameModulation?, saving: BitsSaving) throws -> Data {
        guard saving.enabled else { throw ExportError.savingOff }
        var writer = PcapWriter(linkType: PcapWriter.linkTypeUser0)
        let code: UInt8
        switch modulation {
        case .ook: code = 1
        case .ask: code = 2
        case .fsk: code = 3
        case .psk: code = 4
        case nil: code = 0
        }
        for m in messages {
            var packet: [UInt8] = Array("OSSB".utf8)
            packet.append(1)
            packet.append(code)
            append(UInt16(headerLength), to: &packet)
            append(centerFrequency.bitPattern, to: &packet)
            append(Float(symbolRate ?? 0).bitPattern, to: &packet)
            append(UInt32(clamping: m.bits.count), to: &packet)
            append(UInt32(clamping: m.index), to: &packet)
            append(UInt16(clamping: m.codeErrors), to: &packet)
            append(UInt16(0), to: &packet)
            packet += m.bits.packedBytes
            writer.append(timestamp: startTime + Double(m.start) / sampleRate, data: packet)
        }
        return writer.data
    }

    static func append<T: FixedWidthInteger>(_ value: T, to out: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) { out += $0 }
    }
}
