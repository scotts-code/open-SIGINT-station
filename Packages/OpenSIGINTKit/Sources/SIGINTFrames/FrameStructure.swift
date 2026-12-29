// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure

/// One burst's bits after the line decoding chain.
public struct FrameMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public var index: Int
    /// Channel samples of the burst.
    public var start: Int
    public var end: Int
    public var chipCount: Int
    public var bits: [Bool]
    public var codeErrors: Int
    public var patternMissing: Bool

    public init(index: Int, start: Int, end: Int, chipCount: Int, bits: [Bool], codeErrors: Int = 0, patternMissing: Bool = false) {
        self.index = index
        self.start = start
        self.end = end
        self.chipCount = chipCount
        self.bits = bits
        self.codeErrors = codeErrors
        self.patternMissing = patternMissing
    }
}

/// Copies of one packet: identical bits sent close together.
public struct PacketGroup: Sendable, Equatable {
    /// Indexes into the message list.
    public var messages: [Int]
}

/// The structure of a set of frames: things that can be measured about a
/// data link without reading what the payload means. Preamble, sync word,
/// length, repeats and timing are externals of the link, in the same way
/// pulse width and PRI are externals of a radar.
public struct FrameStructure: Sendable, Equatable {
    /// Alternating bits at the start, typical over the messages (0 when
    /// fewer than 8).
    public var preambleBits: Int
    /// Bits every message shares right after its preamble (at most 32),
    /// the likely sync word. Empty with fewer than two messages.
    public var commonStart: [Bool]
    /// Frame lengths in bits, most common first, with how many messages
    /// had each.
    public var lengths: [(bits: Int, count: Int)]
    public var groups: [PacketGroup]
    /// Mean copies per packet.
    public var copiesPerPacket: Double
    /// Silence between copies of one packet.
    public var copyGap: Parameter
    /// Start of one packet to the next.
    public var packetInterval: Parameter
    /// Burst length (one copy).
    public var burstDuration: Parameter

    public static func == (a: FrameStructure, b: FrameStructure) -> Bool {
        a.preambleBits == b.preambleBits && a.commonStart == b.commonStart && a.lengths.map(\.bits) == b.lengths.map(\.bits)
            && a.lengths.map(\.count) == b.lengths.map(\.count) && a.groups == b.groups && a.copiesPerPacket == b.copiesPerPacket
            && a.copyGap == b.copyGap && a.packetInterval == b.packetInterval && a.burstDuration == b.burstDuration
    }

    public static func analyze(_ messages: [FrameMessage], sampleRate: Double) -> FrameStructure {
        let preambles = messages.map { preambleLength($0.bits) }
        let preamble = preambles.isEmpty ? 0 : FloatStats.percentile(preambles, 0.5)

        var common: [Bool] = []
        let tails = messages.filter { !$0.bits.isEmpty }.map { Array($0.bits.dropFirst(preambleLength($0.bits))) }
        if tails.count >= 2 {
            let limit = min(32, tails.map(\.count).min() ?? 0)
            for i in 0..<limit {
                let bit = tails[0][i]
                guard tails.allSatisfy({ $0[i] == bit }) else { break }
                common.append(bit)
            }
        }

        var counts: [Int: Int] = [:]
        for m in messages { counts[m.bits.count, default: 0] += 1 }
        let lengths = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }.map { (bits: $0.key, count: $0.value) }

        // Group identical copies sent within three burst lengths of each other.
        var groups: [PacketGroup] = []
        for (i, m) in messages.enumerated() {
            if let last = groups.last, let j = last.messages.last {
                let previous = messages[j]
                let gap = m.start - previous.end
                if previous.bits == m.bits, !m.bits.isEmpty, gap >= 0, gap <= 3 * max(previous.end - previous.start, 1) {
                    groups[groups.count - 1].messages.append(i)
                    continue
                }
            }
            groups.append(PacketGroup(messages: [i]))
        }
        var copyGaps: [Double] = []
        for g in groups where g.messages.count > 1 {
            for k in 1..<g.messages.count {
                copyGaps.append(Double(messages[g.messages[k]].start - messages[g.messages[k - 1]].end) / sampleRate)
            }
        }
        var intervals: [Double] = []
        for k in groups.indices.dropFirst() {
            intervals.append(Double(messages[groups[k].messages[0]].start - messages[groups[k - 1].messages[0]].start) / sampleRate)
        }
        let durations = messages.map { Double($0.end - $0.start) / sampleRate }
        return FrameStructure(
            preambleBits: preamble, commonStart: common, lengths: lengths, groups: groups,
            copiesPerPacket: groups.isEmpty ? 0 : Double(messages.count) / Double(groups.count),
            copyGap: timing(copyGaps, sampleRate: sampleRate, missing: "no packet was sent more than once"),
            packetInterval: timing(intervals, sampleRate: sampleRate, missing: "fewer than two packets"),
            burstDuration: timing(durations, sampleRate: sampleRate, missing: "no bursts")
        )
    }

    /// Mean with its standard error; one value gets the sample-time
    /// resolution (1/sqrt(12) of a sample, for each of two edges).
    static func timing(_ values: [Double], sampleRate: Double, missing: String) -> Parameter {
        guard !values.isEmpty else { return .notMeasured(reason: missing) }
        let quantization = (2.0 / 12.0).squareRoot() / sampleRate
        let mean = Statistics.mean(values)
        let u = values.count > 1 ? max(Statistics.standardError(values), quantization / Double(values.count).squareRoot()) : quantization
        return .measured(MeasuredValue(mean, uncertainty: u, unit: .seconds))
    }

    /// Length of the alternating run at the start of `bits` (0 below 8).
    static func preambleLength(_ bits: [Bool]) -> Int {
        guard bits.count >= 2 else { return 0 }
        var n = 1
        while n < bits.count, bits[n] != bits[n - 1] { n += 1 }
        return n >= 8 ? n : 0
    }
}

/// A CRC placement that holds for a set of messages.
public struct CRCMatch: Sendable, Equatable, Identifiable {
    public var id: String { "\(parameters.name)@\(dataStart)" }
    public var parameters: CRCParameters
    /// Bit where the covered data starts; it ends where the CRC starts, at
    /// the end of the message.
    public var dataStart: Int
    /// Messages it was checked on, and how many of them are different.
    public var messages: Int
    public var distinctMessages: Int
    /// Rough odds that a match this good is luck: the placements tried
    /// times 2^-(width x distinct messages).
    public var chanceOfLuck: Double
}

/// Checks and searches for CRCs at the end of frames, using the catalogue
/// presets in `CRCParameters` (the URH idea of verifying demodulation with
/// a checksum, written from the CRC definitions).
public enum CRCSearch {
    /// Whether `bits` end with the CRC of `bits[dataStart ..< count - width]`.
    public static func check(_ parameters: CRCParameters, bits: [Bool], dataStart: Int) -> Bool {
        let end = bits.count - parameters.width
        guard dataStart >= 0, end > dataStart else { return false }
        guard let value = parameters.compute(bits: Array(bits[dataStart..<end])) else { return false }
        return Array(bits[end...]) == parameters.bits(of: value)
    }

    /// Every preset and data start (each whole byte back from the CRC, and
    /// `extraStarts`) that holds for every message. Messages of different
    /// lengths are fine: starts count from the message start.
    public static func search(_ messages: [[Bool]], presets: [CRCParameters] = CRCParameters.presets, extraStarts: [Int] = []) -> [CRCMatch] {
        let usable = messages.filter { !$0.isEmpty }
        guard !usable.isEmpty, let shortest = usable.map(\.count).min() else { return [] }
        let distinct = Set(usable.map(\.bitString)).count
        var matches: [CRCMatch] = []
        var tried = 0
        var candidates: [(CRCParameters, Int)] = []
        for preset in presets {
            let end = shortest - preset.width
            guard end > 0 else { continue }
            var starts = Set(extraStarts.filter { $0 >= 0 && $0 < end })
            var s = end - 8
            while s >= 0 { starts.insert(s); s -= 8 }
            if !preset.reflectIn { starts.insert(0) }
            for start in starts.sorted() {
                if preset.reflectIn && (end - start) % 8 != 0 { continue }
                candidates.append((preset, start))
            }
        }
        tried = candidates.count
        for (preset, start) in candidates where usable.allSatisfy({ check(preset, bits: $0, dataStart: start) }) {
            let luck = Double(tried) * pow(2, -Double(preset.width * distinct))
            matches.append(CRCMatch(parameters: preset, dataStart: start, messages: usable.count, distinctMessages: distinct,
                                    chanceOfLuck: min(1, luck)))
        }
        return matches.sorted { $0.chanceOfLuck != $1.chanceOfLuck ? $0.chanceOfLuck < $1.chanceOfLuck : $0.dataStart < $1.dataStart }
    }
}
