// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// WSPR channel coding, written from the protocol's published description
/// (J. Taylor's WSPR documentation and A. Talbot (G4JNT), "The WSPR Coding
/// Process"): a 50-bit message (28-bit call, 15-bit locator, 7-bit power),
/// a K = 32, rate 1/2 convolutional code, bit-reversal interleaving and a
/// 162-symbol sync vector, sent as 4-FSK.
public enum WSPRCodec {
    public static let symbolCount = 162
    /// 8192 samples at 12 kHz.
    public static let symbolPeriod = 8192.0 / 12_000
    public static let toneSpacing = 12_000.0 / 8192
    static let poly0: UInt32 = 0xF2D0_5351
    static let poly1: UInt32 = 0xE461_3C47

    public static let sync: [UInt8] = [
        1, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1, 0, 1, 1, 1, 1, 0, 0, 0, 0, 0,
        0, 0, 1, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1, 0, 0, 1, 1, 0, 1, 0, 0, 0, 1, 1, 0, 1, 0,
        0, 0, 0, 1, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 0, 1, 0, 0, 1, 0, 1, 1, 0, 0, 0, 1, 1, 0, 1, 0, 1, 0,
        0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 1, 1, 1, 0, 1, 1, 0, 0, 1, 1, 0, 1, 0, 0, 0, 1, 1, 1,
        0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 1, 0, 1, 1, 0, 0, 0, 1, 1, 0,
        0, 0,
    ]

    public struct Message: Sendable, Equatable {
        public var callsign: String
        public var locator: String
        public var powerDBm: Int

        public init(callsign: String, locator: String, powerDBm: Int) {
            self.callsign = callsign
            self.locator = locator
            self.powerDBm = powerDBm
        }

        public var text: String { "\(callsign) \(locator) \(powerDBm)" }
    }

    public enum PackError: Error, Equatable {
        case badCallsign, badLocator, badPower
    }

    // MARK: - Source coding

    static func charValue(_ c: Character) -> Int? {
        if let d = c.wholeNumberValue, c.isASCII { return d }
        if c >= "A" && c <= "Z" { return Int(c.asciiValue! - 65) + 10 }
        if c == " " { return 36 }
        return nil
    }

    /// The 50 message bits of a type 1 message (plain call, 4-character
    /// locator, power ending in 0, 3 or 7).
    public static func pack(_ m: Message) throws -> [UInt8] {
        var call = Array(m.callsign.uppercased())
        if call.count >= 2, !(call.count > 2 && call[2].isNumber), call[1].isNumber { call.insert(" ", at: 0) }
        guard call.count <= 6, call.count >= 3, call[2].isNumber else { throw PackError.badCallsign }
        while call.count < 6 { call.append(" ") }
        guard let c0 = charValue(call[0]), let c1 = charValue(call[1]), c1 < 36,
              let c2 = call[2].wholeNumberValue else { throw PackError.badCallsign }
        var n = UInt32(c0)
        n = n * 36 + UInt32(c1)
        n = n * 10 + UInt32(c2)
        for k in 3 ..< 6 {
            guard let v = charValue(call[k]), v == 36 || v >= 10 else { throw PackError.badCallsign }
            n = n * 27 + UInt32(v - 10)
        }
        let loc = Array(m.locator.uppercased())
        guard loc.count == 4, ("A" ... "R").contains(loc[0]), ("A" ... "R").contains(loc[1]),
              let l2 = loc[2].wholeNumberValue, let l3 = loc[3].wholeNumberValue else { throw PackError.badLocator }
        let a = Int(loc[0].asciiValue! - 65), b = Int(loc[1].asciiValue! - 65)
        let grid = (179 - 10 * a - l2) * 180 + 10 * b + l3
        guard (0 ... 60).contains(m.powerDBm), [0, 3, 7].contains(m.powerDBm % 10) else { throw PackError.badPower }
        let mm = UInt32(grid * 128 + m.powerDBm + 64)
        var bits: [UInt8] = []
        for k in stride(from: 27, through: 0, by: -1) { bits.append(UInt8((n >> UInt32(k)) & 1)) }
        for k in stride(from: 21, through: 0, by: -1) { bits.append(UInt8((mm >> UInt32(k)) & 1)) }
        return bits
    }

    /// Decodes 50 message bits. Type 2 and 3 messages (compound calls,
    /// 6-character locators) are reported as unsupported.
    public static func unpack(_ bits: [UInt8]) -> Message? {
        guard bits.count == 50 else { return nil }
        var n: UInt32 = 0
        for k in 0 ..< 28 { n = n << 1 | UInt32(bits[k]) }
        var mm: UInt32 = 0
        for k in 28 ..< 50 { mm = mm << 1 | UInt32(bits[k]) }
        let power = Int(mm % 128) - 64
        let grid = Int(mm / 128)
        guard (0 ... 60).contains(power), [0, 3, 7].contains(power % 10), grid < 32_400 else { return nil }
        let table = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ ")
        var c = [Character](repeating: " ", count: 6)
        var v = n
        for k in stride(from: 5, through: 3, by: -1) {
            c[k] = table[Int(v % 27) + 10]
            v /= 27
        }
        c[2] = table[Int(v % 10)]; v /= 10
        c[1] = table[Int(v % 36)]; v /= 36
        guard v < 37 else { return nil }
        c[0] = table[Int(v)]
        let call = String(c).trimmingCharacters(in: .whitespaces)
        let g1 = 179 - grid / 180, g2 = grid % 180
        let locator = String([Character(UnicodeScalar(65 + g1 / 10)!), Character(UnicodeScalar(65 + g2 / 10)!),
                              Character(UnicodeScalar(48 + g1 % 10)!), Character(UnicodeScalar(48 + g2 % 10)!)])
        return Message(callsign: call, locator: locator, powerDBm: power)
    }

    // MARK: - Channel coding

    static func parity(_ x: UInt32) -> UInt8 { UInt8(x.nonzeroBitCount & 1) }

    /// 50 message bits plus 31 zero tail bits, convolutionally encoded to 162.
    public static func convolve(_ message: [UInt8]) -> [UInt8] {
        var reg: UInt32 = 0
        var out: [UInt8] = []
        for b in message + [UInt8](repeating: 0, count: 31) {
            reg = reg << 1 | UInt32(b)
            out.append(parity(reg & poly0))
            out.append(parity(reg & poly1))
        }
        return out
    }

    /// Interleaver order: position of the k-th coded bit in the channel.
    public static let interleave: [Int] = {
        var order: [Int] = []
        for i in 0 ..< 256 {
            var j = 0
            for k in 0 ..< 8 where (i >> k) & 1 == 1 { j |= 1 << (7 - k) }
            if j < symbolCount { order.append(j) }
        }
        return order
    }()

    /// The 162 channel symbols (0...3) of a message.
    public static func symbols(for m: Message) throws -> [Int] {
        let coded = convolve(try pack(m))
        var data = [UInt8](repeating: 0, count: symbolCount)
        for (k, pos) in interleave.enumerated() { data[pos] = coded[k] }
        var out: [Int] = []
        for i in 0 ..< symbolCount { out.append(Int(sync[i]) + 2 * Int(data[i])) }
        return out
    }

    // MARK: - Sequential decoding

    /// Fano sequential decoding of the K = 32 code. `llr` holds the 162
    /// coded bits' log-likelihood ratios in encoder order (positive for 0).
    /// Returns the 50 message bits, or nil if the search gives up.
    public static func fanoDecode(_ llr: [Double], delta: Double = 4, maxCycles: Int = 3_000) -> [UInt8]? {
        let nbits = 81
        let tailStart = 50
        // Fano metric per coded bit: log2(2 p(c | r)) - R with R = 1/2.
        func bitMetric(_ l: Double, _ c: UInt8) -> Double {
            let x = c == 0 ? l : -l
            let p = 1 / (1 + exp(-x))
            return log2(max(2 * p, 1e-9)) - 0.5
        }
        func branchMetric(_ depth: Int, _ state: UInt32, _ bit: UInt32) -> Double {
            let reg = state << 1 | bit
            return bitMetric(llr[2 * depth], parity(reg & poly0)) + bitMetric(llr[2 * depth + 1], parity(reg & poly1))
        }
        var state = [UInt32](repeating: 0, count: nbits + 1)
        var gamma = [Double](repeating: 0, count: nbits + 1)
        // tm[d] holds the metrics of the two branches at depth d, best
        // first; choice[d] is which of them is being followed (0 or 1);
        // bitOf[d] the input bit of each.
        var tm = [[Double]](repeating: [0, 0], count: nbits)
        var bitOf = [[UInt32]](repeating: [0, 1], count: nbits)
        var choice = [Int](repeating: 0, count: nbits)

        func expand(_ d: Int) {
            let m0 = branchMetric(d, state[d], 0)
            if d >= tailStart {
                tm[d] = [m0, -1e9]
                bitOf[d] = [0, 1]
            } else {
                let m1 = branchMetric(d, state[d], 1)
                if m0 >= m1 { tm[d] = [m0, m1]; bitOf[d] = [0, 1] } else { tm[d] = [m1, m0]; bitOf[d] = [1, 0] }
            }
            choice[d] = 0
        }

        var t = 0.0
        var d = 0
        expand(0)
        var cycles = 0
        while true {
            cycles += 1
            if cycles > maxCycles * nbits { return nil }
            let ng = gamma[d] + tm[d][choice[d]]
            if ng >= t {
                // First visit: tighten the threshold.
                if gamma[d] < t + delta { while ng >= t + delta { t += delta } }
                gamma[d + 1] = ng
                state[d + 1] = state[d] << 1 | bitOf[d][choice[d]]
                d += 1
                if d == nbits { break }
                expand(d)
                continue
            }
            // Look back.
            while true {
                if d == 0 || gamma[d - 1] < t {
                    t -= delta
                    choice[d] = 0
                    break
                }
                d -= 1
                if choice[d] == 0 && d < tailStart {
                    choice[d] = 1
                    break
                }
            }
        }
        var bits: [UInt8] = []
        // state[k] ends with the k-th input bit.
        for k in 1 ... 50 { bits.append(UInt8(state[k] & 1)) }
        return bits
    }
}
