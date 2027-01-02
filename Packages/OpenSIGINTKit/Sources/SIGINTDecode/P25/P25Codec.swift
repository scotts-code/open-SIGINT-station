// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The layers of a P25 Phase 1 signal (TIA-102.BAAA) that say who is
/// talking and how the voice is protected. The voice frames are skipped.
enum P25Codec {
    static let sync = BitField.bits(0x5575_F5FF_77FF, count: 48)
    /// After every 70 bits, counted from the sync, come two status bits.
    static let statusPeriod = 72
    /// Sync and network identifier, without status bits.
    static let headBits = 112

    /// What a frame holds, as its data unit identifier says.
    enum Unit: UInt8, CaseIterable {
        case header = 0x0, terminator = 0x3, voice1 = 0x5, control = 0x7, voice2 = 0xA, data = 0xC, terminatorWithControl = 0xF

        /// Symbols on the air that hold what is read here.
        var symbols: Int {
            switch self {
            case .header: 396
            case .voice1, .voice2: 864
            default: 57
            }
        }
    }

    static func withoutStatus<T>(_ bits: [T]) -> [T] { bits.enumerated().filter { $0.offset % statusPeriod < 70 }.map(\.element) }

    static func withStatus(_ bits: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for start in stride(from: 0, to: bits.count, by: 70) {
            let part = bits[start ..< min(start + 70, bits.count)]
            out += part
            if part.count == 70 { out += [1, 0] }  // "unknown", which a portable radio sends
        }
        return out
    }

    // MARK: Network identifier

    /// 12 bits of network access code and 4 of unit, in a BCH (63,16) code and a last 0.
    static func identifier(nac: UInt16, unit: Unit) -> UInt64 {
        let data = UInt64(nac & 0xFFF) << 4 | UInt64(unit.rawValue)
        let generator: UInt64 = 0o6331141367235453
        var rest = data << 47
        for i in stride(from: 62, through: 47, by: -1) where rest >> UInt64(i) & 1 == 1 { rest ^= generator << UInt64(i - 47) }
        return (data << 47 | rest) << 1
    }

    private static let identifiers: [(word: UInt64, nac: UInt16, unit: Unit)] = Unit.allCases.flatMap { unit in
        (0 ..< 4_096).map { (identifier(nac: $0, unit: unit), $0, unit) }
    }

    /// The code can put 11 wrong bits right; past 8 noise would pass too often.
    static func readIdentifier(_ word: UInt64) -> (nac: UInt16, unit: Unit, errors: Int)? {
        // Mostly the first 16 bits are right, and then there is no need to search.
        if let unit = Unit(rawValue: UInt8(word >> 48 & 0xF)) {
            let nac = UInt16(word >> 52), errors = (identifier(nac: nac, unit: unit) ^ word).nonzeroBitCount
            if errors <= 8 { return (nac, unit, errors) }
        }
        for entry in identifiers {
            let errors = (entry.word ^ word).nonzeroBitCount
            if errors <= 8 { return (entry.nac, entry.unit, errors) }
        }
        return nil
    }

    // MARK: Inner codes, 6 bits a word

    /// Header words: Golay (18,6).
    static func golay(_ data: UInt8) -> [UInt8] { BitField.bits(UInt64(GolayC75.encode(UInt32(data))), count: 18) }

    /// Voice frame words: Hamming (10,6).
    static func hamming(_ data: UInt8) -> [UInt8] {
        let rows: [UInt64] = [0b1110, 0b1101, 0b1011, 0b0111, 0b0011, 0b1100]
        var check: UInt64 = 0
        for i in 0 ..< 6 where data >> UInt8(5 - i) & 1 == 1 { check ^= rows[i] }
        return BitField.bits(UInt64(data) << 4 | check, count: 10)
    }

    private static let golayWords: [[Float]] = (0 ..< 64).map { golay($0).map { $0 == 1 ? 1 : -1 } }
    private static let hammingWords: [[Float]] = (0 ..< 64).map { hamming($0).map { $0 == 1 ? 1 : -1 } }

    /// The header's 36 words, from a frame without its status bits.
    static func headerWords(_ soft: [Float]) -> [UInt8]? {
        guard soft.count >= headBits + 36 * 18 else { return nil }
        return (0 ..< 36).map { BitField.closest(soft[(headBits + 18 * $0) ..< (headBits + 18 * $0 + 18)], in: golayWords) }
    }

    /// Where a voice frame's 24 words start: two frames of voice come first,
    /// then four words before each further one.
    static let voiceWordStarts: [Int] = (0 ..< 24).map { headBits + 288 + $0 / 4 * 184 + $0 % 4 * 10 }

    static func voiceWords(_ soft: [Float]) -> [UInt8]? {
        guard soft.count >= voiceWordStarts[23] + 10 else { return nil }
        return voiceWordStarts.map { BitField.closest(soft[$0 ..< $0 + 10], in: hammingWords) }
    }

    /// The bits of `count` words.
    static func bytes(_ words: some Sequence<UInt8>) -> [UInt8] { BitField.bytes(words.flatMap { BitField.bits(UInt64($0), count: 6) }) }

    static func words(_ bytes: [UInt8]) -> [UInt8] {
        let bits = bytes.flatMap { BitField.bits(UInt64($0), count: 8) }
        return stride(from: 0, to: bits.count - 5, by: 6).map { UInt8(BitField.value(bits[$0 ..< $0 + 6])) }
    }

    // MARK: Contents

    /// How the voice is protected, as the header and every second voice frame say.
    struct Protection: Equatable {
        /// The message indicator, 9 bytes.
        var startingValue: [UInt8]
        var cipher: UInt8
        var key: UInt16

        static let clear: UInt8 = 0x80

        init(startingValue: [UInt8], cipher: UInt8, key: UInt16) {
            self.startingValue = startingValue
            self.cipher = cipher
            self.key = key
        }

        /// From an encryption sync: 9 bytes, cipher, key.
        init(sync bytes: [UInt8]) {
            self.init(startingValue: Array(bytes[0 ..< 9]), cipher: bytes[9], key: UInt16(bytes[10]) << 8 | UInt16(bytes[11]))
        }

        /// Only the ones that are certain; the others are shown by number.
        var cipherName: String? {
            switch cipher {
            case 0x81: "DES-OFB"
            case 0x83: "Triple DES"
            case 0x84: "AES-256"
            case 0x85: "AES-128"
            case 0xAA: "RC4 (ADP)"
            default: nil
            }
        }
    }

    /// Who talks to whom, from a voice frame's link control.
    struct Call: Equatable {
        enum Target: Equatable {
            case group(Int), radio(Int)
        }

        var target: Target
        /// 0: not given.
        var radio: Int
        var emergency: Bool

        init(target: Target, radio: Int, emergency: Bool) {
            self.target = target
            self.radio = radio
            self.emergency = emergency
        }

        /// From 9 bytes of link control. nil when it says something else, is
        /// itself encrypted, or is a maker's own.
        init?(linkControl b: [UInt8]) {
            func number(_ range: Range<Int>) -> Int { b[range].reduce(0) { $0 << 8 | Int($1) } }
            let maker = b[1]
            // 0x90 sends groups of talkgroups in the same places, its options are its own.
            guard maker <= 1 || maker == 0x90 && b[0] == 0 else { return nil }
            switch b[0] {
            case 0x00: self.init(target: .group(number(4 ..< 6)), radio: number(6 ..< 9), emergency: maker <= 1 && b[2] & 0x80 != 0)
            case 0x03: self.init(target: .radio(number(3 ..< 6)), radio: number(6 ..< 9), emergency: b[2] & 0x80 != 0)
            default: return nil
            }
        }

        var linkControl: [UInt8] {
            func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0 ..< count).map { UInt8(value >> (8 * (count - 1 - $0)) & 0xFF) } }
            let options: UInt8 = emergency ? 0x80 : 0
            switch target {
            case let .group(group): return [0, 0, options, 0] + bytes(group, 2) + bytes(radio, 3)
            case let .radio(other): return [3, 0, options] + bytes(other, 3) + bytes(radio, 3)
            }
        }
    }
}

/// The Reed-Solomon codes over GF(64) (x^6 + x + 1, roots 2^1 on) around
/// P25's 6-bit words. Words are in the order sent, check words last.
enum P25ReedSolomon {
    private static let tables: (exp: [UInt8], log: [Int]) = {
        var exp = [UInt8](repeating: 0, count: 126), log = [Int](repeating: 0, count: 64)
        var x = 1
        for i in 0 ..< 63 {
            exp[i] = UInt8(x)
            exp[i + 63] = UInt8(x)
            log[x] = i
            x <<= 1
            if x > 63 { x ^= 0x43 }
        }
        return (exp, log)
    }()

    private static func times(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.exp[tables.log[Int(a)] + tables.log[Int(b)]]
    }

    /// a divided by b, which is not 0.
    private static func over(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 ? 0 : tables.exp[tables.log[Int(a)] + 63 - tables.log[Int(b)]]
    }

    /// `p` has rising powers.
    private static func value(_ p: [UInt8], at x: UInt8) -> UInt8 { p.reversed().reduce(0) { times($0, x) ^ $1 } }

    /// The message with its check words.
    static func encode(_ message: [UInt8], check: Int) -> [UInt8] {
        var g: [UInt8] = [1]  // falling powers
        for i in 1 ... check {
            var next = g + [0]
            for (k, c) in g.enumerated() { next[k + 1] ^= times(c, tables.exp[i]) }
            g = next
        }
        var rest = message + [UInt8](repeating: 0, count: check)
        for i in message.indices {
            let lead = rest[i]
            for k in 0 ... check { rest[i + k] ^= times(lead, g[k]) }
        }
        return message + rest.suffix(check)
    }

    /// Puts a word right. Returns how many 6-bit words were wrong, or nil when too many are.
    static func correct(_ sent: inout [UInt8], check: Int) -> Int? {
        var word = Array(sent.reversed())
        func syndromes() -> [UInt8] { (1 ... check).map { value(word, at: tables.exp[$0]) } }
        let s = syndromes()
        guard s.contains(where: { $0 != 0 }) else { return 0 }
        // Berlekamp-Massey: the shortest recurrence the syndromes follow.
        var locator: [UInt8] = [1], before: [UInt8] = [1]
        var errors = 0, gap = 1
        var last: UInt8 = 1
        for n in 0 ..< check {
            var miss = s[n]
            for i in 1 ..< max(2, locator.count) where i <= errors && i < locator.count { miss ^= times(locator[i], s[n - i]) }
            guard miss != 0 else {
                gap += 1
                continue
            }
            let scale = over(miss, last)
            var next = locator + [UInt8](repeating: 0, count: max(0, before.count + gap - locator.count))
            for (i, c) in before.enumerated() { next[i + gap] ^= times(scale, c) }
            if 2 * errors <= n {
                before = locator
                last = miss
                errors = n + 1 - errors
                gap = 1
            } else {
                gap += 1
            }
            locator = next
        }
        guard errors <= check / 2 else { return nil }
        var evaluator = [UInt8](repeating: 0, count: check)
        for i in 0 ..< check {
            for j in 0 ... i where j < locator.count { evaluator[i] ^= times(locator[j], s[i - j]) }
        }
        var slope = [UInt8](repeating: 0, count: locator.count)
        for i in stride(from: 1, to: locator.count, by: 2) { slope[i - 1] = locator[i] }
        var found = 0
        for place in word.indices {
            let inverse = tables.exp[(63 - place) % 63]
            guard value(locator, at: inverse) == 0 else { continue }
            let bottom = value(slope, at: inverse)
            guard bottom != 0 else { return nil }
            word[place] ^= over(value(evaluator, at: inverse), bottom)
            found += 1
        }
        guard found == errors, syndromes().allSatisfy({ $0 == 0 }) else { return nil }
        sent = word.reversed()
        return found
    }
}
