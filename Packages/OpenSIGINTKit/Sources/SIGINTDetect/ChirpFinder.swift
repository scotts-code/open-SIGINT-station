// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// What to look for: slow upward sweeps crossing the whole capture, as
/// chirp sounders (oblique ionosondes) send.
public struct ChirpFinderSettings: Codable, Sendable, Equatable {
    /// Sweep rates listened for with full sensitivity, Hz/s.
    public var rates: [Double]
    /// Also look for any other rate from 25 to 600 kHz/s. Finds stronger
    /// sweeps only, and costs more processing.
    public var searchOtherRates: Bool

    public init(rates: [Double] = ChirpFinderSettings.commonRates, searchOtherRates: Bool = true) {
        self.rates = rates
        self.searchOtherRates = searchOtherRates
    }

    /// Rates in use by sounders: 100 kHz/s for most of them, and the others
    /// chirpsounder2's example configuration listens for.
    public static let commonRates: [Double] = [50_000, 100_000, 125_000, 500_008.4]
    public static let searchRange: ClosedRange<Double> = 25_000 ... 600_000
}

/// One sweep found in the samples.
public struct ChirpDetection: Sendable, Equatable {
    /// Hz per second.
    public var rate: Double
    /// One of the listed rates; false for one the search measured.
    public var listedRate: Bool
    /// The input sample at which the sweep crossed `referenceHz`.
    public var crossingSample: Double
    public var referenceHz: Double
    /// The part heard, radio frequencies.
    public var lowestHz: Double
    public var highestHz: Double
    /// Listening ended here (capture edge, or start or end of the samples),
    /// so the sweep may be audible further.
    public var lowestIsLimit: Bool
    public var highestIsLimit: Bool
    /// Combined deviations above the noise.
    public var score: Double
    /// Mean SNR of the sweep's carrier in a 2,500 Hz bandwidth, dB.
    public var snrDB: Double

    /// The sample at which the sweep, carried back in a straight line, was
    /// at 0 Hz: a sounder's schedule stated without its start frequency.
    public func zeroFrequencySample(sampleRate: Double) -> Double {
        crossingSample - referenceHz / rate * sampleRate
    }
}

/// Finds chirps in a continuous stream of samples. The method is in
/// `dsp_chirp.h` and Docs/chirp-finder.md. A sweep is reported once it has
/// crossed the whole capture, or `finish()` is called.
///
/// Not thread-safe: use one per task. Make a new one after a retune or gap.
public final class ChirpFinder {
    public let sampleRate: Double
    public let centerHz: Double
    /// The part of the capture searched, radio frequencies.
    public let band: ClosedRange<Double>
    public let fftSize: Int
    public let rates: [Double]

    private let handle: OpaquePointer
    private let origin: Int
    private var linker: ChirpLinker?
    private var consumed = 0
    private var failed = false

    /// Narrowest usable capture: fewer than this and a sweep is over before
    /// it can be told from interference.
    public static let minimumBandwidth = 150_000.0
    /// Lowest track score reported. Heavy synthetic interference (keyed and
    /// voice-like signals up to 30 dB over the noise, and static crashes)
    /// reached 6.0 in 16 minutes.
    static let trackThreshold = 7.5
    static let hitThreshold = 6.5

    /// - Parameters:
    ///   - usableHalfWidth: how far from the center the receiver's filter
    ///     is flat; 45% of the sample rate when nil.
    ///   - startIndex: stream index of the first sample to come.
    /// Returns nil when the capture is too narrow.
    public init?(sampleRate: Double, centerHz: Double, usableHalfWidth: Double? = nil, startIndex: Int = 0,
                 settings: ChirpFinderSettings = ChirpFinderSettings()) {
        let half = min(usableHalfWidth ?? 0.45 * sampleRate, 0.49 * sampleRate)
        guard sampleRate > 0, 2 * half >= Self.minimumBandwidth else { return nil }
        let size = Self.fftSize(sampleRate: sampleRate)
        let rates = settings.rates.filter { $0.isFinite && $0 >= 10_000 && $0 <= 2_000_000 }
        let subband = min(50_000, 2 * half / 8)
        let search = settings.searchOtherRates
        let made = rates.withUnsafeBufferPointer { list -> OpaquePointer? in
            var config = dsp_chirp_config(
                sample_rate: sampleRate, fft_size: Int32(size), usable_half_width_hz: half, subband_hz: subband,
                rates: list.baseAddress, rate_count: Int32(list.count),
                search_min: search ? ChirpFinderSettings.searchRange.lowerBound : 0,
                search_max: search ? ChirpFinderSettings.searchRange.upperBound : 0,
                track_threshold: Self.trackThreshold, hit_threshold: Self.hitThreshold)
            return dsp_chirp_create(&config)
        }
        guard let made else { return nil }
        handle = made
        self.sampleRate = sampleRate
        self.centerHz = centerHz
        self.rates = rates
        fftSize = size
        origin = startIndex
        band = (centerHz - half) ... (centerHz + half)
        if search {
            linker = ChirpLinker(blockHz: dsp_chirp_block_hz(made), pairSeconds: Double(size) / sampleRate, sampleRate: sampleRate)
        }
    }

    deinit { dsp_chirp_destroy(handle) }

    /// The FFT length that spreads a 100 kHz/s sweep least: a sweep then
    /// crosses about one bin per frame.
    static func fftSize(sampleRate: Double) -> Int {
        let ideal = log2(sampleRate / 100_000.0.squareRoot())
        return 1 << min(max(Int(ideal.rounded()), 6), 17)
    }

    /// Adds interleaved samples that follow on from the last ones and
    /// returns the sweeps completed by them.
    public func process(_ samples: [Float]) -> [ChirpDetection] {
        guard !failed else { return [] }
        let status = samples.withUnsafeBufferPointer { dsp_chirp_process(handle, $0.baseAddress, $0.count / 2) }
        failed = status != 0
        consumed += samples.count / 2
        return collect(ending: false)
    }

    /// Ends the stream: sweeps under way are returned as far as heard.
    public func finish() -> [ChirpDetection] {
        guard !failed else { return [] }
        failed = dsp_chirp_finish(handle) != 0
        return collect(ending: true)
    }

    private func collect(ending: Bool) -> [ChirpDetection] {
        var found: [ChirpDetection] = []
        var track = dsp_chirp_track()
        while dsp_chirp_take_track(handle, &track) != 0 {
            let rate = rates[Int(track.rate_index)]
            found.append(ChirpDetection(
                rate: rate, listedRate: true, crossingSample: Double(origin) + track.crossing_sample,
                referenceHz: centerHz + track.first_hz, lowestHz: centerHz + track.low_hz, highestHz: centerHz + track.high_hz,
                lowestIsLimit: track.low_cut != 0, highestIsLimit: track.high_cut != 0, score: track.score,
                snrDB: ChirpLevel.snrDB(excess: track.cell_excess, rate: rate, fftSize: fftSize, sampleRate: sampleRate, framesAveraged: 1)))
        }
        guard linker != nil else { return found }
        var hit = dsp_chirp_hit()
        while dsp_chirp_take_hit(handle, &hit) != 0 {
            linker?.add(ChirpLinker.Hit(sample: hit.center_sample, offsetHz: hit.center_hz, rate: hit.rate, z: hit.z, excess: hit.cell_excess))
        }
        for chain in linker?.takeFinished(now: ending ? .infinity : Double(consumed)) ?? [] {
            // Listed rates have their own, more sensitive, detector.
            guard !rates.contains(where: { abs(chain.rate / $0 - 1) < 0.005 }) else { continue }
            let low = centerHz + chain.lowHz, high = centerHz + chain.highHz
            let edge = 4 * dsp_chirp_block_hz(handle)
            // Blocks measure their noise for about a second before reporting.
            let settling = 1.5 * sampleRate + dsp_chirp_block_hz(handle) / chain.rate * sampleRate
            found.append(ChirpDetection(
                rate: chain.rate, listedRate: false, crossingSample: Double(origin) + chain.referenceSample,
                referenceHz: centerHz + chain.referenceHz, lowestHz: low, highestHz: high,
                lowestIsLimit: low - band.lowerBound <= edge || chain.firstSample < settling,
                highestIsLimit: band.upperBound - high <= edge || Double(consumed) - chain.lastSample < settling,
                score: chain.score,
                snrDB: ChirpLevel.snrDB(excess: chain.excess, rate: chain.rate, fftSize: fftSize, sampleRate: sampleRate, framesAveraged: 2)))
        }
        return found
    }
}

/// Links the search's hits, one 64-bin block each, into sweeps, and
/// measures each sweep's rate from a line through its crossing times.
struct ChirpLinker {
    struct Hit: Equatable {
        var sample: Double
        var offsetHz: Double
        var rate: Double
        var z: Double
        var excess: Double
    }

    struct Chain {
        var rate: Double
        var referenceSample: Double
        var referenceHz: Double
        var lowHz: Double
        var highHz: Double
        var firstSample: Double
        var lastSample: Double
        var score: Double
        var excess: Double
    }

    /// Fewest blocks in a sweep, and the least share of the blocks between
    /// its ends that must have a hit.
    static let minimumHits = 6
    static let minimumShare = 0.5
    /// Most blocks a fade may last.
    static let longestGap = 8.0

    let blockHz: Double
    /// Seconds per pair of frames, the search's time step.
    let pairSeconds: Double
    let sampleRate: Double
    private var open: [[Hit]] = []

    init(blockHz: Double, pairSeconds: Double, sampleRate: Double) {
        self.blockHz = blockHz
        self.pairSeconds = pairSeconds
        self.sampleRate = sampleRate
    }

    /// Seconds per Hz along the chain: fitted once it is long enough.
    private func slowness(_ hits: [Hit]) -> (value: Double, tolerance: Double) {
        if hits.count >= 4, let fit = Self.fit(hits, sampleRate: sampleRate), fit.slope > 0 { return (fit.slope, 0.02) }
        return (hits.reduce(0) { $0 + 1 / $1.rate } / Double(hits.count), 0.06)
    }

    mutating func add(_ hit: Hit) {
        var best: Int?
        for (i, chain) in open.enumerated() {
            guard let last = chain.last else { continue }
            let up = hit.offsetHz - last.offsetHz
            let seconds = (hit.sample - last.sample) / sampleRate
            if abs(up) < blockHz / 2, abs(seconds) < 0.04 {
                // The same crossing seen again at a neighboring rate.
                if hit.z > last.z { open[i][chain.count - 1] = hit }
                return
            }
            guard up > 0, up <= (Self.longestGap + 0.5) * blockHz else { continue }
            let (slope, tolerance) = slowness(chain)
            guard abs(hit.rate * slope - 1) < 0.15, abs(seconds - up * slope) <= 3 * pairSeconds + tolerance * up * slope else { continue }
            if best.map({ open[$0].count < chain.count }) ?? true { best = i }
        }
        if let best { open[best].append(hit) } else { open.append([hit]) }
    }

    /// Chains that can't grow any more at input sample `now`.
    mutating func takeFinished(now: Double) -> [Chain] {
        var kept: [[Hit]] = [], done: [Chain] = []
        for chain in open {
            guard let last = chain.last else { continue }
            // Time to cross the longest gap, plus one block to be summed.
            let wait = ((Self.longestGap + 2) * blockHz / last.rate + 0.5) * sampleRate
            if now - last.sample < wait { kept.append(chain) } else if let result = finish(chain) { done.append(result) }
        }
        open = kept
        return done
    }

    private func finish(_ hits: [Hit]) -> Chain? {
        guard hits.count >= Self.minimumHits, let first = hits.first, let last = hits.last,
              let fit = Self.fit(hits, sampleRate: sampleRate), fit.slope > 0 else { return nil }
        let blocks = (last.offsetHz - first.offsetHz) / blockHz + 1
        guard Double(hits.count) >= Self.minimumShare * blocks, fit.rms <= 2 * pairSeconds else { return nil }
        let count = Double(hits.count)
        return Chain(rate: 1 / fit.slope, referenceSample: fit.middleSample, referenceHz: fit.middleHz,
                     lowHz: first.offsetHz - blockHz / 2, highHz: last.offsetHz + blockHz / 2,
                     firstSample: first.sample, lastSample: last.sample,
                     score: hits.reduce(0) { $0 + $1.z } / count.squareRoot(), excess: hits.reduce(0) { $0 + $1.excess } / count)
    }

    /// Least-squares line of crossing time against frequency, through the
    /// middle of the hits.
    static func fit(_ hits: [Hit], sampleRate: Double) -> (slope: Double, middleHz: Double, middleSample: Double, rms: Double)? {
        let n = Double(hits.count)
        guard n >= 2 else { return nil }
        let f0 = hits.reduce(0) { $0 + $1.offsetHz } / n
        let s0 = hits.reduce(0) { $0 + $1.sample } / n
        var sff = 0.0, sft = 0.0
        for h in hits {
            sff += (h.offsetHz - f0) * (h.offsetHz - f0)
            sft += (h.offsetHz - f0) * (h.sample - s0) / sampleRate
        }
        guard sff > 0 else { return nil }
        let slope = sft / sff
        let squares = hits.reduce(0.0) { sum, h in
            let r = (h.sample - s0) / sampleRate - slope * (h.offsetHz - f0)
            return sum + r * r
        }
        return (slope, f0, s0, (squares / n).squareRoot())
    }
}

/// Turns the finder's compressed level into an SNR.
///
/// The finder averages ln(1 + power / noise) over the frames a sweep spends
/// near each bin. How much of the sweep's power one cell catches depends on
/// the rate, the frame and where the sweep passes, so the expected average
/// is worked out for a given SNR and then inverted.
enum ChirpLevel {
    /// exp(E ln(1 + x)) for noise power x of mean 1.
    private static let noiseGain = 1.8155

    static func snrDB(excess: Double, rate: Double, fftSize: Int, sampleRate: Double, framesAveraged: Int) -> Double {
        let gains = cellGains(rate: rate, fftSize: fftSize, sampleRate: sampleRate, framesAveraged: framesAveraged)
        func expected(_ snr: Double) -> Double {
            gains.reduce(0) { $0 + log(1 + snr * $1 / noiseGain) } / Double(gains.count)
        }
        var low = -30.0, high = 90.0
        for _ in 0 ..< 40 {
            let middle = (low + high) / 2
            if expected(pow(10, middle / 10)) < excess { low = middle } else { high = middle }
        }
        // From one cell (a Hann bin's noise bandwidth) to 2,500 Hz.
        let cell = 1.5 * sampleRate / Double(fftSize)
        return (low + high) / 2 + 10 * log10(cell / 2_500)
    }

    /// Share of the sweep's power (1 for a steady tone in the bin's middle)
    /// caught by each cell averaged, over a spread of crossing times.
    static func cellGains(rate: Double, fftSize: Int, sampleRate: Double, framesAveraged: Int) -> [Double] {
        let frame = Double(fftSize) / sampleRate, bin = 1 / frame
        let step = frame / 2 * Double(framesAveraged)
        let framesPerBin = bin / (rate * step)
        let boxcar = max(1, Int(framesPerBin.rounded()))
        let points = 64
        var gains: [Double] = []
        for phase in 0 ..< 24 {
            for b in 0 ..< boxcar {
                for f in 0 ..< framesAveraged {
                    // Seconds from the sweep crossing the bin's middle to this frame's middle.
                    // It falls anywhere within a time step, and rounding the
                    // stack's delays to whole steps adds as much again.
                    let within = (Double(phase % 8) + 0.5) / 8 - 0.5 + Double(phase / 8 - 1) / 3
                    let t0 = (Double(b) - Double(boxcar - 1) / 2 + within) * step
                        + (Double(f) - Double(framesAveraged - 1) / 2) * frame / 2
                    var re = 0.0, im = 0.0, total = 0.0
                    for i in 0 ..< points {
                        let u = (Double(i) + 0.5) / Double(points) - 0.5
                        let w = 0.5 + 0.5 * cos(2 * Double.pi * u)
                        let t = t0 + u * frame
                        let angle = Double.pi * rate * t * t
                        re += w * cos(angle)
                        im += w * sin(angle)
                        total += w
                    }
                    gains.append((re * re + im * im) / (total * total))
                }
            }
        }
        return gains
    }
}
