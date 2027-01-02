// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Settings the user may fix for radioteletype; nil finds them from the signal.
public struct RTTYChoice: Codable, Equatable, Sendable {
    public var baud: Double?
    public var shiftHz: Double?
    /// Whether the mark tone is the lower one on the air.
    public var reversed: Bool?

    public init(baud: Double? = nil, shiftHz: Double? = nil, reversed: Bool? = nil) {
        self.baud = baud
        self.shiftHz = shiftHz
        self.reversed = reversed
    }

    public static let bauds = [45.45, 50, 75, 100]
    /// 170 Hz is the amateur shift, 450 and 850 Hz are common elsewhere.
    public static let shifts: [Double] = [85, 170, 200, 425, 450, 850]
    /// Shifts tried when none is chosen. 85 Hz is seldom used, and many
    /// other signals have two tones about that far apart.
    static let automaticShifts: [Double] = [170, 200, 425, 450, 850]
}

/// Radioteletype (RTTY, start-stop Baudot) to text.
///
/// Finds pairs of tones in the band, tries the usual speeds and both
/// senses on each pair, and keeps what fits the start-stop pattern.
public struct RTTYDecoder: SignalDecoder {
    public static let id = "rtty"
    /// Id of the decoder that gives one message a character, for live text.
    public static let liveID = "rtty-live"

    public let descriptor: DecoderDescriptor
    let byCharacter: Bool
    let choice: RTTYChoice

    /// Most signals read at once, strongest first.
    static let maximumSignals = 12
    /// Fewest characters worth showing.
    static let fewest = 5

    /// - Parameter byCharacter: one message for each character, its time
    ///   offset the character's start, following the strongest signal only,
    ///   for joining the overlapping windows of a live signal. Otherwise
    ///   every signal is read, with one message for each line of text.
    public init(byCharacter: Bool = false, choice: RTTYChoice = RTTYChoice()) {
        self.byCharacter = byCharacter
        self.choice = choice
        descriptor = DecoderDescriptor(
            id: byCharacter ? Self.liveID : Self.id, name: "RTTY", modes: ["rtty", "amateur"], minimumSampleRate: 500,
            summary: "Radioteletype (Baudot) to text, 45 to 100 baud, several signals at once"
        )
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] { read(input) }

    /// For a band a decode was allowed in.
    func read(_ input: DecoderInput) -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        var taken: [Double] = [], out: [DecodedMessage] = []
        var found = 0
        for pair in Self.pairs(input.block.samples, sampleRate: input.block.sampleRate, from: input.lowerHz - fc, to: input.upperHz - fc,
                               shiftHz: choice.shiftHz) {
            // A tone belongs to one signal.
            if taken.contains(where: { abs($0 - pair.upper) < 40 || abs($0 - pair.lower) < 40 }) { continue }
            guard Self.isTwoTones(pair, input), let reading = read(pair, input) else { continue }
            taken += [pair.upper, pair.lower]
            let markHz = fc + (reading.format.reversed ? pair.lower : pair.upper) + reading.correctionHz
            out += messages(reading, markHz: markHz, noiseDensity: pair.noiseDensity)
            found += 1
            if found >= (byCharacter ? 1 : Self.maximumSignals) { break }
        }
        return out.sorted { $0.timeOffset < $1.timeOffset }
    }

    // MARK: Finding the tones

    struct Pair {
        /// Tones from the center of the samples, hertz.
        var upper: Double
        var lower: Double
        var power: Double
        var noiseDensity: Double
    }

    /// Two peaks of the spectrum one of the usual shifts apart, strongest first.
    static func pairs(_ iq: [Float], sampleRate: Double, from lo: Double, to hi: Double, shiftHz: Double?) -> [Pair] {
        guard let spectrum = AveragedSpectrum(iq, sampleRate: sampleRate, from: lo, to: hi) else { return [] }
        let density = spectrum.density, bin = spectrum.bin
        // Keying spreads each tone over about the speed in hertz.
        let close = shiftHz.map { $0 < 100 } ?? false
        let half = max(1, Int((close ? 10 : 18) / bin))
        var sums = [0.0]
        for d in density { sums.append(sums[sums.count - 1] + d) }
        let smooth = density.indices.map { i -> Double in
            let a = max(0, i - half), b = min(density.count, i + half + 1)
            return (sums[b] - sums[a]) / Double(b - a)
        }
        func noise(near i: Int) -> Double {
            let reach = Int(600 / bin)
            let near = density[max(0, i - reach) ... min(density.count - 1, i + reach)].sorted()
            return near[near.count / 4]
        }
        let apart = max(1, Int((close ? 20 : 35) / bin))
        let factor = 1.25 + 2 / Double(spectrum.pieces).squareRoot()
        var peaks: [(offset: Double, power: Double, noise: Double)] = []
        for i in smooth.indices {
            let near = max(0, i - apart) ... min(smooth.count - 1, i + apart)
            guard !near.contains(where: { smooth[$0] > smooth[i] || (smooth[$0] == smooth[i] && $0 < i) }) else { continue }
            let floor = noise(near: i)
            guard smooth[i] > factor * floor else { continue }
            peaks.append((Double(spectrum.first + i) * bin, smooth[i] - floor, floor))
        }
        peaks = Array(peaks.sorted { $0.power > $1.power }.prefix(40))
        let shifts = shiftHz.map { [$0] } ?? RTTYChoice.automaticShifts
        var out: [Pair] = []
        for a in peaks {
            for b in peaks where a.offset > b.offset {
                let shift = a.offset - b.offset
                // Keying pulls the peaks of a narrow shift up to 20 Hz closer. The
                // tones are measured better once the signal is read.
                guard shifts.contains(where: { abs($0 - shift) < 24 }) else { continue }
                // Tones of one signal fade apart, but not without end.
                guard max(a.power, b.power) < 1_000 * min(a.power, b.power) else { continue }
                out.append(Pair(upper: a.offset, lower: b.offset, power: a.power * b.power, noiseDensity: min(a.noise, b.noise)))
            }
        }
        return Array(out.sorted { $0.power > $1.power }.prefix(60))
    }

    // MARK: Two tones without text

    /// Shift in hertz of a signal that switches between two tones, whatever
    /// it sends; nil when there is none. Two-tone signals often carry
    /// encrypted text or other codes, and then the user should hear that
    /// instead of nothing. For the band a decode was allowed in. Signals of
    /// many tones, such as MFSK16, are not two-tone signals.
    public static func twoToneShift(_ input: DecoderInput, choice: RTTYChoice = RTTYChoice()) -> Double? {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return nil }
        for pair in pairs(input.block.samples, sampleRate: input.block.sampleRate, from: input.lowerHz - fc, to: input.upperHz - fc,
                          shiftHz: choice.shiftHz).prefix(6) {
            guard Self.isTwoTones(pair, input) else { continue }
            let shift = pair.upper - pair.lower, rate = max(1_000, 2.5 * (shift + 300))
            let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: (pair.upper + pair.lower) / 2,
                                        outputRate: rate)
            guard let reader = RTTYReader(iq: iq, sampleRate: rate, shiftHz: shift, baud: 100, noiseDensity: pair.noiseDensity) else { continue }
            let shared = reader.sharing()
            if shared.single > 0.85, shared.upper > 0.15, shared.upper < 0.85, shared.strength > 4 { return shift + reader.shiftError }
        }
        return nil
    }

    /// Whether nothing is sent between the tones. MFSK16 fills 250 Hz with 16
    /// tones; its lower and upper halves can pass for two tones 170 Hz apart,
    /// and even for characters. RTTY stays below 0.14, MFSK16 above 0.25.
    static func isTwoTones(_ pair: Pair, _ input: DecoderInput) -> Bool { filling(pair, input) < 0.2 }

    /// Power per hertz midway between the tones, over that at the tones. Two
    /// tones leave the middle nearly empty; many tones fill it.
    static func filling(_ pair: Pair, _ input: DecoderInput) -> Double {
        let shift = pair.upper - pair.lower
        guard let spectrum = AveragedSpectrum(input.block.samples, sampleRate: input.block.sampleRate,
                                              from: pair.lower - 20, to: pair.upper + 20) else { return 1 }
        func bins(_ lo: Double, _ hi: Double) -> [Double] {
            spectrum.density.enumerated().filter { i, _ in lo ... hi ~= Double(spectrum.first + i) * spectrum.bin }.map(\.element)
        }
        let tones = bins(pair.lower - 18, pair.lower + 18) + bins(pair.upper - 18, pair.upper + 18)
        // The median, so that a carrier or Morse between the tones does not count.
        let middle = bins(pair.lower + shift / 3, pair.upper - shift / 3).sorted()
        guard !tones.isEmpty, !middle.isEmpty else { return 1 }
        let level = tones.reduce(0, +) / Double(tones.count) - pair.noiseDensity
        return max(0, middle[middle.count / 2] - pair.noiseDensity) / max(level, 1e-30)
    }

    // MARK: Reading one signal

    private func read(_ pair: Pair, _ input: DecoderInput) -> RTTYReading? {
        let shift = pair.upper - pair.lower, shifts = choice.shiftHz.map { [$0] } ?? RTTYChoice.automaticShifts
        let rate = max(1_000, 2.5 * (shift + 300))
        let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: (pair.upper + pair.lower) / 2, outputRate: rate)
        var best: RTTYReading?, bestFit = 0.0
        for baud in choice.baud.map({ [$0] }) ?? RTTYChoice.bauds where shift > 1.4 * baud {
            guard let reader = RTTYReader(iq: iq, sampleRate: rate, shiftHz: shift, baud: baud, noiseDensity: pair.noiseDensity) else { continue }
            for reversed in choice.reversed.map({ [$0] }) ?? [false, true] {
                var reading = reader.read(markIsLower: reversed, shiftHz: shift)
                reading.symbols = Self.plausible(reading.symbols)
                guard reading.symbols.count >= Self.fewest else { continue }
                // The right speed and sense take in the most signal for the longest
                // time, see each bit clearly and find start and stop in place.
                let judged = Self.judge(reading.symbols)
                let seconds = Double(reading.symbols.count) / baud
                let fit = reading.captured * seconds * judged.strength * judged.frame * judged.frame
                if fit > bestFit { (best, bestFit) = (reading, fit) }
            }
        }
        // The tones as measured must still be a usual pair.
        guard let reading = best, abs(reading.correctionHz) < 15, shifts.contains(where: { abs($0 - reading.format.shiftHz) < 15 }) else { return nil }
        return reading
    }

    /// Leaves out stretches that are noise or another kind of signal: each
    /// character is judged with its neighbors, then all of them together.
    static func plausible(_ symbols: [RTTYSymbol]) -> [RTTYSymbol] {
        let kept = symbols.indices.filter { i in
            var near: [RTTYSymbol] = []
            for j in max(0, i - 7) ... min(symbols.count - 1, i + 7) where abs(symbols[j].start - symbols[i].start) < 6 { near.append(symbols[j]) }
            let judged = judge(near)
            // A character far weaker than its neighbors is noise before or after a signal.
            return near.count >= fewest && symbols[i].strength > 0.4 * judged.strength
                && judged.frame > 0.85 && judged.strength > 2 && judged.fill > 0.6
        }.map { symbols[$0] }
        // Other two-tone signals fit in places, but not on the whole: random
        // bits reach 0.96, and text stays above 0.98. Morse signals side by
        // side and many-tone signals leave both tones on or off too often.
        let single = kept.reduce(0) { $0 + $1.single } / Double(max(1, kept.count))
        guard judge(kept).frame > 0.97, single > 0.81 else { return [] }
        // The first and last characters of a stretch may be half noise. Weak
        // signals lose a bit to noise now and then.
        var out: [RTTYSymbol] = []
        for whole in stretches(kept) {
            func half(_ s: RTTYSymbol) -> Bool { s.single < (s.strength > 8 ? 0.9 : 0.6) }
            out += Array(whole.drop(while: half).reversed().drop(while: half).reversed())
        }
        return out
    }

    /// Characters sent without a pause of half a second.
    private static func stretches(_ symbols: [RTTYSymbol]) -> [[RTTYSymbol]] {
        var out: [[RTTYSymbol]] = []
        for s in symbols {
            if let last = out.last?.last, s.start - last.end < 0.5 { out[out.count - 1].append(s) } else { out.append([s]) }
        }
        return out
    }

    static func judge(_ near: [RTTYSymbol]) -> (frame: Double, strength: Double, fill: Double) {
        let good = near.reduce(0) { $0 + $1.good }, bad = near.reduce(0) { $0 + $1.bad }, n = Double(max(1, near.count))
        return (good / max(good + bad, 1e-9), near.reduce(0) { $0 + $1.strength } / n, near.reduce(0) { $0 + $1.fill } / n)
    }

    // MARK: Text

    private func messages(_ reading: RTTYReading, markHz: Double, noiseDensity: Double) -> [DecodedMessage] {
        // Reported as the other modes do, in 2500 Hz.
        let snr = 10 * log10(max(reading.power - noiseDensity * reading.format.baud, 1e-30) / max(noiseDensity * 2_500, 1e-30))
        let format = reading.format, code = format.code
        let fields = ["baud": format.baud == 45.45 ? "45.45" : String(Int(format.baud)), "shift": String(Int(format.shiftHz.rounded())),
                      "tones": format.reversed ? "reversed" : "normal"]
        func message(_ id: String, at time: Double, _ text: String, _ more: [String: String]) -> DecodedMessage {
            DecodedMessage(decoderID: id, timeOffset: time, frequencyHz: markHz, snrDB: snr, text: text,
                           fields: fields.merging(more) { $1 })
        }
        if byCharacter {
            return reading.symbols.map { s in
                message(Self.liveID, at: s.start, String(code.character(s.code, figures: false)),
                        ["end": String(format: "%.3f", s.end - s.start), "code": String(s.code)])
            }
        }
        var out: [DecodedMessage] = []
        var text = RTTYText(format), line = "", start = 0.0, last = -Double.infinity
        func finish() {
            let shown = line.trimmingCharacters(in: .whitespaces)
            if !shown.isEmpty { out.append(message(Self.id, at: start, shown, [:])) }
            line = ""
        }
        for s in reading.symbols {
            if s.start - last > Self.pause {
                finish()
                text.figures = false
            }
            last = s.end
            guard let c = text.next(s.code) else { continue }
            if c == "\n" || c == "\r" { finish(); continue }
            if line.isEmpty { start = s.start }
            line.append(c)
        }
        finish()
        return out
    }

    /// Seconds without a character after which a new line is begun.
    public static let pause = 3.0
}

/// Turns codes into characters, keeping the shift.
public struct RTTYText: Sendable {
    public var code: BaudotCode
    /// Amateur programs go back to letters after a space, so that one lost
    /// letters shift does not spoil the rest.
    public var lettersAfterSpace: Bool
    public var figures = false

    public init(code: BaudotCode, lettersAfterSpace: Bool) {
        self.code = code
        self.lettersAfterSpace = lettersAfterSpace
    }

    /// As usual for a signal's settings.
    public init(_ format: RTTYFormat) {
        self.init(code: format.code, lettersAfterSpace: format.isAmateur)
    }

    /// The character a code prints, or nil when it prints none.
    public mutating func next(_ value: Int) -> Character? {
        switch value {
        case BaudotCode.toLetters: figures = false
        case BaudotCode.toFigures: figures = true
        case BaudotCode.space:
            if lettersAfterSpace { figures = false }
            return " "
        default:
            let c = code.character(value, figures: figures)
            return c == "\0" ? nil : c
        }
        return nil
    }
}
