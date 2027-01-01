// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One station's address in an AX.25 frame.
public struct AX25Address: Equatable, Sendable {
    /// Up to 6 letters and digits.
    public var callsign: String
    /// 0 to 15; tells one operator's stations apart.
    public var ssid: Int
    /// For a repeating station: it has already passed the frame on.
    public var repeated = false

    public init(callsign: String, ssid: Int = 0, repeated: Bool = false) {
        self.callsign = callsign
        self.ssid = ssid
        self.repeated = repeated
    }

    public var text: String { ssid == 0 ? callsign : "\(callsign)-\(ssid)" }
}

/// An amateur packet radio frame (AX.25 Link Access Protocol, version 2.2),
/// without its flags.
public struct AX25Frame: Equatable, Sendable {
    public var destination: AX25Address
    public var source: AX25Address
    /// Stations asked to repeat the frame, in order.
    public var path: [AX25Address]
    public var control: UInt8
    /// The protocol of an information frame; 0xF0 for none (APRS).
    public var protocolID: UInt8?
    public var information: [UInt8]
    /// The frame as sent, without the check sequence.
    public private(set) var bytes: [UInt8]

    /// Shortest frame: two addresses and the control field.
    static let shortest = 15
    /// Longest frame taken: ten addresses, two fields and 256 bytes, and a little more that some stations send.
    static let longest = 400

    /// Reads a frame without its check sequence. nil unless every address
    /// is well formed, which noise that passes the check almost never is.
    public init?(bytes: [UInt8]) {
        guard bytes.count >= Self.shortest, bytes.count <= Self.longest,
              let last = bytes.prefix(70).firstIndex(where: { $0 & 1 == 1 }), (last + 1) % 7 == 0, last >= 13, bytes.count > last + 1 else { return nil }
        var addresses: [AX25Address] = []
        for start in stride(from: 0, through: last, by: 7) {
            guard let address = Self.address(bytes[start ..< start + 7]) else { return nil }
            addresses.append(address)
        }
        destination = addresses[0]
        source = addresses[1]
        destination.repeated = false
        source.repeated = false
        path = Array(addresses.dropFirst(2))
        control = bytes[last + 1]
        // Information (I) and unnumbered information (UI) frames name a protocol.
        let carriesText = control & 1 == 0 || control & 0xEF == 0x03
        if carriesText {
            guard bytes.count > last + 2 else { return nil }
            protocolID = bytes[last + 2]
            information = Array(bytes[(last + 3)...])
        } else {
            protocolID = nil
            information = Array(bytes[(last + 2)...])
        }
        self.bytes = bytes
    }

    private static func address(_ field: ArraySlice<UInt8>) -> AX25Address? {
        var name = "", padded = false
        for byte in field.prefix(6) {
            let c = byte >> 1
            if c == 0x20 {
                padded = true
            } else {
                guard !padded, (0x30 ... 0x39).contains(c) || (0x41 ... 0x5A).contains(c) else { return nil }
                name.unicodeScalars.append(UnicodeScalar(c))
            }
        }
        guard !name.isEmpty, let end = field.last else { return nil }
        return AX25Address(callsign: name, ssid: Int(end >> 1 & 0x0F), repeated: end & 0x80 != 0)
    }

    /// Unnumbered information, as APRS sends.
    public init(destination: AX25Address, source: AX25Address, path: [AX25Address] = [], information: [UInt8]) {
        self.destination = destination
        self.source = source
        self.path = path
        self.information = information
        control = 0x03
        protocolID = 0xF0
        bytes = []
        let all = [destination, source] + path
        for (i, address) in all.enumerated() {
            var name = Array(address.callsign.utf8.prefix(6))
            while name.count < 6 { name.append(0x20) }
            bytes += name.map { $0 << 1 }
            var end: UInt8 = 0x60 | UInt8(address.ssid & 15) << 1
            if address.repeated || i == 0 { end |= 0x80 }
            if i == all.count - 1 { end |= 1 }
            bytes.append(end)
        }
        bytes += [control, 0xF0]
        bytes += information
    }

    public var isUnnumberedInformation: Bool { control & 0xEF == 0x03 }

    /// What kind of frame, for one that carries no text.
    var kindName: String {
        if control & 3 == 1 {
            return ["ready", "not ready", "send again", "send one again"][Int(control >> 2 & 3)]
        }
        switch control & 0xEF {
        case 0x2F, 0x6F: return "connect"
        case 0x43: return "disconnect"
        case 0x0F: return "not connected"
        case 0x63: return "yes"
        case 0x87: return "frame rejected"
        case 0xE3: return "test"
        case 0xAF: return "station details"
        default: return "control frame"
        }
    }

    /// The frame check sequence: CRC-16/X.25.
    static func check(_ bytes: some Sequence<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0 ..< 8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0x8408 : crc >> 1 }
        }
        return ~crc
    }
}

/// Finds frames in a stream of line bits (true: the tone stayed the same).
struct HDLCReader {
    private var count = 0
    private var ones = 0
    private var inFrame = false
    private var start = 0
    private var held = 0
    private var byte: UInt8 = 0
    private var bytes: [UInt8] = []

    /// Takes a bit; returns a frame whose check sequence and addresses hold.
    mutating func next(_ bit: Bool) -> (frame: AX25Frame, bits: Range<Int>)? {
        count += 1
        if bit {
            ones += 1
            if ones >= 7 { inFrame = false }
            if ones <= 5 { push(1) }
            return nil
        }
        defer { ones = 0 }
        if ones == 5 { return nil }
        if ones == 6 {
            // A flag: it ends a frame and starts the next. Five of its ones
            // and its first zero went into the frame, so a frame of whole
            // bytes has 6 bits too many.
            defer { begin() }
            guard inFrame, held == 6, bytes.count >= AX25Frame.shortest + 2 else { return nil }
            let body = bytes.dropLast(2), sent = UInt16(bytes[bytes.count - 2]) | UInt16(bytes[bytes.count - 1]) << 8
            guard AX25Frame.check(body) == sent, let frame = AX25Frame(bytes: Array(body)) else { return nil }
            return (frame, start ..< count - 8)
        }
        push(0)
        return nil
    }

    private mutating func begin() {
        inFrame = true
        start = count
        held = 0
        bytes.removeAll(keepingCapacity: true)
    }

    private mutating func push(_ bit: UInt8) {
        guard inFrame else { return }
        byte = byte >> 1 | bit << 7
        held += 1
        if held == 8 {
            held = 0
            bytes.append(byte)
            if bytes.count > AX25Frame.longest + 2 { inFrame = false }
        }
    }
}

/// Bell 202 packet signals on an FM channel, for test signals.
public enum APRSModulator {
    /// The line bits of a frame: flags, stuffed bits, check sequence, flags.
    static func lineBits(_ frame: AX25Frame, flags: Int = 30) -> [Bool] {
        let flag = [false, true, true, true, true, true, true, false]
        var bits: [Bool] = []
        for _ in 0 ..< flags { bits += flag }
        let crc = AX25Frame.check(frame.bytes)
        var ones = 0
        for byte in frame.bytes + [UInt8(crc & 0xFF), UInt8(crc >> 8)] {
            for k in 0 ..< 8 {
                let bit = byte >> k & 1 == 1
                bits.append(bit)
                ones = bit ? ones + 1 : 0
                if ones == 5 {
                    bits.append(false)
                    ones = 0
                }
            }
        }
        return bits + flag + flag
    }

    /// Adds a frame to interleaved I/Q, and returns its length in seconds.
    /// - Parameters:
    ///   - deviation: peak deviation of the 1200 Hz tone, hertz.
    ///   - twist: how much more the 2200 Hz tone deviates (1.8 with full pre-emphasis).
    @discardableResult
    public static func add(_ frame: AX25Frame, to iq: inout [Float], sampleRate: Double, offsetHz: Double, startTime: Double,
                           deviation: Double = 3_000, twist: Double = 1, flags: Int = 30, baud: Double = 1_200, tones: (low: Double, high: Double) = (1_200, 2_200),
                           gain: (_ time: Double) -> Double) -> Double {
        let bits = lineBits(frame, flags: flags)
        var high = false, sent: [Bool] = []
        for bit in bits {
            if !bit { high.toggle() }
            sent.append(high)
        }
        let length = Double(bits.count) / baud
        let first = max(0, Int((startTime * sampleRate).rounded(.up)))
        var tone = 0.0, phase = 0.0
        for n in first ..< iq.count / 2 {
            let t = Double(n) / sampleRate - startTime
            let k = Int(t * baud)
            guard k < sent.count else { break }
            tone += 2 * Double.pi * (sent[k] ? tones.high : tones.low) / sampleRate
            phase += 2 * Double.pi * (offsetHz + deviation * (sent[k] ? twist : 1) * sin(tone)) / sampleRate
            let g = gain(t)
            iq[2 * n] += Float(g * cos(phase))
            iq[2 * n + 1] += Float(g * sin(phase))
        }
        return length
    }
}
