// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Finds and reads the transmissions of one `SlotMode` in a band of IQ:
/// looks for the known tones, settles time and frequency, reads the bits
/// with error correction, and takes each transmission out of the signal
/// before it looks for weaker ones under it.
struct SlotReceiver {
    let mode: SlotMode

    /// Places tried per stretch of time and slice of band.
    static let candidates = 120
    /// Searches of a stretch, each with what was read before taken out.
    static let passes = 3
    /// How far the known tones must stand out to be tried, in standard deviations of noise.
    static let leastScore = 4.0

    /// Largest share of wrong bits in a message found by a search. Codewords
    /// found in voice and noise had 29% or more, real ones up to 26%.
    static let mostSearchedErrors = 0.27

    struct Reading: Equatable {
        /// The message bits, without the CRC.
        var message: [UInt8]
        /// First symbol, seconds from the start of the input.
        var time: Double
        /// Radio frequency of the lowest tone.
        var frequencyHz: Double
        /// In 2500 Hz.
        var snrDB: Double
        /// Bits heard, and those the error correction changed.
        var receivedBits: Int
        var correctedBits: Int
        /// Power of the sent tones over that of the others.
        var ratio: Double
        /// Whether the error correction settled without a search.
        var settled: Bool
    }

    /// Slices of the band, each no wider than the working rate carries, as
    /// the center and the lowest tone's range around it.
    private func slices(_ lower: Double, _ upper: Double) -> [(center: Double, low: Double, high: Double)] {
        let width = mode.bandwidth, most = 0.76 * mode.rate
        guard upper - lower >= width else { return [] }
        var out: [(Double, Double, Double)] = []
        var lo = lower
        while true {
            let hi = min(upper, lo + most)
            let center = (lo + hi) / 2
            out.append((center, lo - center, hi - width - center))
            if hi >= upper { return out }
            lo = hi - width
        }
    }

    /// Everything read, by time. `accept` says whether the bits make sense as a message.
    func read(_ input: DecoderInput, accept: ([UInt8]) -> Bool) -> [Reading] {
        guard let fc = input.block.centerFrequency else { return [] }
        var out: [Reading] = []
        for slice in slices(input.lowerHz, input.upperHz) {
            let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: slice.center - fc, outputRate: mode.rate)
            for reading in read(iq, centerHz: slice.center, low: slice.low, high: slice.high, accept: accept) {
                // Slices and stretches overlap, so the same one may be read twice.
                if let i = out.firstIndex(where: { same($0, reading) }) {
                    if reading.ratio > out[i].ratio { out[i] = reading }
                } else {
                    out.append(reading)
                }
            }
        }
        return out.sorted { ($0.time, $0.frequencyHz) < ($1.time, $1.frequencyHz) }
    }

    private func same(_ a: Reading, _ b: Reading) -> Bool {
        a.message == b.message && abs(a.time - b.time) < 2 * mode.symbolSeconds && abs(a.frequencyHz - b.frequencyHz) < 2 * mode.toneSpacing
    }

    /// Where a transmission may start, samples: one block of known tones may be missing at either end.
    private func starts(_ count: Int) -> ClosedRange<Int>? {
        let missing = mode.syncTones[0].count * mode.symbolSamples
        let last = count - mode.symbols * mode.symbolSamples + missing
        return last >= -missing ? -missing ... last : nil
    }

    private func read(_ iq: [Float], centerHz: Double, low: Double, high: Double, accept: ([UInt8]) -> Bool) -> [Reading] {
        let count = iq.count / 2
        guard let range = starts(count) else { return [] }
        // Long inputs a slot at a time, so weak signals do not compete with
        // everything else heard.
        let period = Int(mode.period * mode.rate), length = mode.symbols * mode.symbolSamples
        var out: [Reading] = []
        var from = range.lowerBound
        while from <= range.upperBound {
            let whole = range.upperBound - from <= period * 3 / 2
            let to = whole ? range.upperBound : from + period
            let first = max(0, from - mode.symbolSamples), last = min(count, to + length + 2 * mode.symbolSamples)
            var part = Array(iq[(2 * first) ..< (2 * last)])
            for var reading in read(stretch: &part, starts: (from - first) ... (to - first), centerHz: centerHz, low: low, high: high, accept: accept) {
                reading.time += Double(first) / mode.rate
                if !out.contains(where: { same($0, reading) }) { out.append(reading) }
            }
            from = to + 1
        }
        return out
    }

    private func read(stretch iq: inout [Float], starts: ClosedRange<Int>, centerHz: Double, low: Double, high: Double,
                      accept: ([UInt8]) -> Bool) -> [Reading] {
        let count = Int32(iq.count / 2)
        let noise = dsp_slot_noise(iq, count, Int32(mode.symbolSamples), low / mode.rate, (high + mode.bandwidth) / mode.rate)
        guard noise > 0 else { return [] }
        var c = mode.c
        var spectra = [Float](repeating: 0, count: 2 * mode.symbols * mode.tones)
        var word = [UInt8](repeating: 0, count: mode.code.bits)
        var out: [Reading] = []
        for _ in 0 ..< Self.passes {
            var found = search(iq, starts: starts, low: low, high: high)
            var read: [dsp_slot_candidate] = []
            for i in found.indices {
                if read.contains(where: { abs($0.start - found[i].start) < 2 * Double(mode.symbolSamples)
                        && abs($0.frequency - found[i].frequency) * Double(mode.symbolSamples) < 1 }) { continue }
                guard dsp_slot_refine(&c, iq, count, &found[i], &spectra) >= mode.leastSync else { continue }
                for joined in mode.joins {
                    let how = dsp_slot_read(&c, mode.code.handle, spectra, Int32(joined), 4, 2, &word)
                    guard how > 0 else { continue }
                    let tones = mode.channelTones(codeword: word).map(Int32.init)
                    let fit = dsp_slot_measure(&c, spectra, tones)
                    let message = Array(word[mode.code.payloadStart ..< mode.code.payloadStart + mode.code.messageBits])
                    guard fit.ratio >= (how == 1 ? mode.leastRatio.settled : mode.leastRatio.searched),
                          how == 1 || Double(fit.wrong_bits) <= Self.mostSearchedErrors * Double(fit.bits), accept(message) else { continue }
                    dsp_slot_subtract(&c, tones, found[i].start, found[i].frequency, 8, &iq, count)
                    // The other tones tell the noise where the signal is, but
                    // also hold what a strong signal spills; the band's noise is
                    // too high when it changed meanwhile, or signals fill the band.
                    let beside = fit.power / fit.ratio / 1024 * Double(mode.symbolSamples)
                    out.append(Reading(message: message, time: found[i].start / mode.rate, frequencyHz: centerHz + found[i].frequency * mode.rate,
                                       snrDB: snr(power: fit.power / 1024, noise: min(noise, beside)),
                                       receivedBits: Int(fit.bits), correctedBits: Int(fit.wrong_bits), ratio: fit.ratio, settled: how == 1))
                    read.append(found[i])
                    break
                }
            }
            if read.isEmpty { break }
        }
        return out
    }

    private func search(_ iq: [Float], starts: ClosedRange<Int>, low: Double, high: Double) -> [dsp_slot_candidate] {
        var c = mode.c
        var found = [dsp_slot_candidate](repeating: dsp_slot_candidate(), count: Self.candidates)
        let n = dsp_slot_search(&c, iq, Int32(iq.count / 2), low / mode.rate, high / mode.rate, Int32(starts.lowerBound), Int32(starts.upperBound),
                                Self.leastScore, &found, Int32(found.count))
        return Array(found[0 ..< Int(n)])
    }

    /// - Parameters:
    ///   - power: signal and noise in one tone, for a signal of power 1.
    ///   - noise: noise power of one sample.
    private func snr(power: Double, noise: Double) -> Double {
        let signal = max(power - noise / Double(mode.symbolSamples), 1e-3 * power)
        return 10 * log10(signal / (noise * 2500 / mode.rate))
    }

    // MARK: Trial

    /// Fills in what there is to say about a band where this mode was tried.
    func measure(_ input: DecoderInput, readings: [Reading], into trial: inout DecodeTrial) {
        guard let fc = input.block.centerFrequency else { return }
        if let strongest = readings.max(by: { $0.snrDB < $1.snrDB }) {
            trial.correctedBits = strongest.correctedBits
            trial.receivedBits = strongest.receivedBits
        }
        let center = (input.lowerHz + input.upperHz) / 2
        let half = min(input.upperHz - input.lowerHz, 0.76 * mode.rate) / 2
        let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: mode.rate)
        let count = Int32(iq.count / 2)
        guard let range = starts(iq.count / 2), 2 * half >= mode.bandwidth else { return }
        var c = mode.c
        var spectra = [Float](repeating: 0, count: 2 * mode.symbols * mode.tones)
        for var candidate in search(iq, starts: range, low: -half, high: half - mode.bandwidth).prefix(30) {
            trial.bestSync = max(trial.bestSync, dsp_slot_refine(&c, iq, count, &candidate, &spectra))
        }
        let size = mode.symbolSamples
        guard let fft = dsp_fft_create(Int32(size)) else { return }
        defer { dsp_fft_destroy(fft) }
        let noise = dsp_slot_noise(iq, count, Int32(size), -half / mode.rate, half / mode.rate) * Double(size)
        guard noise > 0 else { return }
        let reach = Int(half / mode.toneSpacing)
        var out = [Float](repeating: 0, count: 2 * size)
        var power: [Double] = []
        for s in stride(from: 0, through: Int(count) - size, by: size) {
            dsp_fft_forward(fft, Array(iq[(2 * s) ..< (2 * (s + size))]), &out)
            var sum = 0.0
            for b in -reach ... reach {
                let k = (b + size) % size
                sum += Double(out[2 * k] * out[2 * k] + out[2 * k + 1] * out[2 * k + 1]) / noise - 1
            }
            power.append(sum)
        }
        if let ratio = DecodeTrial.strongestMean(power, length: mode.symbols) {
            // A signal that was read is known better than the whole band is.
            let snr = readings.map(\.snrDB).max() ?? DecodeTrial.snrDB(ratio: ratio, noiseBandwidthHz: mode.toneSpacing)
            trial.snrDB = snr
            trial.expectedBitErrorRate = DecodeTrial.expectedErrorRate(tones: mode.tones, symbolSeconds: mode.symbolSeconds, snrDB: snr)
        }
    }
}
