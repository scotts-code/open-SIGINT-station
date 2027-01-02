// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Any two-tone signal (2-tone FSK): its shift, its speed and its raw bits,
/// and the name of the system when the bits hold a published sync pattern.
///
/// It gives no text. Encrypted systems are recognized by what they send in
/// the clear for timing, and named; nothing is decrypted.
public struct FSKDecoder: SignalDecoder {
    public static let id = "fsk"
    /// Id of the decoder for live use, which tells only what is new.
    public static let liveID = "fsk-live"
    /// Seconds of signal a live decoder looks at each time: enough to find
    /// the sync pattern of a 50 baud fleet broadcast.
    public static let liveSeconds = 30.0
    /// Seconds searched while no signal is known.
    static let searchSeconds = 12.0

    public let descriptor: DecoderDescriptor
    let isLive: Bool

    /// Most signals read at once, clearest first.
    static let maximumSignals = 4
    /// Lines of bits in one message, and messages of bits for one signal.
    static let linesInMessage = 16, mostMessages = 25
    /// Groups of bits in a line, when no frame is known.
    static let bitsInLine = 32

    /// - Parameter live: reads the clearest signal only, and goes on where
    ///   the window before ended.
    public init(live: Bool = false) {
        isLive = live
        descriptor = DecoderDescriptor(
            id: live ? Self.liveID : Self.id, name: "FSK", modes: ["fsk"], minimumSampleRate: 500,
            summary: "Any two-tone FSK signal: shift, speed and raw bits, and the name of known sync patterns"
        )
    }

    /// Whether a live decoder found a signal in its last window.
    public static func isFollowing(_ memory: DecoderMemory) -> Bool { (memory.state as? Following)?.reading != nil }

    /// What a live decoder keeps from one window to the next.
    private final class Following {
        var reading: FSKReading?
        /// What the reading's tones are counted from, hertz.
        var centerHz = 0.0
        /// Seconds of signal the search that found it had.
        var searched = 0.0
        /// The signal as last described.
        var told: (centerHz: Double, shiftHz: Double, what: String)?
        var found: FSKProtocol?
        /// End of the last bit listed, seconds since 1970.
        var listedTo = -Double.infinity
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        guard isLive else {
            let reader = reader(input, fc)
            return reader.signals(limit: Self.maximumSignals).flatMap { reading -> [DecodedMessage] in
                let found = examine(reading, input)
                return [summary(reading, found, fc)] + (found.showsBits ? lines(reading, found.structure, fc, from: -.infinity, to: .infinity).messages : [])
            }
        }
        let following = input.memory?.state as? Following ?? Following()
        var input = input
        // Less of a wide band, which holds more to search.
        let most = Int(max(8, min(Self.searchSeconds, 250_000 / input.block.sampleRate)) * input.block.sampleRate), extra = input.block.count - most
        if following.reading == nil, extra > 0 {
            // While there is nothing to follow, the newest signal will do.
            input.block.samples.removeFirst(2 * extra)
            input.startTime = input.startTime.map { $0 + Double(extra) / input.block.sampleRate }
        }
        let reader = reader(input, fc)
        input.memory?.state = following
        let start = input.startTime ?? 0, held = Double(input.block.count) / input.block.sampleRate
        // With much more signal than last time, a search may find it better.
        let known = held < 1.4 * following.searched ? following.reading?.moved(by: following.centerHz - fc) : nil
        // A weak signal is not known well from a few seconds.
        guard let reading = reader.signals(limit: 1, known: known).first, held > 7.5 || reading.bits.count > 1_000 else {
            following.reading = nil
            return []
        }
        if known == nil { following.searched = held }
        // The same signal keeps its name when a window happens to hold too little of its pattern.
        let isSame = following.reading.map { abs($0.centerHz + following.centerHz - reading.centerHz - fc) < 20 + 0.1 * reading.shiftHz } ?? false
        following.reading = reading
        following.centerHz = fc
        var found = examine(reading, input)
        if !isSame { following.found = nil }
        if found.name == nil, let before = following.found { found.structure.found = before }
        following.found = found.structure.found
        var out: [DecodedMessage] = []
        let now = (centerHz: reading.centerHz + fc, shiftHz: reading.shiftHz, what: Self.speed(reading.baud) + " " + (found.name ?? ""))
        let isTold = following.told.map { $0.what == now.what && abs($0.centerHz - now.centerHz) < 50 && abs($0.shiftHz - now.shiftHz) < 0.03 * now.shiftHz } ?? false
        if !isTold || !isSame {
            following.told = now
            out.append(summary(reading, found, fc))
        }
        if found.showsBits {
            // The levels are not settled at the very end.
            let new = lines(reading, found.structure, fc, from: following.listedTo - start, to: input.memory?.isLast == true ? .infinity : held - 0.3)
            out += new.messages
            if let end = new.end { following.listedTo = start + end }
        }
        return out
    }

    private func reader(_ input: DecoderInput, _ fc: Double) -> FSKReader {
        FSKReader(iq: input.block.samples, sampleRate: input.block.sampleRate, lower: input.lowerHz - fc, upper: input.upperHz - fc)
    }

    // MARK: What it is

    private struct Finding {
        var structure: FSKStructure
        /// Speed of readable teletype text in it.
        var teletypeBaud: String?

        var name: String? { teletypeBaud != nil ? "RTTY" : structure.found?.name }
        var showsBits: Bool { teletypeBaud == nil && structure.found?.showsBits != false }
    }

    private func examine(_ reading: FSKReading, _ input: DecoderInput) -> Finding {
        var out = Finding(structure: FSKPatterns.examine(reading.bits, baud: reading.baud))
        // Teletype text has its own decoder; say so instead of listing half bits.
        if out.structure.found == nil, 40 ... 210 ~= reading.baud, reading.shiftHz < 900, let fc = input.block.centerFrequency {
            var tight = input
            tight.lowerHz = max(input.lowerHz, fc + reading.lowerHz - 150)
            tight.upperHz = min(input.upperHz, fc + reading.upperHz + 150)
            // Its clock is that of its elements, or of half elements with a stop of one and a half.
            if let baud = RTTYDecoder().read(tight).first?.fields["baud"], let speed = Double(baud),
               [1, 2].contains(where: { abs((reading.clockBaud ?? reading.baud) / speed - $0) < 0.03 }) { out.teletypeBaud = baud }
        }
        return out
    }

    /// A speed as it is usually written, when it is within 0.3% of a usual one.
    static func speed(_ baud: Double) -> String {
        let usual = FSKClock.usual.first { abs($0 - baud) < 3e-3 * $0 }
        let shown = usual ?? baud
        return shown == shown.rounded() ? String(Int(shown)) : String(format: shown < 100 ? "%.2f" : "%.1f", shown)
    }

    /// Shifts in common use, hertz.
    private static let usualShifts = [85.0, 170, 200, 400, 425, 450, 850]

    /// A usual shift when it is as good as that, or the one measured.
    static func shift(_ hz: Double) -> Double { usualShifts.first { abs($0 - hz) < max(1, 0.004 * $0) } ?? hz.rounded() }

    private static func hertz(_ hz: Double) -> String { hz < 10_000 ? "\(Int(hz.rounded())) Hz" : String(format: "%.1f kHz", hz / 1_000) }

    private func fields(_ reading: FSKReading, _ found: FSKStructure, kind: String) -> [String: String] {
        var out = ["kind": kind, "modulation": "FSK", "order": "2", "shift": String(format: "%.0f", Self.shift(reading.shiftHz)),
                   "baud": Self.speed(reading.clockBaud ?? reading.baud)]
        if reading.clockBaud != nil { out["dataBaud"] = Self.speed(reading.baud) }
        if let found = found.found { out["protocol"] = found.rawValue }
        return out
    }

    private func summary(_ reading: FSKReading, _ found: Finding, _ fc: Double) -> DecodedMessage {
        let structure = found.structure
        var all = fields(reading, structure, kind: "summary")
        if let baud = found.teletypeBaud { all["baud"] = baud }
        var text = "2-tone FSK, " + Self.hertz(Self.shift(reading.shiftHz)) + " shift, " + (all["baud"] ?? "") + " baud"
        if let data = all["dataBaud"] { text += " carrying \(data) baud data" }
        if found.teletypeBaud != nil {
            all["protocol"] = "rtty"
            text += ": RTTY. Use the RTTY decoder to read its text."
        } else if let known = structure.found {
            text += ": \(known.name). \(known.explanation)"
        } else {
            text += ". No known pattern in its bits, so the system is unknown."
            if let after = structure.repeatsAfter {
                text += " The same \(after) bits repeat."
            } else if let frame = structure.frame {
                text += " One bit in every \(frame) is always the same, as in a frame of \(frame) bits."
            }
        }
        return DecodedMessage(decoderID: descriptor.id, timeOffset: reading.start, frequencyHz: fc + reading.centerHz, snrDB: reading.snrDB, text: text, fields: all)
    }

    // MARK: The bits

    /// The bits between two times, as whole lines: 1 for the upper tone, 0 for
    /// the lower one, and ? where it cannot be told.
    private func lines(_ reading: FSKReading, _ structure: FSKStructure, _ fc: Double, from: Double,
                       to: Double) -> (messages: [DecodedMessage], end: Double?) {
        let group = structure.frame.map { $0 <= 32 ? $0 : 8 } ?? 8
        let length = group * max(1, Self.bitsInLine / group)
        // Lines begin at a frame, counted from the start of the bits.
        let first = reading.bits.indices.first { reading.time(ofBit: $0) > from - 0.5 / reading.baud } ?? reading.bits.count
        var place = first
        if structure.frame != nil {
            // The next frame, or the one that began a bit ago.
            place += ((structure.frameStart - first) % group + group) % group
            if place == first + group - 1, first > 0 { place = first - 1 }
        }
        var all: [(start: Int, text: String)] = []
        while place < reading.bits.count {
            let end = min(place + length, reading.bits.count)
            // Live, the rest of a line waits for the next window.
            guard end - place == length && reading.time(ofBit: end) <= to || to == .infinity else { break }
            let bits = reading.bits[place ..< end].map { abs($0) < FSKReading.least ? "?" : $0 > 0 ? "1" : "0" }
            let groups = stride(from: 0, to: bits.count, by: group).map { bits[$0 ..< min($0 + group, bits.count)].joined() }
            all.append((place, groups.joined(separator: " ")))
            place = end
        }
        guard !all.isEmpty else { return ([], nil) }
        let most = Self.linesInMessage * (isLive ? 3 : Self.mostMessages)
        let shown = all.prefix(most), missing = all.count - shown.count
        var out: [DecodedMessage] = []
        for i in stride(from: 0, to: shown.count, by: Self.linesInMessage) {
            let part = shown[i ..< min(i + Self.linesInMessage, shown.count)]
            var text = part.map(\.text).joined(separator: "\n")
            if missing > 0, i + Self.linesInMessage >= shown.count { text += "\n(\(missing * length) more bits are not listed)" }
            var fields = fields(reading, structure, kind: "bits")
            let bits = part.reduce(0) { $0 + $1.text.filter { $0 != " " }.count }
            // Length in seconds, as other live text has it.
            fields["end"] = String(Double(bits) / reading.baud)
            out.append(DecodedMessage(decoderID: descriptor.id, timeOffset: reading.time(ofBit: part[part.startIndex].start),
                                      frequencyHz: fc + reading.centerHz, snrDB: reading.snrDB, text: text, fields: fields))
        }
        return (out, reading.time(ofBit: place))
    }
}

/// Two-tone signals made by computer, for tests and the self-test.
public enum FSKModulator {
    /// Adds bits to interleaved I/Q, the phase running on between tones.
    /// - Parameters:
    ///   - bits: true for the upper tone.
    ///   - centerHz: midway between the tones, from the center of the samples.
    ///   - gain: amplitude of each tone at a time.
    public static func add(_ bits: [Bool], to iq: inout [Float], sampleRate: Double, centerHz: Double, shiftHz: Double, baud: Double,
                           startTime: Double = 0, gain: (_ upper: Bool, _ time: Double) -> Double) {
        var phase = 0.0
        for k in max(0, Int((startTime * sampleRate).rounded(.up))) ..< iq.count / 2 {
            let t = Double(k) / sampleRate, i = Int((t - startTime) * baud)
            guard i < bits.count else { return }
            phase += 2 * Double.pi * (centerHz + (bits[i] ? 0.5 : -0.5) * shiftHz) / sampleRate
            let a = gain(bits[i], t)
            iq[2 * k] += Float(a * cos(phase))
            iq[2 * k + 1] += Float(a * sin(phase))
        }
    }

    /// The published sync sequence of a fleet broadcast, from any start.
    public static func fleetSync(count: Int, seed: UInt32 = 0x1234_5678) -> [Bool] {
        var bits = (0 ..< 31).map { seed >> UInt32($0) & 1 == 1 }
        while bits.count < count { bits.append(bits[bits.count - 31] != bits[bits.count - 3]) }
        return Array(bits.prefix(count))
    }
}
