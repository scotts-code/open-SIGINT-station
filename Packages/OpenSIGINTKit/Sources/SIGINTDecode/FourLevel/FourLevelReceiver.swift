// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Reads four-level FM at 4800 symbols a second from IQ at
/// `DStarDecoder.rate`: P25 Phase 1 and System Fusion. Two bits make a
/// symbol: 01 is +3, 00 is +1, 10 is -1 and 11 is -3.
struct FourLevelReceiver {
    static let sps = FMSync.samplesPerSymbol

    private let iq: [Float]
    /// Receive filter over the frequency, ten taps a symbol, sum 1.
    private let pulse: [Float]
    /// Cutoff of the channel filter on a signal whose carrier is known.
    private let cutoffHz: Double
    /// Frequency (hertz) before the carrier is known.
    private let wide: [Float]
    /// The same on a carrier offset, by offset in steps of 200 Hz.
    private var tuned: [Int: [Float]] = [:]

    init(iq: [Float], pulse: [Float], cutoffHz: Double) {
        self.iq = iq
        self.pulse = pulse
        self.cutoffHz = cutoffHz
        wide = Self.smooth(FMSync.frequency(iq, shiftHz: 0, cutoffHz: cutoffHz + 1_000), pulse)
    }

    /// Every place the sync pattern (48 or 40 bits, outer symbols only) fits,
    /// best of each cluster. `steps` is the range for one unit of the four levels.
    mutating func find(_ pattern: [UInt8], threshold: Double, steps: ClosedRange<Double>) -> [FMSync] {
        let signs = stride(from: 0, to: pattern.count, by: 2).map { UInt8(pattern[$0] == 0 ? 1 : 0) }
        var out: [FMSync] = []
        let last = wide.count - (signs.count - 1) * Self.sps
        guard last > 0 else { return [] }
        for s in 0 ..< last {
            guard let m = FMSync.match(signs, in: wide, at: s), m.quality >= threshold, steps.contains(abs(m.deviationHz) / 3) else { continue }
            if let previous = out.last, s - previous.sample < Self.sps {
                if m.quality > previous.quality { out[out.count - 1] = m }
            } else {
                out.append(m)
            }
        }
        // Again on the carrier, where the narrower filter keeps more noise out.
        return out.map { found in
            let (x, shift) = filtered(for: found)
            var best: FMSync?
            for s in (found.sample - 2) ... (found.sample + 2) {
                guard let m = FMSync.match(signs, in: x, at: s), (m.deviationHz > 0) == (found.deviationHz > 0) else { continue }
                if m.quality > best?.quality ?? 0 { best = m }
            }
            guard var better = best else { return found }
            better.offsetHz += shift
            return better
        }
    }

    /// Levels (-3, -1, +1 or +3 when clean) from the sync's first symbol on,
    /// as many as there are up to `count`.
    mutating func levels(at sync: FMSync, count: Int) -> [Float] {
        let (x, shift) = filtered(for: sync)
        let offset = Float(sync.offsetHz - shift), scale = Float(3 / sync.deviationHz)
        let there = max(0, min(count, (x.count - 1 - sync.sample) / Self.sps + 1))
        return (0 ..< there).map { (x[sync.sample + $0 * Self.sps] - offset) * scale }
    }

    /// Two soft bits a symbol, +1 for a clean 1.
    static func softBits(_ levels: [Float]) -> [Float] {
        levels.flatMap { [min(max(-$0, -1), 1), min(max(abs($0) - 2, -1), 1)] }
    }

    private mutating func filtered(for sync: FMSync) -> ([Float], Double) {
        let key = Int((sync.offsetHz / 200).rounded())
        let shift = Double(key) * 200
        if let ready = tuned[key] { return (ready, shift) }
        let made = Self.smooth(FMSync.frequency(iq, shiftHz: shift, cutoffHz: cutoffHz), pulse)
        tuned[key] = made
        return (made, shift)
    }

    private static func smooth(_ x: [Float], _ taps: [Float]) -> [Float] {
        let before = taps.count / 2
        guard x.count >= taps.count else { return [Float](repeating: 0, count: x.count) }
        var out = [Float](repeating: 0, count: x.count)
        x.withUnsafeBufferPointer { x in
            taps.withUnsafeBufferPointer { taps in
                for k in before ..< x.count - (taps.count - before) {
                    var sum: Float = 0
                    for j in 0 ..< taps.count { sum += taps[j] * x[k - before + j] }
                    out[k] = sum
                }
            }
        }
        return out
    }
}

/// Makes four-level FM test signals. open-SIGINT-station never transmits.
enum FourLevelModulator {
    /// The frequency pulse of one symbol at `t` symbols from its middle,
    /// from its spectrum (cycles per symbol), which ends at `edge`.
    static func pulse(edge: Double, _ spectrum: (Double) -> Double) -> [Double] {
        let steps = 200
        return (0 ... 800).map { i in
            let t = Double(i) / 100
            var sum = 0.0
            for k in 0 ..< steps {
                let f = (Double(k) + 0.5) * edge / Double(steps)
                sum += 2 * spectrum(f) * cos(2 * Double.pi * f * t) * edge / Double(steps)
            }
            return sum
        }
    }

    /// Raised cosine with roll-off 0.2.
    static func raisedCosine(_ f: Double) -> Double {
        if f <= 0.4 { return 1 }
        return f >= 0.6 ? 0 : 0.5 + 0.5 * cos(Double.pi * (f - 0.4) / 0.2)
    }

    /// Interleaved IQ of `bits` starting `startTime` seconds into a buffer of
    /// `duration` seconds. `stepHz` is one unit of the four levels.
    static func waveform(bits: [UInt8], pulse: [Double], stepHz: Double, offsetHz: Double, sampleRate: Double, amplitude: Double,
                         startTime: Double, duration: Double) -> [Float] {
        let levels: [Double] = stride(from: 0, to: bits.count - 1, by: 2).map { (bits[$0] == 1 ? -1 : 1) * (bits[$0 + 1] == 1 ? 3 : 1) }
        let n = Int((duration * sampleRate).rounded()), first = Int((startTime * sampleRate).rounded())
        var out = [Float](repeating: 0, count: 2 * n)
        let perSample = DStarCodec.symbolRate / sampleRate
        var theta = 0.7
        for k in 0 ..< Int(Double(levels.count) / perSample) where first + k >= 0 && first + k < n {
            let t = Double(k) * perSample
            let i = Int(t)
            var level = 0.0
            for j in max(0, i - 7) ... min(levels.count - 1, i + 7) {
                let place = abs(t - Double(j) - 0.5) * 100
                guard place < 799 else { continue }
                let at = Int(place), part = place - Double(at)
                level += levels[j] * (pulse[at] * (1 - part) + pulse[at + 1] * part)
            }
            theta += 2 * Double.pi * (offsetHz + level * stepHz) / sampleRate
            out[2 * (first + k)] = Float(amplitude * cos(theta))
            out[2 * (first + k) + 1] = Float(amplitude * sin(theta))
        }
        return out
    }
}

/// The extended Golay (24,12) code of P25 and System Fusion, generator
/// 0xC75 (ALE uses the other one). It puts up to three wrong bits right.
enum GolayC75 {
    static func encode(_ data: UInt32) -> UInt32 {
        var rest = data << 11
        for i in stride(from: 22, through: 11, by: -1) where rest >> UInt32(i) & 1 == 1 { rest ^= 0xC75 << UInt32(i - 11) }
        let word = data << 11 | rest
        return word << 1 | UInt32(word.nonzeroBitCount & 1)
    }

    private static let codebook: [UInt32] = (0 ..< 4_096).map { encode($0) }

    /// nil when more than three bits are wrong.
    static func decode(_ word: UInt32) -> (data: UInt32, errors: Int)? {
        for (data, code) in codebook.enumerated() {
            let errors = (code ^ word).nonzeroBitCount
            if errors <= 3 { return (UInt32(data), errors) }
        }
        return nil
    }
}

/// Bits as numbers, first bit highest.
enum BitField {
    static func value(_ bits: some Sequence<UInt8>) -> UInt64 { bits.reduce(0) { $0 << 1 | UInt64($1) } }

    static func bits(_ value: UInt64, count: Int) -> [UInt8] { (0 ..< count).map { UInt8(value >> UInt64(count - 1 - $0) & 1) } }

    static func bytes(_ bits: [UInt8]) -> [UInt8] {
        stride(from: 0, to: bits.count - 7, by: 8).map { UInt8(value(bits[$0 ..< $0 + 8])) }
    }

    /// Hard decisions.
    static func value(soft: ArraySlice<Float>) -> UInt64 { soft.reduce(0) { $0 << 1 | ($1 > 0 ? 1 : 0) } }

    /// The data of the code word that fits the soft bits best.
    static func closest(_ soft: ArraySlice<Float>, in codebook: [[Float]]) -> UInt8 {
        var best: Float = -.infinity
        var data = 0
        for (i, word) in codebook.enumerated() {
            var sum: Float = 0
            for (a, b) in zip(soft, word) { sum += a * b }
            if sum > best { (best, data) = (sum, i) }
        }
        return UInt8(data)
    }
}
