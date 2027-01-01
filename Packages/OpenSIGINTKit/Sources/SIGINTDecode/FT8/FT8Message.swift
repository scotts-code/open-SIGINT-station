// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// FT8 77-bit source encoding for the message types a monitoring station
/// sees most: standard messages (i3 = 1, and 2 for /P calls), messages with a
/// long or special call (i3 = 4) and free text (i3 = 0, n3 = 0). Other types
/// decode to their type number and raw bits.
///
/// Layouts from the QEX protocol description: c28 for each call (special
/// tokens DE, QRZ, CQ and CQ modifiers, 22-bit hashes, standard calls), g15
/// for a grid square or report, and the 42-character table for free text.
public enum FT8Message {
    /// Stands for a call that was sent only as a hash, as in WSJT-X.
    public static let unknownCall = "<...>"

    static let ntokens: UInt32 = 2_063_592
    static let max22: UInt32 = 4_194_304
    static let maxGrid4: Int = 32_400

    static let alnumSpace = Array(" 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let alnum = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let digits = Array("0123456789")
    static let lettersSpace = Array(" ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let full = Array(" 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ+-./?")

    public enum PackError: Error, Equatable {
        case unsupported(String)
    }

    /// A decoded message.
    public struct Decoded: Sendable, Equatable {
        public var text: String
        public var i3: Int
        public var n3: Int?
        public var fields: [String: String]
    }

    // MARK: - Packing

    /// Packs message text into 77 bits: a standard message when it has the
    /// form "CALL CALL [GRID|REPORT|RRR|RR73|73]" (with CQ forms); one with a
    /// long call for "CQ PJ4/K1ABC" and "<W9XYZ> PJ4/K1ABC [RRR|RR73|73]",
    /// where the call in angle brackets is sent as a hash; otherwise free
    /// text of up to 13 characters.
    public static func pack(_ text: String) throws -> [UInt8] {
        let t = text.uppercased().split(separator: " ").joined(separator: " ")
        if let bits = packStandard(t) ?? packLongCall(t) { return bits }
        return try packFreeText(t)
    }

    static func packStandard(_ text: String) -> [UInt8]? {
        var words = text.split(separator: " ").map(String.init)
        var first: String
        if words.first == "CQ", words.count >= 3, cqModifier(words[1]) != nil, words.count <= 4 {
            first = "CQ " + words[1]
            words.removeFirst(2)
        } else {
            guard !words.isEmpty else { return nil }
            first = words.removeFirst()
        }
        guard words.count == 1 || words.count == 2 else { return nil }
        let second = words[0]
        let extra = words.count == 2 ? words[1] : ""
        guard let (a, ipa) = pack28(first), let (b, ipb) = pack28(second), let g = packGrid(extra) else { return nil }
        // /P selects i3 = 2 (EU VHF contest form); /R stays i3 = 1.
        let i3: UInt32 = first.hasSuffix("/P") || second.hasSuffix("/P") ? 2 : 1
        var bits: [UInt8] = []
        append(&bits, a, 28)
        append(&bits, ipa, 1)
        append(&bits, b, 28)
        append(&bits, ipb, 1)
        append(&bits, UInt32(g), 16)
        append(&bits, i3, 3)
        return bits
    }

    private static let endings = ["", "RRR", "RR73", "73"]

    static func packLongCall(_ text: String) -> [UInt8]? {
        let words = text.split(separator: " ").map(String.init)
        guard words.count == 2 || words.count == 3, let ending = endings.firstIndex(of: words.count == 3 ? words[2] : "") else { return nil }
        func hashed(_ word: String) -> UInt32? {
            word.hasPrefix("<") && word.hasSuffix(">") ? LongCall.hash(String(word.dropFirst().dropLast()), bits: 12) : nil
        }
        let isCQ = words[0] == "CQ", second = hashed(words[1])
        let hash = isCQ ? 0 : second ?? hashed(words[0])
        let call = second == nil ? words[1] : words[0]
        guard let hash, !isCQ || (second == nil && ending == 0), LongCall.isPlausible(call), let number = LongCall.number(call) else { return nil }
        var bits: [UInt8] = []
        append(&bits, hash, 12)
        append(&bits, UInt32(number >> 32), 26)
        append(&bits, UInt32(truncatingIfNeeded: number), 32)
        append(&bits, second == nil ? 0 : 1, 1)
        append(&bits, UInt32(ending), 2)
        append(&bits, isCQ ? 1 : 0, 1)
        append(&bits, 4, 3)
        return bits
    }

    /// "CQ nnn" (3 digits) or "CQ a[bcd]" (1 to 4 letters): value v, packed
    /// as 3 + v.
    static func cqModifier(_ word: String) -> UInt32? {
        let chars = Array(word)
        if chars.count == 3, chars.allSatisfy({ $0.isASCII && $0.isNumber }) { return UInt32(word) }
        if (1 ... 4).contains(chars.count), chars.allSatisfy({ $0 >= "A" && $0 <= "Z" }) {
            var m: UInt32 = 0
            for c in chars { m = 27 * m + UInt32(c.asciiValue! - 64) }
            return 1000 + m
        }
        return nil
    }

    static func pack28(_ call: String) -> (UInt32, UInt32)? {
        switch call {
        case "DE": return (0, 0)
        case "QRZ": return (1, 0)
        case "CQ": return (2, 0)
        default: break
        }
        if call.hasPrefix("CQ ") {
            guard let v = cqModifier(String(call.dropFirst(3))) else { return nil }
            return (3 + v, 0)
        }
        if call.hasPrefix("<"), call.hasSuffix(">") {
            return LongCall.hash(String(call.dropFirst().dropLast()), bits: 22).map { (ntokens + $0, 0) }
        }
        var base = call
        var ip: UInt32 = 0
        if call.hasSuffix("/R") || call.hasSuffix("/P") {
            base = String(call.dropLast(2))
            ip = 1
        }
        guard let n = packBasecall(base) else { return nil }
        return (ntokens + max22 + n, ip)
    }

    /// A standard call as six characters: [ 0-9A-Z][0-9A-Z][0-9][ A-Z]x3,
    /// with the digit in the third position.
    static func packBasecall(_ call: String) -> UInt32? {
        var c = Array(call)
        guard c.count >= 3 else { return nil }
        if call.hasPrefix("3DA0"), c.count > 4, c.count <= 7 {
            c = Array("3D0") + c[4...]
        } else if call.hasPrefix("3X"), c.count <= 7, c[2].isLetter {
            c = ["Q"] + c[2...]
        }
        var six = [Character](repeating: " ", count: 6)
        if c.count <= 6, c[2].isNumber {
            for (i, ch) in c.enumerated() { six[i] = ch }
        } else if c.count <= 5, c[1].isNumber {
            for (i, ch) in c.enumerated() { six[i + 1] = ch }
        } else {
            return nil
        }
        guard let i0 = alnumSpace.firstIndex(of: six[0]), let i1 = alnum.firstIndex(of: six[1]),
              let i2 = digits.firstIndex(of: six[2]), let i3 = lettersSpace.firstIndex(of: six[3]),
              let i4 = lettersSpace.firstIndex(of: six[4]), let i5 = lettersSpace.firstIndex(of: six[5]) else { return nil }
        var n = UInt32(i0)
        n = n * 36 + UInt32(i1)
        n = n * 10 + UInt32(i2)
        n = n * 27 + UInt32(i3)
        n = n * 27 + UInt32(i4)
        n = n * 27 + UInt32(i5)
        return n
    }

    /// g15 with the R flag as the top bit of 16.
    static func packGrid(_ extra: String) -> Int? {
        switch extra {
        case "": return maxGrid4 + 1
        case "RRR": return maxGrid4 + 2
        case "RR73": return maxGrid4 + 3
        case "73": return maxGrid4 + 4
        default: break
        }
        let c = Array(extra)
        if c.count == 4, ("A" ... "R").contains(c[0]), ("A" ... "R").contains(c[1]), c[2].isNumber, c[3].isNumber {
            let g = (Int(c[0].asciiValue! - 65) * 18 + Int(c[1].asciiValue! - 65)) * 100
                + Int(c[2].asciiValue! - 48) * 10 + Int(c[3].asciiValue! - 48)
            return g
        }
        var r = extra
        var flag = 0
        if r.hasPrefix("R") {
            r.removeFirst()
            flag = 0x8000
        }
        guard r.hasPrefix("+") || r.hasPrefix("-"), let dd = Int(r), (-30 ... 99).contains(dd) else { return nil }
        return (maxGrid4 + 35 + dd) | flag
    }

    static func packFreeText(_ text: String) throws -> [UInt8] {
        let chars = Array(text)
        guard chars.count <= 13 else { throw PackError.unsupported("free text is limited to 13 characters") }
        // 71-bit big number, base 42, held in 9 bytes.
        var b = [UInt8](repeating: 0, count: 9)
        for i in 0 ..< 13 {
            let ch: Character = i < chars.count ? chars[i] : " "
            guard let cid = full.firstIndex(of: ch) else { throw PackError.unsupported("character \(ch) is not in the FT8 alphabet") }
            var rem = UInt16(cid)
            for k in stride(from: 8, through: 0, by: -1) {
                rem += UInt16(b[k]) * 42
                b[k] = UInt8(rem & 0xFF)
                rem >>= 8
            }
        }
        // The low 71 bits of the 72 held, then n3 = 0 and i3 = 0.
        var bits: [UInt8] = []
        for byte in b { for k in stride(from: 7, through: 0, by: -1) { bits.append((byte >> UInt8(k)) & 1) } }
        bits.removeFirst()
        bits += [0, 0, 0, 0, 0, 0]
        return bits
    }

    static func append(_ bits: inout [UInt8], _ value: UInt32, _ width: Int) {
        for k in stride(from: width - 1, through: 0, by: -1) { bits.append(UInt8((value >> UInt32(k)) & 1)) }
    }

    static func read(_ bits: [UInt8], _ start: Int, _ width: Int) -> UInt32 {
        var v: UInt32 = 0
        for k in start ..< start + width { v = v << 1 | UInt32(bits[k]) }
        return v
    }

    // MARK: - Unpacking

    public static func unpack(_ bits: [UInt8]) -> Decoded? {
        guard bits.count == FT8Codec.messageBits else { return nil }
        let i3 = Int(read(bits, 74, 3))
        switch i3 {
        case 0:
            let n3 = Int(read(bits, 71, 3))
            if n3 == 0, let text = unpackFreeText(bits) {
                return Decoded(text: text, i3: 0, n3: 0, fields: ["type": "free text"])
            }
            return Decoded(text: "<i3=0 n3=\(n3) message>", i3: 0, n3: n3, fields: ["type": "unsupported", "bits": hex(bits)])
        case 1, 2:
            return unpackStandard(bits, i3: i3)
        case 4:
            if let message = unpackLongCall(bits) { return message }
            fallthrough
        default:
            return Decoded(text: "<i3=\(i3) message>", i3: i3, n3: nil, fields: ["type": "unsupported", "bits": hex(bits)])
        }
    }

    /// h12 c58 h1 r2 c1: a hashed call, one in full, which of them is first,
    /// how it ends, and whether it is a CQ.
    static func unpackLongCall(_ bits: [UInt8]) -> Decoded? {
        guard let call = LongCall.call(UInt64(read(bits, 12, 26)) << 32 | UInt64(read(bits, 38, 32))) else { return nil }
        var fields = ["type": "long call", "call1": "CQ", "call2": call, "bits": hex(bits)]
        if read(bits, 73, 1) == 1 { return Decoded(text: "CQ " + call, i3: 4, n3: nil, fields: fields) }
        let hashIsSecond = read(bits, 70, 1) == 1
        fields["call1"] = hashIsSecond ? call : unknownCall
        fields["call2"] = hashIsSecond ? unknownCall : call
        fields[hashIsSecond ? "hash2" : "hash1"] = String(read(bits, 0, 12))
        fields["hashBits"] = "12"
        let text = [fields["call1"]!, fields["call2"]!, endings[Int(read(bits, 71, 2))]].filter { !$0.isEmpty }.joined(separator: " ")
        return Decoded(text: text, i3: 4, n3: nil, fields: fields)
    }

    static func unpackStandard(_ bits: [UInt8], i3: Int) -> Decoded? {
        guard var a = unpack28(read(bits, 0, 28)), var b = unpack28(read(bits, 29, 28)) else { return nil }
        let suffix = i3 == 1 ? "/R" : "/P"
        if read(bits, 28, 1) == 1 { a += suffix }
        if read(bits, 57, 1) == 1 { b += suffix }
        let r = read(bits, 58, 1) == 1
        let g = Int(read(bits, 59, 15))
        var extra = ""
        var fields: [String: String] = ["type": "standard", "call1": a, "call2": b]
        // A long call is sent as a hash, which HashedCalls may put a name to.
        for (n, start) in [("1", 0), ("2", 29)] {
            let value = read(bits, start, 28)
            guard value >= ntokens, value < ntokens + max22 else { continue }
            fields["hash" + n] = String(value - ntokens)
            fields["hashBits"] = "22"
            fields["bits"] = hex(bits)
        }
        if g <= maxGrid4 {
            let grid = String([Character(UnicodeScalar(65 + g / 1800)!), Character(UnicodeScalar(65 + g / 100 % 18)!),
                               Character(UnicodeScalar(48 + g / 10 % 10)!), Character(UnicodeScalar(48 + g % 10)!)])
            extra = (r ? "R " : "") + grid
            fields["grid"] = grid
        } else {
            switch g - maxGrid4 {
            case 1: extra = ""
            case 2: extra = "RRR"
            case 3: extra = "RR73"
            case 4: extra = "73"
            default:
                let dd = g - maxGrid4 - 35
                let report = (dd >= 0 ? "+" : "-") + String(format: "%02d", abs(dd))
                extra = (r ? "R" : "") + report
                fields["report"] = report
            }
        }
        let text = [a, b, extra].filter { !$0.isEmpty }.joined(separator: " ")
        return Decoded(text: text, i3: i3, n3: nil, fields: fields)
    }

    static func unpack28(_ n: UInt32) -> String? {
        if n < ntokens {
            if n == 0 { return "DE" }
            if n == 1 { return "QRZ" }
            if n == 2 { return "CQ" }
            if n <= 1002 { return "CQ " + String(format: "%03d", n - 3) }
            if n <= 532_443 {
                var v = n - 1003
                var s: [Character] = []
                for _ in 0 ..< 4 {
                    s.insert(lettersSpace[Int(v % 27)], at: 0)
                    v /= 27
                }
                return "CQ " + String(s).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
        let m = n - ntokens
        if m < max22 { return unknownCall }
        var v = m - max22
        var c = [Character](repeating: " ", count: 6)
        c[5] = lettersSpace[Int(v % 27)]; v /= 27
        c[4] = lettersSpace[Int(v % 27)]; v /= 27
        c[3] = lettersSpace[Int(v % 27)]; v /= 27
        c[2] = digits[Int(v % 10)]; v /= 10
        c[1] = alnum[Int(v % 36)]; v /= 36
        guard Int(v) < alnumSpace.count else { return nil }
        c[0] = alnumSpace[Int(v)]
        var call = String(c).trimmingCharacters(in: .whitespaces)
        if call.hasPrefix("3D0"), c[3] != " " { call = "3DA0" + call.dropFirst(3) }
        else if c[0] == "Q", c[1].isLetter { call = "3X" + call.dropFirst(1) }
        return call.count >= 3 ? call : nil
    }

    static func unpackFreeText(_ bits: [UInt8]) -> String? {
        // 71 bits as a big number, base 42, 13 characters.
        var b = [UInt8](repeating: 0, count: 9)
        let padded: [UInt8] = [0] + Array(bits[0 ..< 71])
        for i in 0 ..< 9 {
            var byte: UInt8 = 0
            for k in 0 ..< 8 { byte = byte << 1 | padded[i * 8 + k] }
            b[i] = byte
        }
        var chars = [Character](repeating: " ", count: 13)
        for i in stride(from: 12, through: 0, by: -1) {
            var rem: UInt16 = 0
            for k in 0 ..< 9 {
                rem = (rem << 8) | UInt16(b[k])
                b[k] = UInt8(rem / 42)
                rem %= 42
            }
            chars[i] = full[Int(rem)]
        }
        let text = String(chars).trimmingCharacters(in: .whitespaces)
        return text
    }

    static func hex(_ bits: [UInt8]) -> String {
        var s = ""
        var v = 0
        var n = 0
        for b in bits {
            v = v << 1 | Int(b)
            n += 1
            if n == 4 { s += String(v, radix: 16); v = 0; n = 0 }
        }
        if n > 0 { s += String(v << (4 - n), radix: 16) }
        return s
    }
}
