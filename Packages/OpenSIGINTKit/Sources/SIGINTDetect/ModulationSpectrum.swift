// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// The spectrum of a band's power over time: which rates the noise floor
/// (or the whole band) is modulated at. Mains-powered sources often show up
/// at 50 or 60 Hz and their harmonics, because switching and arcing follow
/// the supply cycle.
///
/// The waterfall's own lines come only 30 times a second, which cannot show
/// anything above 15 Hz and would fold 60 Hz down to 0. So this works from
/// the raw signal: the band is cut out, split into short blocks at a few
/// kilohertz, and each block's level taken (the median over a short FFT for
/// `.median`, which ignores narrow carriers, or the mean power for
/// `.totalPower`). The power spectrum of that series is averaged over
/// segments (Welch's method, Hann window, half overlap).
public struct ModulationSpectrum: Sendable, Equatable {
    public enum Level: String, CaseIterable, Identifiable, Sendable, Codable {
        /// Median of a short FFT per block: the noise floor's level.
        case median
        /// Mean power of each block: everything in the band.
        case totalPower

        public var id: String { rawValue }
        public var name: String { self == .median ? "Median (noise floor)" : "Total power" }
    }

    /// Power in dB (arbitrary reference), from 0 Hz up to `envelopeRate / 2`.
    public var powerDB: [Float]
    /// Hertz between points.
    public var resolution: Double
    /// Rate of the level series, hertz.
    public var envelopeRate: Double
    /// Segments averaged.
    public var segments: Int
    /// Seconds of signal used.
    public var duration: Double
    public var level: Level
    /// Median of `powerDB` above 2 Hz: the floor peaks are measured against.
    public var floorDB: Float

    public init(powerDB: [Float], resolution: Double, envelopeRate: Double, segments: Int, duration: Double, level: Level) {
        self.powerDB = powerDB
        self.resolution = resolution
        self.envelopeRate = envelopeRate
        self.segments = segments
        self.duration = duration
        self.level = level
        let skip = min(Int((2 / max(resolution, 1e-9)).rounded(.up)), max(powerDB.count - 1, 0))
        let rest = Array(powerDB[skip...]).sorted()
        floorDB = rest.isEmpty ? 0 : rest[rest.count / 2]
    }

    /// - Parameters:
    ///   - samples: interleaved IQ of the band (already cut out), at `sampleRate`.
    ///   - envelopeRate: wanted rate of the level series; the actual rate is
    ///     `sampleRate` divided by a whole number.
    ///   - segmentSeconds: length of each averaged segment; the resolution is
    ///     about its inverse.
    ///   - zones: background zones as offsets from the center, hertz. When
    ///     set, the median level uses only the short-FFT bins inside them.
    public init?(samples: [Float], sampleRate: Double, level: Level = .median, envelopeRate: Double = 2_000,
                 segmentSeconds: Double = 2, zones: [ClosedRange<Double>] = []) {
        let count = samples.count / 2
        guard sampleRate > 0, count > 0 else { return nil }
        let hop = max(Int((sampleRate / envelopeRate).rounded(.down)), 1)
        let rate = sampleRate / Double(hop)
        let envelope = Self.levels(samples: samples, hop: hop, level: level, sampleRate: sampleRate, zones: zones)
        var n = 16
        while n * 2 <= Int(rate * segmentSeconds) && n < 1 << 20 { n *= 2 }
        guard envelope.count >= n else { return nil }
        guard let fft = dsp_fft_create(Int32(n)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        var window = [Float](repeating: 0, count: n)
        dsp_window_fill(DSP_WINDOW_HANN, Int32(n), &window)
        let mean = envelope.reduce(0, +) / Float(envelope.count)
        var sum = [Double](repeating: 0, count: n / 2 + 1)
        var buffer = [Float](repeating: 0, count: 2 * n)
        var segments = 0
        var start = 0
        while start + n <= envelope.count {
            for i in 0 ..< n {
                buffer[2 * i] = (envelope[start + i] - mean) * window[i]
                buffer[2 * i + 1] = 0
            }
            buffer.withUnsafeMutableBufferPointer { b in dsp_fft_forward(fft, b.baseAddress, b.baseAddress) }
            for k in 0 ... n / 2 {
                let re = Double(buffer[2 * k]), im = Double(buffer[2 * k + 1])
                sum[k] += re * re + im * im
            }
            segments += 1
            start += n / 2
        }
        var power = [Float](repeating: -300, count: n / 2 + 1)
        for k in 0 ... n / 2 {
            let p = sum[k] / Double(segments)
            power[k] = p > 0 ? Float(10 * log10(p)) : -300
        }
        self.init(powerDB: power, resolution: rate / Double(n), envelopeRate: rate, segments: segments,
                  duration: Double(count) / sampleRate, level: level)
    }

    /// The level series: one value per `hop` samples, in dB.
    static func levels(samples: [Float], hop: Int, level: Level, sampleRate: Double = 0,
                       zones: [ClosedRange<Double>] = []) -> [Float] {
        let count = samples.count / 2
        let blocks = count / hop
        var out = [Float](repeating: 0, count: blocks)
        switch level {
        case .totalPower:
            samples.withUnsafeBufferPointer { iq in
                for b in 0 ..< blocks {
                    var sum: Float = 0
                    for i in (b * hop) ..< ((b + 1) * hop) { sum += iq[2 * i] * iq[2 * i] + iq[2 * i + 1] * iq[2 * i + 1] }
                    out[b] = 10 * log10(max(sum / Float(hop), 1e-20))
                }
            }
        case .median:
            // A short FFT over each block (at most 64 points, 256 with zones
            // so narrow zones still hold bins), median bin.
            var size = 16
            while size * 2 <= min(hop, zones.isEmpty ? 64 : 256) { size *= 2 }
            guard hop >= 16, let fft = dsp_fft_create(Int32(size)) else {
                return levels(samples: samples, hop: hop, level: .totalPower)
            }
            defer { dsp_fft_destroy(fft) }
            var window = [Float](repeating: 0, count: size)
            dsp_window_fill(DSP_WINDOW_HANN, Int32(size), &window)
            var frame = [Float](repeating: 0, count: 2 * size)
            // FFT bins (natural order: 0 is DC) whose frequency lies in a zone.
            var picked: [Int] = []
            if !zones.isEmpty && sampleRate > 0 {
                for k in 0 ..< size {
                    let f = Double(k < size / 2 ? k : k - size) * sampleRate / Double(size)
                    if zones.contains(where: { $0.contains(f) }) { picked.append(k) }
                }
            }
            if picked.isEmpty { picked = Array(0 ..< size) }
            var bins = [Float](repeating: 0, count: picked.count)
            for b in 0 ..< blocks {
                let start = b * hop + (hop - size) / 2
                for i in 0 ..< size {
                    frame[2 * i] = samples[2 * (start + i)] * window[i]
                    frame[2 * i + 1] = samples[2 * (start + i) + 1] * window[i]
                }
                frame.withUnsafeMutableBufferPointer { f in dsp_fft_forward(fft, f.baseAddress, f.baseAddress) }
                for (j, k) in picked.enumerated() { bins[j] = frame[2 * k] * frame[2 * k] + frame[2 * k + 1] * frame[2 * k + 1] }
                bins.sort()
                out[b] = 10 * log10(max(bins[bins.count / 2], 1e-20))
            }
        }
        return out
    }

    /// Level at a frequency (nearest point), dB.
    public func level(at frequency: Double) -> Float? {
        let k = Int((frequency / resolution).rounded())
        return powerDB.indices.contains(k) ? powerDB[k] : nil
    }

    /// The strongest point within `tolerance` of `frequency`, dB above the floor.
    public func excess(near frequency: Double, tolerance: Double = 1) -> (frequency: Double, excessDB: Float)? {
        let low = max(Int(((frequency - tolerance) / resolution).rounded(.down)), 1)
        let high = min(Int(((frequency + tolerance) / resolution).rounded(.up)), powerDB.count - 1)
        guard high >= low else { return nil }
        var best = low
        for k in low ... high where powerDB[k] > powerDB[best] { best = k }
        return (Double(best) * resolution, powerDB[best] - floorDB)
    }

    /// A peak standing above the floor.
    public struct Peak: Sendable, Equatable {
        public var frequency: Double
        public var excessDB: Float
        /// "60 Hz × 2" when it sits on a mains harmonic.
        public var mains: String?
    }

    /// Local maxima at least `threshold` dB above the floor, strongest first.
    public func peaks(threshold: Float = 6, limit: Int = 8, from lowest: Double = 2) -> [Peak] {
        let start = max(Int((lowest / resolution).rounded(.up)), 1)
        guard powerDB.count > start + 2 else { return [] }
        var found: [Peak] = []
        for k in start ..< (powerDB.count - 1) where powerDB[k] > powerDB[k - 1] && powerDB[k] >= powerDB[k + 1] {
            let excess = powerDB[k] - floorDB
            guard excess >= threshold else { continue }
            let f = Double(k) * resolution
            found.append(Peak(frequency: f, excessDB: excess, mains: Self.mainsLabel(f, tolerance: max(1.5 * resolution, 0.5))))
        }
        return Array(found.sorted { $0.excessDB > $1.excessDB }.prefix(limit))
    }

    /// Which mains harmonic a frequency is on, if any: "60 Hz × 3".
    public static func mainsLabel(_ frequency: Double, tolerance: Double) -> String? {
        for base in [60.0, 50.0] {
            let harmonic = (frequency / base).rounded()
            if harmonic >= 1 && abs(frequency - harmonic * base) <= tolerance {
                return harmonic == 1 ? "\(Int(base)) Hz" : "\(Int(base)) Hz × \(Int(harmonic))"
            }
        }
        return nil
    }
}

/// A modulation spectrum kept for comparison, as from another site.
public struct ModulationReference: Sendable, Codable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var resolution: Double
    public var powerDB: [Float]
    /// Saved floor, so references from different gains line up when drawn
    /// relative to their floors.
    public var floorDB: Float

    public init(name: String, spectrum: ModulationSpectrum) {
        self.name = name
        resolution = spectrum.resolution
        powerDB = spectrum.powerDB
        floorDB = spectrum.floorDB
    }
}
