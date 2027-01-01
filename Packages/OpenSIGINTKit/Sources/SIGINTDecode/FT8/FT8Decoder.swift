// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// FT8 receiver: finds the Costas sync arrays in a symbol-matched
/// spectrogram, turns each candidate's tone powers into bit likelihoods,
/// decodes the LDPC code and checks the CRC. Works on complex IQ, so there
/// is no USB demodulation step: a tone's RF frequency is read directly.
public struct FT8Decoder: TrialDecoder {
    public let descriptor = DecoderDescriptor(
        id: "ft8", name: "FT8", modes: ["ft8", "amateur"], minimumSampleRate: 6400,
        summary: "Amateur FT8: 8-GFSK, 6.25 Hz tones, 12.64 s transmissions; decodes standard, long-call and free-text messages"
    )

    /// Working sample rate: 1024 samples per symbol.
    static let rate = 6400.0
    static let symbolSamples = 1024
    /// Spectrogram steps: half a symbol in time, half a tone in frequency.
    static let hop = 512
    static let fftSize = 2048
    /// Width of each analyzed slice of the band; wider bands are cut up.
    static let sliceWidth = 4000.0

    /// Sync candidates tried per slice.
    public var maxCandidates = 150
    /// Minimum sync score (mean log power advantage of the Costas tones).
    public var minimumSyncScore = 1.5
    public var ldpcIterations = 30

    public init() {}

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency else { return [] }
        var results: [DecodedMessage] = []
        var seen = Set<String>()
        var lo = input.lowerHz
        while lo < input.upperHz {
            let hi = min(input.upperHz, lo + Self.sliceWidth)
            let center = (lo + hi) / 2
            let baseband = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate,
                                              shiftHz: center - fc, outputRate: Self.rate)
            for m in decodeSlice(baseband, sliceCenterHz: center, lowHz: lo - center, highHz: hi - center) {
                let key = m.text
                if seen.insert(key).inserted { results.append(m) }
            }
            // Overlap by one signal width so a transmission on a slice edge
            // is whole in one of them.
            lo = hi - 60
            if hi >= input.upperHz { break }
        }
        return results.sorted { $0.frequencyHz < $1.frequencyHz }
    }

    struct Spectrogram {
        /// log10 power, [frame][bin], bins ordered from -rate/2 up.
        var logPower: [[Float]]
        /// Mean noise power per bin in each frame (linear).
        var noiseFloor: [Double]
        var frames: Int { logPower.count }
        var bins: Int { logPower.first?.count ?? 0 }
        static let binHz = FT8Decoder.rate / Double(FT8Decoder.fftSize)

        func frequency(ofBin b: Int) -> Double { (Double(b) - Double(FT8Decoder.fftSize / 2)) * Self.binHz }
    }

    func spectrogram(_ iq: [Float]) -> Spectrogram {
        let n = iq.count / 2
        guard let fft = dsp_fft_create(Int32(Self.fftSize)) else { return Spectrogram(logPower: [], noiseFloor: []) }
        defer { dsp_fft_destroy(fft) }
        var frames: [[Float]] = []
        var buffer = [Float](repeating: 0, count: 2 * Self.fftSize)
        var out = [Float](repeating: 0, count: 2 * Self.fftSize)
        var start = 0
        while start + Self.symbolSamples <= n {
            for i in 0 ..< 2 * Self.fftSize { buffer[i] = 0 }
            for i in 0 ..< Self.symbolSamples {
                buffer[2 * i] = iq[2 * (start + i)]
                buffer[2 * i + 1] = iq[2 * (start + i) + 1]
            }
            dsp_fft_forward(fft, buffer, &out)
            var row = [Float](repeating: 0, count: Self.fftSize)
            for k in 0 ..< Self.fftSize {
                // fftshift: row index 0 is -rate/2.
                let src = (k + Self.fftSize / 2) % Self.fftSize
                let p = out[2 * src] * out[2 * src] + out[2 * src + 1] * out[2 * src + 1]
                row[k] = log10(p + 1e-12)
            }
            frames.append(row)
            start += Self.hop
        }
        // Noise per frame from the median of the band that the
        // resampler keeps (the middle 70% of bins).
        let lo = Int(Double(Self.fftSize) * 0.15), hi = Int(Double(Self.fftSize) * 0.85)
        let floor: [Double] = frames.map { row in
            var v = Array(row[lo ..< hi])
            v.sort()
            return pow(10, Double(v[v.count / 2])) / log(2.0)
        }
        return Spectrogram(logPower: frames, noiseFloor: floor)
    }

    struct Candidate {
        var frame: Int
        var bin: Int
        var score: Float
    }

    /// Costas score at a frame and base bin: tone power over the mean of
    /// the other seven tones, averaged over the 21 sync symbols present.
    func syncScore(_ s: Spectrogram, frame: Int, bin: Int) -> Float {
        var total: Float = 0
        var count = 0
        for start in FT8Codec.syncStarts {
            for (i, tone) in FT8Codec.costas.enumerated() {
                let f = frame + 2 * (start + i)
                guard f >= 0, f < s.frames else { continue }
                let row = s.logPower[f]
                var others: Float = 0
                for t in 0 ..< 8 where t != tone { others += row[bin + 2 * t] }
                total += row[bin + 2 * tone] - others / 7
                count += 1
            }
        }
        return count >= 14 ? total / Float(count) * 10 : -1  // dB
    }

    func candidates(_ s: Spectrogram, lowBin: Int, highBin: Int) -> [Candidate] {
        var list: [Candidate] = []
        // A transmission is 79 symbols = 158 frames; allow it to start up
        // to 2 s before the data (partial) and anywhere after.
        let lastFrame = s.frames - 2 * 50
        guard lastFrame > -20 else { return [] }
        for frame in -20 ... max(-20, lastFrame) {
            for bin in lowBin ... highBin - 14 {
                let score = syncScore(s, frame: frame, bin: bin)
                if score >= Float(minimumSyncScore) { list.append(Candidate(frame: frame, bin: bin, score: score)) }
            }
        }
        list.sort { $0.score > $1.score }
        // Keep local maxima: drop candidates within 1 symbol and 1 tone of
        // a better one.
        var kept: [Candidate] = []
        for c in list {
            if kept.contains(where: { abs($0.frame - c.frame) <= 2 && abs($0.bin - c.bin) <= 2 }) { continue }
            kept.append(c)
            if kept.count >= maxCandidates { break }
        }
        return kept
    }

    func decodeSlice(_ iq: [Float], sliceCenterHz: Double, lowHz: Double, highHz: Double) -> [DecodedMessage] {
        let s = spectrogram(iq)
        guard s.frames > 0 else { return [] }
        let binHz = Spectrogram.binHz
        let lowBin = max(0, Int(((lowHz / binHz).rounded(.up))) + Self.fftSize / 2)
        let highBin = min(Self.fftSize - 1, Int((highHz / binHz).rounded(.down)) + Self.fftSize / 2)
        guard highBin - lowBin > 16 else { return [] }
        var out: [DecodedMessage] = []
        var decodedAt: [(Int, Int)] = []
        for c in candidates(s, lowBin: lowBin, highBin: highBin) {
            if decodedAt.contains(where: { abs($0.0 - c.frame) <= 4 && abs($0.1 - c.bin) <= 4 }) { continue }
            guard let (message, snr, _) = decodeCandidate(s, c) else { continue }
            decodedAt.append((c.frame, c.bin))
            let freq = sliceCenterHz + s.frequency(ofBin: c.bin)
            out.append(DecodedMessage(decoderID: descriptor.id, timeOffset: Double(c.frame * Self.hop) / Self.rate,
                                      frequencyHz: freq, snrDB: snr, text: message.text,
                                      fields: message.fields.merging(["i3": String(message.i3)]) { a, _ in a }))
        }
        return out
    }

    /// Channel bits received, and those the error correction changed.
    typealias BitCount = (corrected: Int, received: Int)

    func decodeCandidate(_ s: Spectrogram, _ c: Candidate) -> (message: FT8Message.Decoded, snr: Double, bits: BitCount)? {
        // Tone log powers for each data symbol.
        var llr = [Double](repeating: 0, count: FT8Codec.codewordBits)
        var bit = 0
        for sym in FT8Codec.dataSymbolIndices {
            let f = c.frame + 2 * sym
            var p = [Double](repeating: 0, count: 8)
            if f >= 0, f < s.frames {
                for t in 0 ..< 8 { p[t] = Double(s.logPower[f][c.bin + 2 * t]) * log(10.0) }
            }
            // Gray-mapped bits: tone FT8Codec.gray[v] carries bits v.
            for b in 0 ..< 3 {
                var best0 = -Double.infinity, best1 = -Double.infinity
                for v in 0 ..< 8 {
                    let power = p[FT8Codec.gray[v]]
                    if (v >> (2 - b)) & 1 == 0 { best0 = max(best0, power) } else { best1 = max(best1, power) }
                }
                llr[bit + b] = best0 - best1
            }
            bit += 3
        }
        // Normalize to a fixed variance, as the decoder expects LLRs on a
        // known scale.
        let mean = llr.reduce(0, +) / Double(llr.count)
        let variance = llr.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(llr.count)
        guard variance > 0 else { return nil }
        let scale = (24 / variance).squareRoot()
        llr = llr.map { $0 * scale }
        let (codeword, failed) = FT8Codec.ldpcDecode(llr, maxIterations: ldpcIterations)
        guard failed == 0, let message = FT8Codec.checkCRC(Array(codeword[0 ..< FT8Codec.payloadBits])) else { return nil }
        // A valid codeword of all zeros is not a transmission.
        guard message.contains(1), let decoded = FT8Message.unpack(message) else { return nil }
        // Bits of symbols outside the capture have no likelihood either way.
        var bits: BitCount = (0, 0)
        for (i, value) in llr.enumerated() where value != 0 {
            bits.received += 1
            if (value < 0 ? 1 : 0) != codeword[i] { bits.corrected += 1 }
        }
        return (decoded, snr(s, c, codeword: codeword), bits)
    }

    /// SNR in 2500 Hz, the FT8 convention: mean power of the sent tones,
    /// less the noise, over the noise per bin, less the ratio of 2500 Hz to
    /// the 6.25 Hz noise bandwidth of one symbol. The noise per bin is the
    /// median over the slice (exponential noise power has median ln 2
    /// times its mean), which signals barely move.
    func snr(_ s: Spectrogram, _ c: Candidate, codeword: [UInt8]) -> Double {
        let message = Array(codeword[0 ..< FT8Codec.messageBits])
        let tones = FT8Codec.tones(for: message)
        var signal = 0.0
        var noise = 0.0
        var count = 0
        for (i, tone) in tones.enumerated() {
            let f = c.frame + 2 * i
            guard f >= 0, f < s.frames else { continue }
            signal += pow(10, Double(s.logPower[f][c.bin + 2 * tone]))
            noise += s.noiseFloor[f]
            count += 1
        }
        guard count > 0, noise > 0 else { return -30 }
        let sOverN = max(signal / noise - 1, 1e-3)
        return 10 * log10(sOverN) - 10 * log10(2500 / FT8Codec.toneSpacing)
    }

    // MARK: - Trial

    public var nominalBandwidthHz: Double { 8 * FT8Codec.toneSpacing }
    public var transmissionSeconds: Double { Double(FT8Codec.symbolCount * Self.symbolSamples) / Self.rate }
    /// Share of sync symbols received right that noise and other signals do
    /// not reach when a narrow band is searched (see DecodeTrialTests).
    static let clearSync = 0.6

    /// Share of the 21 sync symbols whose expected tone is the strongest of
    /// the eight. Unlike the search score, a strong signal of another kind
    /// cannot raise it by strength alone.
    func syncMatch(_ s: Spectrogram, _ c: Candidate) -> Double {
        var right = 0
        for start in FT8Codec.syncStarts {
            for (i, tone) in FT8Codec.costas.enumerated() {
                let f = c.frame + 2 * (start + i)
                guard f >= 0, f < s.frames else { continue }
                let row = s.logPower[f]
                if (0 ..< 8).allSatisfy({ $0 == tone || row[c.bin + 2 * $0] < row[c.bin + 2 * tone] }) { right += 1 }
            }
        }
        return Double(right) / Double(FT8Codec.syncStarts.count * FT8Codec.costas.count)
    }
    /// Every test signal decodes at this SNR or better (FT8SensitivityTests).
    static let neededSNRDB = -17.0

    public func attempt(_ input: DecoderInput, clearance: DecodeClearance) throws -> DecodeTrial {
        var trial = DecodeTrial(decoderID: descriptor.id, clearSync: Self.clearSync, neededSNRDB: Self.neededSNRDB,
                                heardSeconds: input.block.duration, neededSeconds: transmissionSeconds)
        guard let fc = input.block.centerFrequency else { return trial }
        let center = (input.lowerHz + input.upperHz) / 2
        let half = min(input.upperHz - input.lowerHz, Self.sliceWidth) / 2
        let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: Self.rate)
        trial.messages = decodeSlice(iq, sliceCenterHz: center, lowHz: -half, highHz: half)
        let s = spectrogram(iq)
        guard s.frames > 0 else { return trial }
        let reach = Int((half / Spectrogram.binHz).rounded(.down))
        let lowBin = max(0, Self.fftSize / 2 - reach), highBin = min(Self.fftSize - 1, Self.fftSize / 2 + reach)
        guard highBin - lowBin > 16 else { return trial }
        let found = candidates(s, lowBin: lowBin, highBin: highBin)
        trial.bestSync = found.map { syncMatch(s, $0) }.max() ?? 0
        var strongest = -Double.infinity
        for c in found where !trial.messages.isEmpty {
            guard let result = decodeCandidate(s, c), result.snr > strongest else { continue }
            strongest = result.snr
            trial.correctedBits = result.bits.corrected
            trial.receivedBits = result.bits.received
        }
        // Bins are half a tone apart, so each hertz is counted twice.
        var power: [Double] = []
        for f in 0 ..< s.frames where s.noiseFloor[f] > 0 {
            var sum = 0.0
            for b in lowBin ... highBin { sum += pow(10, Double(s.logPower[f][b])) / s.noiseFloor[f] - 1 }
            power.append(sum / 2)
        }
        if let ratio = DecodeTrial.strongestMean(power, length: 2 * FT8Codec.symbolCount) {
            let snr = DecodeTrial.snrDB(ratio: ratio, noiseBandwidthHz: FT8Codec.toneSpacing)
            trial.snrDB = snr
            trial.expectedBitErrorRate = DecodeTrial.expectedErrorRate(tones: 8, symbolSeconds: Double(Self.symbolSamples) / Self.rate, snrDB: snr)
        }
        return trial
    }
}
