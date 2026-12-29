// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// WSPR transmit waveform (continuous-phase 4-FSK, 1.4648 Hz spacing,
/// 0.683 s symbols) as complex baseband, for test signals.
public enum WSPRModulator {
    public static func waveform(symbols: [Int], baseHz: Double, sampleRate: Double, amplitude: Double = 1,
                                startTime: Double = 0, duration: Double, phase: Double = 0) -> [Float] {
        let n = Int((duration * sampleRate).rounded())
        var out = [Float](repeating: 0, count: 2 * n)
        let first = Int((startTime * sampleRate).rounded())
        let perSymbol = WSPRCodec.symbolPeriod * sampleRate
        let count = Int((Double(symbols.count) * perSymbol).rounded())
        var theta = phase
        for k in 0 ..< count where first + k >= 0 && first + k < n {
            let s = min(symbols.count - 1, Int(Double(k) / perSymbol))
            theta += 2 * Double.pi * (baseHz + Double(symbols[s]) * WSPRCodec.toneSpacing) / sampleRate
            out[2 * (first + k)] = Float(amplitude * cos(theta))
            out[2 * (first + k) + 1] = Float(amplitude * sin(theta))
        }
        return out
    }
}

/// WSPR receiver: symbol-matched spectrogram, sync-vector correlation over
/// time and frequency, soft bits from the tone powers, Fano sequential
/// decoding. Frequency drift is not searched yet: a transmitter drifting
/// more than about 1 Hz over the 110.6 s transmission may not decode.
public struct WSPRDecoder: TrialDecoder {
    public let descriptor = DecoderDescriptor(
        id: "wspr", name: "WSPR", modes: ["wspr", "amateur"], minimumSampleRate: 375,
        summary: "Amateur WSPR beacons: 4-FSK, 1.46 Hz tones, 110.6 s transmissions; decodes call, locator and power"
    )

    /// 256 samples per symbol.
    static let rate = 375.0
    static let symbolSamples = 256
    /// Half-symbol steps, quarter-tone bins.
    static let hop = 128
    static let fftSize = 1024
    static let binsPerTone = 4
    static let sliceWidth = 300.0

    public var maxCandidates = 30
    public var minimumSyncScore = 0.1

    public init() {}

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency else { return [] }
        var results: [DecodedMessage] = []
        var seen = Set<String>()
        var lo = input.lowerHz
        while lo < input.upperHz {
            let hi = min(input.upperHz, lo + Self.sliceWidth)
            let center = (lo + hi) / 2
            let bb = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: Self.rate)
            for m in decodeSlice(bb, centerHz: center, lowHz: lo - center, highHz: hi - center) where seen.insert(m.text).inserted {
                results.append(m)
            }
            if hi >= input.upperHz { break }
            lo = hi - 10
        }
        return results.sorted { $0.frequencyHz < $1.frequencyHz }
    }

    /// Linear power, [frame][bin], bins from -rate/2 up.
    func spectrogram(_ iq: [Float]) -> [[Float]] {
        let n = iq.count / 2
        guard let fft = dsp_fft_create(Int32(Self.fftSize)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        var frames: [[Float]] = []
        var buffer = [Float](repeating: 0, count: 2 * Self.fftSize)
        var out = [Float](repeating: 0, count: 2 * Self.fftSize)
        var start = 0
        while start + Self.symbolSamples <= n {
            for i in 0 ..< 2 * Self.fftSize { buffer[i] = 0 }
            for i in 0 ..< 2 * Self.symbolSamples { buffer[i] = iq[2 * start + i] }
            dsp_fft_forward(fft, buffer, &out)
            var row = [Float](repeating: 0, count: Self.fftSize)
            for k in 0 ..< Self.fftSize {
                let src = (k + Self.fftSize / 2) % Self.fftSize
                row[k] = out[2 * src] * out[2 * src] + out[2 * src + 1] * out[2 * src + 1]
            }
            frames.append(row)
            start += Self.hop
        }
        return frames
    }

    /// What a search saw besides its messages, for `attempt`.
    struct SearchFigures {
        var bestSync = 0.0
        /// Data bits received wrong, of those received, in the strongest message.
        var corrected: Int?
        var received: Int?
        /// Power in the searched band over the noise per tone, per frame.
        var bandPower: [Double] = []
        var strongest = -Double.infinity
    }

    func decodeSlice(_ iq: [Float], centerHz: Double, lowHz: Double, highHz: Double) -> [DecodedMessage] {
        var figures = SearchFigures()
        return decodeSlice(iq, centerHz: centerHz, lowHz: lowHz, highHz: highHz, figures: &figures)
    }

    func decodeSlice(_ iq: [Float], centerHz: Double, lowHz: Double, highHz: Double, figures: inout SearchFigures) -> [DecodedMessage] {
        var s = spectrogram(iq)
        guard s.count > 2 * WSPRCodec.symbolCount / 2 else { return [] }
        // Normalize each frame by its median bin (noise), so powers are in
        // units of the noise per bin.
        var noise: [Float] = []
        let keepLo = Int(Double(Self.fftSize) * 0.15), keepHi = Int(Double(Self.fftSize) * 0.85)
        for f in 0 ..< s.count {
            var v = Array(s[f][keepLo ..< keepHi])
            v.sort()
            let floor = max(v[v.count / 2] / Float(log(2.0)), 1e-20)
            noise.append(floor)
            for b in 0 ..< Self.fftSize { s[f][b] /= floor }
        }
        let binHz = Self.rate / Double(Self.fftSize)
        let lowBin = max(keepLo, Int((lowHz / binHz).rounded(.up)) + Self.fftSize / 2)
        let highBin = min(keepHi, Int((highHz / binHz).rounded(.down)) + Self.fftSize / 2) - 3 * Self.binsPerTone
        guard highBin > lowBin else { return [] }
        for f in 0 ..< s.count {
            var sum = 0.0
            for b in lowBin ... highBin + 3 * Self.binsPerTone { sum += Double(s[f][b]) - 1 }
            figures.bandPower.append(sum / Double(Self.binsPerTone))
        }

        // Sync correlation: symbol i sits at frame f0 + 2 i.
        let span = 2 * (WSPRCodec.symbolCount - 1)
        let lastFrame = s.count - 1 - span
        guard lastFrame >= 0 else { return [] }
        var cands: [(frame: Int, bin: Int, score: Double)] = []
        for f0 in 0 ... lastFrame {
            for bin in lowBin ... highBin {
                var score = 0.0
                for i in 0 ..< WSPRCodec.symbolCount {
                    let row = s[f0 + 2 * i]
                    let p0 = Double(row[bin]) + Double(row[bin + 2 * Self.binsPerTone])
                    let p1 = Double(row[bin + Self.binsPerTone]) + Double(row[bin + 3 * Self.binsPerTone])
                    let d = (p1 - p0) / (p1 + p0 + 1e-9)
                    score += WSPRCodec.sync[i] == 1 ? d : -d
                }
                score /= Double(WSPRCodec.symbolCount)
                if score >= minimumSyncScore { cands.append((f0, bin, score)) }
            }
        }
        cands.sort { $0.score > $1.score }
        figures.bestSync = cands.first?.score ?? 0
        var kept: [(frame: Int, bin: Int, score: Double)] = []
        for c in cands {
            if kept.contains(where: { abs($0.frame - c.frame) <= 2 && abs($0.bin - c.bin) <= Self.binsPerTone }) { continue }
            kept.append(c)
            if kept.count >= maxCandidates { break }
        }

        var out: [DecodedMessage] = []
        var decodedAt: [Int] = []
        for c in kept {
            if decodedAt.contains(where: { abs($0 - c.bin) <= 2 * Self.binsPerTone }) { continue }
            // Soft bits: the data bit chooses tone sync or sync + 2.
            var channelLLR = [Double](repeating: 0, count: WSPRCodec.symbolCount)
            var signal = 0.0
            for i in 0 ..< WSPRCodec.symbolCount {
                let row = s[c.frame + 2 * i]
                let sy = Int(WSPRCodec.sync[i])
                let a = Double(row[c.bin + sy * Self.binsPerTone])
                let b = Double(row[c.bin + (sy + 2) * Self.binsPerTone])
                // Non-coherent FSK, noise-normalized powers: log I0(2 sqrt(P))
                // is about 2 sqrt(P) for strong tones; use the difference of
                // square roots, which behaves at both ends.
                channelLLR[i] = 2 * (a.squareRoot() - b.squareRoot())
                signal += max(a, b) - 1
            }
            // Coded bit k was sent at channel position interleave[k].
            var llr = [Double](repeating: 0, count: WSPRCodec.symbolCount)
            for (k, pos) in WSPRCodec.interleave.enumerated() { llr[k] = channelLLR[pos] }
            guard let bits = WSPRCodec.fanoDecode(llr), let message = WSPRCodec.unpack(bits) else { continue }
            // Confirm: re-encode and check the symbols mostly agree.
            guard let symbols = try? WSPRCodec.symbols(for: message) else { continue }
            var agree = 0
            for i in 0 ..< WSPRCodec.symbolCount {
                let row = s[c.frame + 2 * i]
                var best = 0
                for t in 1 ..< 4 where row[c.bin + t * Self.binsPerTone] > row[c.bin + best * Self.binsPerTone] { best = t }
                if best == symbols[i] { agree += 1 }
            }
            guard agree >= 60 else { continue }
            decodedAt.append(c.bin)
            let snr = 10 * log10(max(signal / Double(WSPRCodec.symbolCount), 1e-3)) - 10 * log10(2500 / WSPRCodec.toneSpacing)
            if snr > figures.strongest {
                figures.strongest = snr
                figures.received = WSPRCodec.symbolCount
                // A symbol's upper bit is the data bit; its likelihood is
                // negative when a 1 was received.
                figures.corrected = (0 ..< WSPRCodec.symbolCount).filter { (channelLLR[$0] < 0 ? 1 : 0) != symbols[$0] >> 1 }.count
            }
            let freq = centerHz + (Double(c.bin - Self.fftSize / 2)) * binHz
            out.append(DecodedMessage(decoderID: descriptor.id, timeOffset: Double(c.frame * Self.hop) / Self.rate,
                                      frequencyHz: freq, snrDB: snr, text: message.text,
                                      fields: ["call": message.callsign, "locator": message.locator, "powerDBm": String(message.powerDBm)]))
        }
        return out
    }

    // MARK: - Trial

    public var nominalBandwidthHz: Double { 4 * WSPRCodec.toneSpacing }
    public var transmissionSeconds: Double { Double(WSPRCodec.symbolCount) * WSPRCodec.symbolPeriod }
    /// Sync correlation that noise does not reach when a narrow band is
    /// searched (see DecodeTrialTests).
    static let clearSync = 0.3
    /// Every test signal decodes at this SNR or better (WSPRDecoderTests).
    static let neededSNRDB = -26.0

    public func attempt(_ input: DecoderInput, clearance: DecodeClearance) throws -> DecodeTrial {
        var trial = DecodeTrial(decoderID: descriptor.id, clearSync: Self.clearSync, neededSNRDB: Self.neededSNRDB,
                                heardSeconds: input.block.duration, neededSeconds: transmissionSeconds)
        guard let fc = input.block.centerFrequency else { return trial }
        let center = (input.lowerHz + input.upperHz) / 2
        let half = min(input.upperHz - input.lowerHz, Self.sliceWidth) / 2
        let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: Self.rate)
        var figures = SearchFigures()
        trial.messages = decodeSlice(iq, centerHz: center, lowHz: -half, highHz: half, figures: &figures)
        trial.bestSync = figures.bestSync
        trial.correctedBits = figures.corrected
        trial.receivedBits = figures.received
        if let ratio = DecodeTrial.strongestMean(figures.bandPower, length: 2 * WSPRCodec.symbolCount) {
            let snr = DecodeTrial.snrDB(ratio: ratio, noiseBandwidthHz: WSPRCodec.toneSpacing)
            trial.snrDB = snr
            // The sync bit is known, so each symbol is a choice of two tones.
            trial.expectedBitErrorRate = DecodeTrial.expectedErrorRate(tones: 2, symbolSeconds: WSPRCodec.symbolPeriod, snrDB: snr)
        }
        return trial
    }
}
