// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// MFSK16 (one of 16 tones at a time, 15.625 tones a second, with error
/// correction) to text.
///
/// Finds the 16 tones and the timing, undoes the spreading in time, and
/// corrects errors over the whole stretch. The correction also tells
/// MFSK16 from other signals: only MFSK16 fits its code.
public struct MFSK16Decoder: SignalDecoder {
    public static let id = "mfsk16"
    /// Id of the decoder that gives one message a character, for live text.
    public static let liveID = "mfsk16-live"

    public let descriptor: DecoderDescriptor
    let byCharacter: Bool

    /// Tones a second, and hertz between two tones.
    public static let baud = 15.625
    static let tones = 16
    /// Fewest characters worth showing.
    static let fewest = 4
    /// Seconds a character needs after its start: its bits are spread over
    /// 30 tones, and the correction looks ahead a little more.
    public static let tail = 3.5

    /// - Parameter byCharacter: one message for each character, its time
    ///   offset the character's start, following the strongest signal only.
    ///   Otherwise every signal is read, with one message for each line.
    public init(byCharacter: Bool = false) {
        self.byCharacter = byCharacter
        descriptor = DecoderDescriptor(
            id: byCharacter ? Self.liveID : Self.id, name: "MFSK16", modes: ["mfsk16", "amateur"], minimumSampleRate: 500,
            summary: "MFSK16 keyboard text with error correction"
        )
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        let lo = input.lowerHz - fc, hi = input.upperHz - fc
        let found = TextStream.read(input.block, overlap: 6, tail: Self.tail, sameSignalHz: 12) { samples in
            let all = Self.signals(samples, sampleRate: input.block.sampleRate, from: lo, to: hi)
            return byCharacter ? Array(all.prefix(1)) : all
        }
        return TextStream.messages(found, id: descriptor.id, byCharacter: byCharacter, centerHz: fc)
    }

    // MARK: Finding the tones

    /// Samples a symbol while reading, which puts one FFT bin on each tone.
    private static let perSymbol = 64
    private static let rate = baud * Double(perSymbol)
    /// The lowest tone is looked for within this many bins of a cell's middle.
    private static let lowest = -18, highest = 18
    /// Hertz between the middles of two cells.
    private static let cell = 280.0

    /// Every readable signal between two offsets, strongest first.
    static func signals(_ iq: [Float], sampleRate: Double, from lo: Double, to hi: Double) -> [TextReading] {
        let cells = max(1, Int(((hi - lo) / cell).rounded(.up)))
        var out: [TextReading] = []
        for c in 0 ..< cells {
            let middle = (lo + hi) / 2 + (Double(c) - Double(cells - 1) / 2) * cell
            guard let fft = dsp_fft_create(Int32(perSymbol)) else { return [] }
            defer { dsp_fft_destroy(fft) }
            let y = Resampler.baseband(iq, sampleRate: sampleRate, shiftHz: middle, outputRate: rate)
            guard let reading = read(y, fft: fft) else { continue }
            let offset = reading.offsetHz + middle
            // Two cells may find the same signal, or one of them a part of it.
            if let same = out.firstIndex(where: { abs($0.offsetHz - offset) < 235 }) {
                if out[same].characters.count >= reading.characters.count { continue }
                out.remove(at: same)
            }
            out.append(TextReading(offsetHz: offset, snrDB: reading.snrDB, characters: reading.characters))
        }
        return out.sorted { $0.snrDB > $1.snrDB }
    }

    /// Bins kept of each symbol.
    private static let bins = highest - lowest + 1

    /// Power of each bin from `lowest` to `highest`, one symbol after another.
    private static func powers(_ y: [Float], fft: OpaquePointer, shiftHz: Double, from phase: Int) -> [Float] {
        let count = max(0, (y.count / 2 - phase) / perSymbol)
        var power = [Float](repeating: 0, count: count * bins)
        // A symbol's own phase does not matter, so each is turned from its start.
        let turn = (0 ..< perSymbol).flatMap { i -> [Float] in
            let a = -2 * Double.pi * shiftHz * Double(i) / rate
            return [Float(cos(a)), Float(sin(a))]
        }
        guard dsp_tones_power(fft, y, Int32(y.count / 2), Int32(perSymbol), Int32(phase), turn, Int32(lowest), Int32(bins), &power) == Int32(count)
        else { return [] }
        return power
    }

    /// The 16 bins where one stands out most, and by how much; the excess
    /// is negative for noise and for signals with several tones at once.
    private static func best(_ power: [Float]) -> (first: Int, excess: Float) {
        var excess = [Float](repeating: 0, count: bins + 1 - tones)
        dsp_tones_excess(power, Int32(power.count / bins), Int32(bins), Int32(tones), &excess)
        let first = excess.indices.max { excess[$0] < excess[$1] } ?? 0
        return (first, excess[first])
    }

    /// - Parameter y: samples at `rate`; the offset given back is from their center.
    private static func read(_ y: [Float], fft: OpaquePointer) -> TextReading? {
        guard y.count / 2 > 45 * perSymbol else { return nil }
        var top: (shift: Double, phase: Int, excess: Float) = (0, 0, 0)
        func look(_ shift: Double, _ phase: Int) {
            let found = best(powers(y, fft: fft, shiftHz: shift, from: phase))
            if found.excess > top.excess { top = (shift, phase, found.excess) }
        }
        for step in 0 ..< 4 { for phase in stride(from: 0, to: perSymbol, by: 16) { look(Double(step) * baud / 4, phase) } }
        guard top.excess > 0 else { return nil }
        for (hertz, samples) in [(2.0, 8), (1, 4), (0.5, 2)] {
            let from = top
            for f in -1 ... 1 {
                for p in -1 ... 1 where f != 0 || p != 0 {
                    look(from.shift + Double(f) * hertz, (from.phase + p * samples + perSymbol) % perSymbol)
                }
            }
        }
        let power = powers(y, fft: fft, shiftHz: top.shift, from: top.phase), first = best(power).first
        // The outer tones may be missing, and the sense may be turned over.
        var chosen: (bits: [Bool], fit: [Double], total: Double, first: Int, soft: Soft)?
        for start in first - 2 ... first + 2 where start >= 0 && start + tones <= bins {
            for reversed in [false, true] {
                guard let soft = Soft(power, bins: bins, first: start, reversed: reversed) else { continue }
                let (bits, fit, total) = MFSKCode.correct(MFSKCode.gather(soft.bits))
                if total > chosen?.total ?? 0 { chosen = (bits, fit, total, start, soft) }
            }
        }
        // Weak MFSK16 stays above 0.95 down to its limit. Voice, Morse and
        // fading RTTY, read as MFSK16, reach 0.94 now and then.
        guard let chosen, chosen.total > 0.95 else { return nil }

        let start = Double(top.phase) / rate - Double(MFSKCode.early) / baud, bit = 1 / (2 * baud)
        // Characters follow each other bit after bit. A few alone are chance,
        // unless they fit very well.
        var out: [TextCharacter] = [], row: [TextCharacter] = [], rowEnd = 0, crowding = 0.0, sure = 0.0, wrong = 0
        func endRow() {
            // Fading RTTY may fit too, but keeps to two tones.
            let n = Double(row.count)
            if row.count >= fewest, crowding < 0.55 * n, row.count >= 6 || sure > 0.985 * n { out += row }
            (row, crowding, sure) = ([], 0, 0)
        }
        for found in Varicode.mfsk.read(chosen.bits) {
            let fit = found.bits.reduce(0.0) { $0 + chosen.fit[$1] } / Double(found.bits.count)
            // The tones a character is spread over: with a third of them missing,
            // anything would fit.
            let sent = found.bits.lowerBound / 2 - MFSKCode.early
            guard fit > 0.95, chosen.soft.present(from: sent, to: sent + 3 * MFSKCode.step + 6) > 0.7 else { continue }
            // Long runs of zeros are sent while nothing is typed.
            guard let number = found.number else {
                wrong += 1
                continue
            }
            let from = max(0, start + Double(found.bits.lowerBound) * bit)
            if found.bits.lowerBound > rowEnd + 1 { endRow() }
            rowEnd = found.bits.upperBound
            sure += fit
            crowding += chosen.soft.crowding(from: sent, to: sent + 3 * MFSKCode.step + 6)
            row.append(TextCharacter(number: number, start: from, end: from + (Double(found.bits.count) - 0.5) * bit))
        }
        endRow()
        guard out.count >= fewest, out.count > 4 * wrong else { return nil }
        let offset = Double(lowest + chosen.first) * baud + top.shift
        return TextReading(offsetHz: offset, snrDB: 10 * log10(chosen.soft.signalToNoise * baud / 2_500), characters: out)
    }

    /// What the tones say about each of the four bits of a symbol.
    private struct Soft {
        /// Logarithm of the odds that a bit is one, four a symbol.
        var bits: [Double]
        /// Mean power of the tone sent over the noise in one bin.
        var signalToNoise: Double
        /// The same for each symbol.
        private var strengths: [Double]

        /// Strongest tone of each symbol.
        private var strongest: [Int]

        /// Share of a stretch of symbols taken by its two commonest tones: about
        /// 0.25 for text, and far more for RTTY, which has only two.
        func crowding(from: Int, to: Int) -> Double {
            let a = min(max(0, from), strongest.count - 1), b = min(strongest.count, max(a + 1, to))
            var counts = [Int](repeating: 0, count: MFSK16Decoder.tones)
            for tone in strongest[a ..< b] { counts[tone] += 1 }
            return Double(counts.sorted().suffix(2).reduce(0, +)) / Double(b - a)
        }

        /// Share of a stretch of symbols where a tone stands out; about 0.2 in noise.
        func present(from: Int, to: Int) -> Double {
            let a = min(max(0, from), strengths.count - 1), b = min(strengths.count, max(a + 1, to))
            return Double(strengths[a ..< b].filter { $0 > 1.5 }.count) / Double(b - a)
        }

        init?(_ power: [Float], bins: Int, first: Int, reversed: Bool) {
            let symbols = power.count / bins
            bits = [Double](repeating: 0, count: 4 * symbols)
            strengths = [Double](repeating: 0, count: symbols)
            strongest = []
            let mean = dsp_tones_bits(power, Int32(symbols), Int32(bins), Int32(first), reversed ? 1 : 0, &bits, &strengths)
            guard mean > 0 else { return nil }
            signalToNoise = max(mean, 0.01)
            strongest = (0 ..< symbols).map { s -> Int in
                let from = s * bins + first
                return (0 ..< MFSK16Decoder.tones).max { power[from + $0] < power[from + $1] } ?? 0
            }
        }
    }
}

/// MFSK16's error correction and spreading in time.
enum MFSKCode {
    /// The rate 1/2, length 7 convolutional code; the newest bit is the lowest.
    static let first = 0x6D, second = 0x4F
    /// Ten diagonal 4 by 4 interleavers in a row delay each bit of a
    /// symbol by 10 symbols more than the one before.
    static let step = 10
    /// Symbols read before the first and after the last whole one, with one
    /// bit in four missing.
    static let early = 9

    /// Puts bits that were spread over 30 symbols together again; 0 stands
    /// for a bit that was not received.
    static func gather(_ soft: [Double]) -> [Double] {
        let symbols = soft.count / 4
        guard symbols > 3 * step else { return [] }
        var out: [Double] = []
        for s in -early ..< symbols - 3 * step + early {
            for b in 0 ..< 4 {
                let from = s + step * b
                out.append(from >= 0 && from < symbols ? soft[4 * from + b] : 0)
            }
        }
        return out
    }

    static func parity(_ x: Int) -> Bool { x.nonzeroBitCount & 1 == 1 }

    /// The bits that fit a whole stretch best, how well each neighborhood
    /// fits (1 when nothing contradicts it, about 0.8 for noise) and the
    /// fit of all of it.
    static func correct(_ soft: [Double]) -> (bits: [Bool], fit: [Double], total: Double) {
        let n = soft.count / 2
        guard n > 0 else { return ([], [], 0) }
        var chosen = [UInt8](repeating: 0, count: n), agree = [Double](repeating: 0, count: n)
        guard dsp_code_correct(soft, Int32(n), Int32(first), Int32(second), &chosen, &agree) == 1 else { return ([], [], 0) }
        let bits = chosen.map { $0 == 1 }
        var good = [0.0], all = [0.0]
        for i in 0 ..< n {
            good.append(good[i] + agree[i])
            all.append(all[i] + abs(soft[2 * i]) + abs(soft[2 * i + 1]))
        }
        let fit = (0 ..< n).map { i -> Double in
            let a = max(0, i - 32), b = min(n, i + 33)
            return (good[b] - good[a]) / max(all[b] - all[a], 1e-9)
        }
        return (bits, fit, good[n] / max(all[n], 1e-9))
    }

    /// Four bits a symbol, coded and spread, as they are sent.
    static func symbols(_ bits: [Bool]) -> [Int] {
        var register = 0, coded: [Bool] = []
        for bit in bits {
            register = (register << 1 | (bit ? 1 : 0)) & 127
            coded += [parity(register & first), parity(register & second)]
        }
        while coded.count % 4 != 0 { coded.append(false) }
        let count = coded.count / 4
        return (0 ..< count + 3 * step).map { s in
            (0 ..< 4).reduce(0) { (value: Int, b: Int) -> Int in
                let from = s - step * b
                let one = from >= 0 && from < count && coded[4 * from + b]
                return value << 1 | (one ? 1 : 0)
            }
        }
    }
}

/// MFSK16 waveforms, for test signals.
public enum MFSK16Modulator {
    /// Adds a text to interleaved I/Q: the lowest tone for 8 symbols, the
    /// text, and zeros to send the last of it.
    /// - Parameters:
    ///   - lowestToneHz: from the center of the samples.
    ///   - reversed: the lowest tone sent as the highest.
    public static func add(_ text: String, to iq: inout [Float], sampleRate: Double, lowestToneHz: Double, startTime: Double,
                           reversed: Bool = false, gain: (_ time: Double) -> Double) {
        // The receiver knows a character by the one after it.
        let bits = Varicode.mfsk.bits(text + "\r") + [Bool](repeating: false, count: 12)
        let sent = [Int](repeating: 0, count: 8) + MFSKCode.symbols(bits)
        // Tone for each value of the four bits.
        var tone = [Int](repeating: 0, count: 16)
        for t in 0 ..< 16 { tone[t ^ (t >> 1)] = t }
        var phase = 0.0
        for k in max(0, Int((startTime * sampleRate).rounded(.up))) ..< iq.count / 2 {
            let t = Double(k) / sampleRate, i = Int((t - startTime) * MFSK16Decoder.baud)
            guard i < sent.count else { return }
            let number = reversed ? 15 - tone[sent[i]] : tone[sent[i]]
            phase += 2 * Double.pi * (lowestToneHz + Double(number) * MFSK16Decoder.baud) / sampleRate
            let a = gain(t)
            iq[2 * k] += Float(a * cos(phase))
            iq[2 * k + 1] += Float(a * sin(phase))
        }
    }
}
