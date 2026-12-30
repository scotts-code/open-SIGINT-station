// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// Recognizes second generation automatic link establishment (ALE,
/// MIL-STD-188-141 Appendix A, FED-STD-1045A): eight tones 250 Hz apart, one
/// every 8 ms, three bits each.
///
/// Every ALE word is 49 bits sent three times in a row, 392 ms in all, so
/// each bit comes back 49 bits later. 49 is not a multiple of 3, so the
/// repeat uses other tones and only shows when tones, timing and the bits of
/// each tone are all as in the standard. That repeat is the whole test: the
/// error correction is not undone and no word or address is read here;
/// `ALEDecoder` reads the addresses.
public struct ALERecognizer: SignalRecognizer {
    public let descriptor = DecoderDescriptor(
        id: "ale-2g", name: "ALE", modes: ["ale"], minimumSampleRate: 2_000,
        summary: "Automatic link establishment (MIL-STD-188-141 second generation): 8 tones, 125 a second. Type only, no addresses."
    )
    public let nominalBandwidthHz = 2_000.0

    static let toneSpacing = 250.0
    static let symbolSeconds = 0.008
    /// Lowest tone above the dial frequency of an upper sideband receiver.
    static let lowestToneHz = 750.0
    /// Three bits of each tone, lowest tone first, first bit sent highest.
    static let toneBits: [UInt8] = [0b000, 0b001, 0b011, 0b010, 0b110, 0b111, 0b101, 0b100]
    /// One word sent three times.
    static let wordSymbols = 49
    static let wordBits = 49
    static let wordSeconds = 0.392
    /// A sounding is at least two words.
    static let neededSeconds = 2 * wordSeconds
    static let searchHz = 400.0
    /// Longest stretch searched, seconds.
    static let maximumSeconds = 120.0

    /// 32 samples a symbol; four bins of a 128 point FFT per 125 Hz.
    static let rate = 4_000.0
    static let symbolSamples = 32
    static let hop = 4
    static let fftSize = 128
    static let binHz = rate / Double(fftSize)
    static let binsPerTone = 8

    /// Combined score in standard deviations of noise. The search looks in
    /// about a million places a minute, where noise reaches 5 to 6.
    static let clearSigma = 8.0
    /// Two words are found every time from 3 dB on over two fading paths of
    /// equal strength, from -6 dB in steady noise.
    static let neededSNRDB = 6.0

    public init() {}

    /// One run of words that repeat as they should.
    struct Run {
        var sigma = 0.0
        var correlation = 0.0
        var bin = 0
        /// Hops into the input where the first symbol starts.
        var phase = 0
        var symbol = 0
        var words = 0
    }

    public func recognize(_ input: RecognitionInput, clearance: DecodeClearance) throws -> Recognition {
        let block = input.signal.block
        var result = Recognition(recognizerID: descriptor.id, verdict: .notFound, clearScore: Self.clearSigma, neededSNRDB: Self.neededSNRDB,
                                 heardSeconds: block.duration, neededSeconds: Self.neededSeconds)
        guard let fc = block.centerFrequency else { return result }
        let kept = min(block.samples.count, 2 * Int(Self.maximumSeconds * block.sampleRate))
        let iq = Resampler.baseband(Array(block.samples[0 ..< kept]), sampleRate: block.sampleRate, shiftHz: input.centerHz - fc,
                                    outputRate: Self.rate)
        // The resampler passes about 0.82 of its output rate.
        let width = min(input.signal.upperHz - input.signal.lowerHz, 0.82 * Self.rate)
        result.snrDB = Self.snrDB(iq, sampleRate: Self.rate, seconds: Self.neededSeconds, bandwidthHz: width, noiseDensity: input.noiseDensity)

        let frames = amplitudes(iq)
        let best = bestRun(wordMatches(frames))
        result.score = best.sigma
        guard isALE(frames, best) else {
            result.verdict = miss(input, snrDB: result.snrDB, neededSNRDB: Self.neededSNRDB, neededSeconds: Self.neededSeconds)
            return result
        }
        result.verdict = .confirmed
        let start = Double(best.symbol) * Self.symbolSeconds + Double(best.phase * Self.hop) / Self.rate
        let seconds = Double(best.words) * Self.wordSeconds
        result.time = start ... start + seconds
        let lowest = input.centerHz + lowestTone(frames, best)
        result.dialFrequencyHz = lowest - Self.lowestToneHz
        result.findings = [
            "Eight tones 250 Hz apart, changing 125 times a second.",
            String(format: "%d word%@ (%.1f s), each sent three times as the ALE standard asks: %.0f%% of the repeated bits agree.",
                   best.words, best.words == 1 ? "" : "s", seconds, 100 * agreement(frames, best)),
        ]
        return result
    }

    // MARK: Pieces

    /// Tone amplitudes, [frame * fftSize + bin], bins from -rate/2 up, one
    /// frame a millisecond, each over one symbol.
    struct Frames {
        var values: [Float] = []
        var count = 0
    }

    func amplitudes(_ iq: [Float]) -> Frames {
        let n = iq.count / 2
        guard n >= Self.symbolSamples, let fft = dsp_fft_create(Int32(Self.fftSize)) else { return Frames() }
        defer { dsp_fft_destroy(fft) }
        let count = (n - Self.symbolSamples) / Self.hop + 1
        var values = [Float](repeating: 0, count: count * Self.fftSize)
        var buffer = [Float](repeating: 0, count: 2 * Self.fftSize)
        var out = buffer
        for f in 0 ..< count {
            for i in 0 ..< 2 * Self.symbolSamples { buffer[i] = iq[2 * f * Self.hop + i] }
            dsp_fft_forward(fft, buffer, &out)
            for k in 0 ..< Self.fftSize {
                let src = (k + Self.fftSize / 2) % Self.fftSize
                values[f * Self.fftSize + k] = (out[2 * src] * out[2 * src] + out[2 * src + 1] * out[2 * src + 1]).squareRoot()
            }
        }
        return Frames(values: values, count: count)
    }

    /// Three soft bits a symbol, -1 (surely 0) to 1 (surely 1).
    func softBits(_ frames: Frames, bin: Int, phase: Int) -> [Float] {
        let step = Self.symbolSamples / Self.hop
        guard frames.count > phase else { return [] }
        let symbols = (frames.count - 1 - phase) / step + 1
        var bits = [Float](repeating: 0, count: 3 * symbols)
        frames.values.withUnsafeBufferPointer { v in
            for s in 0 ..< symbols {
                let row = (phase + s * step) * Self.fftSize + bin
                let t0 = v[row], t1 = v[row + 8], t2 = v[row + 16], t3 = v[row + 24]
                let t4 = v[row + 32], t5 = v[row + 40], t6 = v[row + 48], t7 = v[row + 56]
                let low = max(max(t0, t1), max(t2, t3)), high = max(max(t4, t5), max(t6, t7))
                let top = max(low, high)
                guard top > 0 else { continue }
                // Tones by bit, from `toneBits`.
                bits[3 * s] = (high - low) / top
                bits[3 * s + 1] = (max(max(t2, t3), max(t4, t5)) - max(max(t0, t1), max(t6, t7))) / top
                bits[3 * s + 2] = (max(max(t1, t2), max(t5, t6)) - max(max(t0, t3), max(t4, t7))) / top
            }
        }
        return bits
    }

    /// Correlation of the first two copies of a word with the last two, for
    /// a word starting at `symbol`.
    func wordCorrelation(_ bits: UnsafeBufferPointer<Float>, symbol: Int, lag: Int = wordBits) -> Float {
        let first = 3 * symbol, all = 3 * Self.wordBits
        // Without the mean of each bit place, so that a steady tone, which
        // repeats too, counts for nothing.
        var m0: Float = 0, m1: Float = 0, m2: Float = 0
        for i in stride(from: first, to: first + all, by: 3) {
            m0 += bits[i]
            m1 += bits[i + 1]
            m2 += bits[i + 2]
        }
        let scale = Float(1) / Float(Self.wordSymbols)
        let mean = (m0 * scale, m1 * scale, m2 * scale)
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: all) { x in
            for i in stride(from: 0, to: all, by: 3) {
                x[i] = bits[first + i] - mean.0
                x[i + 1] = bits[first + i + 1] - mean.1
                x[i + 2] = bits[first + i + 2] - mean.2
            }
            var product: Float = 0, early: Float = 1e-6, late: Float = 1e-6
            for i in 0 ..< all - lag {
                product += x[i] * x[i + lag]
                early += x[i] * x[i]
                late += x[i + lag] * x[i + lag]
            }
            return product / (early * late).squareRoot()
        }
    }

    /// How well a word starting at each symbol repeats, for one place of the
    /// tones and one symbol phase.
    struct WordMatches {
        var bin: Int
        var phase: Int
        var correlation: [Float]
    }

    /// Every place of the tones within reach, and every symbol phase.
    func wordMatches(_ frames: Frames) -> [WordMatches] {
        // Lowest tone at the middle minus half the seven spacings.
        let middle = Self.fftSize / 2 - 7 * Self.binsPerTone / 2
        let reach = Int((Self.searchHz / Self.binHz).rounded())
        var out: [WordMatches] = []
        for bin in middle - reach ... middle + reach where bin >= 0 && bin + 7 * Self.binsPerTone < Self.fftSize {
            for phase in 0 ..< Self.symbolSamples / Self.hop {
                let bits = softBits(frames, bin: bin, phase: phase)
                let places = bits.count / 3 - Self.wordSymbols + 1
                guard places > 0 else { continue }
                let correlation = bits.withUnsafeBufferPointer { b in (0 ..< places).map { wordCorrelation(b, symbol: $0) } }
                out.append(WordMatches(bin: bin, phase: phase, correlation: correlation))
            }
        }
        return out
    }

    /// The run of back to back words that stands out most, among symbols
    /// `from` up to (not including) `to`.
    func bestRun(_ matches: [WordMatches], from: Int = 0, to: Int = .max) -> Run {
        let pairs = Double(2 * Self.wordBits)
        var best = Run()
        for place in matches {
            place.correlation.withUnsafeBufferPointer { correlation in
                let last = min(to == .max ? correlation.count - 1 : to - Self.wordSymbols, correlation.count - 1)
                guard last >= from else { return }
                for first in from ... min(from + Self.wordSymbols - 1, last) {
                    var sum = 0.0, start = first, words = 0
                    for s in stride(from: first, through: last, by: Self.wordSymbols) {
                        let c = Double(correlation[s])
                        // A word that does not repeat ends the run.
                        if c < 0.2 {
                            (sum, words) = (0, 0)
                            continue
                        }
                        if words == 0 { start = s }
                        sum += c
                        words += 1
                        let sigma = sum * (pairs / Double(words)).squareRoot()
                        if sigma > best.sigma {
                            best = Run(sigma: sigma, correlation: sum / Double(words), bin: place.bin, phase: place.phase, symbol: start,
                                       words: words)
                        }
                    }
                }
            }
        }
        return best
    }

    /// Whether a run is ALE, and not something else that repeats.
    func isALE(_ frames: Frames, _ run: Run) -> Bool {
        run.sigma >= Self.clearSigma && distinctTones(frames, run) >= 5 && repeatsOnlyByWord(frames, run)
    }

    private func symbolRows(_ run: Run) -> [Int] {
        let step = Self.symbolSamples / Self.hop
        return (0 ..< run.words * Self.wordSymbols).map { (run.phase + (run.symbol + $0) * step) * Self.fftSize }
    }

    /// Tones that are the strongest of the eight in at least 2% of symbols.
    func distinctTones(_ frames: Frames, _ run: Run) -> Int {
        var counts = [Int](repeating: 0, count: 8)
        let rows = symbolRows(run)
        for row in rows {
            var top = 0
            for t in 1 ..< 8 where frames.values[row + run.bin + 8 * t] > frames.values[row + run.bin + 8 * top] { top = t }
            counts[top] += 1
        }
        return counts.filter { $0 * 50 >= rows.count }.count
    }

    /// Tones stepping in a fixed order repeat at many distances; the bits
    /// of a word come back only after 49.
    func repeatsOnlyByWord(_ frames: Frames, _ run: Run) -> Bool {
        let bits = softBits(frames, bin: run.bin, phase: run.phase)
        var strongest: Float = 0
        bits.withUnsafeBufferPointer { b in
            for lag in 1 ..< 2 * Self.wordBits where lag != Self.wordBits {
                var sum: Float = 0
                for w in 0 ..< run.words { sum += wordCorrelation(b, symbol: run.symbol + w * Self.wordSymbols, lag: lag) }
                strongest = max(strongest, sum / Float(run.words))
            }
        }
        return Double(strongest) < 0.75 * run.correlation
    }

    /// Share of the repeated bits that are the same.
    func agreement(_ frames: Frames, _ run: Run) -> Double {
        let bits = softBits(frames, bin: run.bin, phase: run.phase)
        var same = 0
        for w in 0 ..< run.words {
            let first = 3 * (run.symbol + w * Self.wordSymbols)
            for i in first ..< first + 2 * Self.wordBits where (bits[i] > 0) == (bits[i + Self.wordBits] > 0) { same += 1 }
        }
        return Double(same) / Double(max(run.words * 2 * Self.wordBits, 1))
    }

    /// Frequency of the lowest tone from the middle of the search, hertz,
    /// between bins by where the tones are strongest.
    func lowestTone(_ frames: Frames, _ run: Run) -> Double {
        let rows = symbolRows(run)
        func strength(_ bin: Int) -> Double {
            var sum = 0.0
            for row in rows {
                var top: Float = 0
                for t in 0 ..< 8 {
                    let i = bin + Self.binsPerTone * t
                    if i >= 0, i < Self.fftSize { top = max(top, frames.values[row + i]) }
                }
                sum += Double(top) * Double(top)
            }
            return sum
        }
        var bin = run.bin
        if strength(bin + 1) > strength(bin) { bin += 1 } else if strength(bin - 1) > strength(bin) { bin -= 1 }
        let below = strength(bin - 1), here = strength(bin), above = strength(bin + 1)
        let curve = below - 2 * here + above
        let shift = curve < 0 ? min(max(0.5 * (below - above) / curve, -0.5), 0.5) : 0
        return (Double(bin - Self.fftSize / 2) + shift) * Self.binHz
    }
}
