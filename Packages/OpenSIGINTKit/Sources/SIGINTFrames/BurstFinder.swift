// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How bursts are found in a channel's amplitude.
public struct BurstSettings: Codable, Sendable, Equatable {
    /// A burst starts where the smoothed amplitude rises this far above
    /// the noise level, and ends where it falls 3 dB below that. Smoothed
    /// noise stays within about 4 dB of its level, so 10 dB keeps noise
    /// spikes out.
    public var thresholdDB: Double
    /// Gaps shorter than this join two pieces into one burst, seconds. nil
    /// picks one: four chips for keyed (OOK) signals, otherwise 2% of the
    /// typical burst.
    public var mergeGap: Double?
    /// Shorter pieces are dropped as noise, seconds. nil: 4 samples.
    public var minimumDuration: Double?

    public init(thresholdDB: Double = 10, mergeGap: Double? = nil, minimumDuration: Double? = nil) {
        self.thresholdDB = thresholdDB
        self.mergeGap = mergeGap
        self.minimumDuration = minimumDuration
    }
}

/// One burst: samples `start ..< end` of the channel.
public struct Burst: Codable, Sendable, Equatable {
    public var start: Int
    public var end: Int
    public var duration: Int { end - start }

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// The bursts in a channel and how they were found.
public struct BurstSearch: Sendable, Equatable {
    public var bursts: [Burst]
    /// Amplitude of the noise (25th percentile of the smoothed amplitude).
    public var noiseLevel: Float
    public var threshold: Float
    /// The merge gap used, seconds.
    public var mergeGap: Double
    /// True when the pieces looked like on-off keying, so gaps of a few
    /// chips were joined.
    public var keyed: Bool
}

/// Finds bursts by amplitude (the URH and inspectrum approach of
/// segmenting at pauses, written from first principles): smooth, compare
/// with a threshold over the noise level with hysteresis, then join pieces
/// separated by short gaps.
public enum BurstFinder {
    /// Samples the amplitude is smoothed over before thresholding.
    public static let smoothingWidth = 5

    public static func find(amplitude: [Float], sampleRate: Double, settings: BurstSettings = .init()) -> BurstSearch {
        let smoothed = SignalTraces.smooth(amplitude, width: smoothingWidth)
        let noise = max(FloatStats.percentile(smoothed, 0.25), 1e-12)
        let on = noise * Float(pow(10, settings.thresholdDB / 20))
        let off = on * Float(pow(10, -3.0 / 20))

        var pieces: [Burst] = []
        var start: Int?
        for (i, a) in smoothed.enumerated() {
            if let s = start {
                if a < off {
                    pieces.append(Burst(start: s, end: i))
                    start = nil
                }
            } else if a >= on {
                start = i
            }
        }
        if let s = start { pieces.append(Burst(start: s, end: smoothed.count)) }

        let minimum = max(1, Int(((settings.minimumDuration ?? 0) * sampleRate).rounded()))
        let shortest = max(minimum, settings.minimumDuration == nil ? 4 : minimum)
        // Noise that crosses the threshold does so briefly and only just;
        // keep a piece if it is long or clearly above the threshold.
        let real = pieces.filter { piece in
            guard piece.duration >= 3 else { return false }
            if piece.duration >= 16 { return true }
            return smoothed[piece.start..<piece.end].max() ?? 0 >= 2 * on
        }
        let (gapSamples, keyed) = mergeGap(for: real, settings: settings, sampleRate: sampleRate)

        var merged: [Burst] = []
        for piece in real {
            if let last = merged.last, piece.start - last.end <= gapSamples {
                merged[merged.count - 1].end = piece.end
            } else {
                merged.append(piece)
            }
        }
        let bursts = merged.filter { $0.duration >= shortest }
        return BurstSearch(bursts: bursts, noiseLevel: noise, threshold: on, mergeGap: Double(gapSamples) / sampleRate, keyed: keyed)
    }

    /// The merge gap in samples, and whether the pieces look keyed.
    ///
    /// Keyed signals (OOK) break up into many pieces, and most gaps between
    /// them are half a chip to four chips long (a chip being the shortest
    /// piece). Constant-envelope signals (FSK,
    /// PSK) give one piece per transmission, and any gap inside one is a
    /// short noise dropout, much shorter than the piece.
    static func mergeGap(for pieces: [Burst], settings: BurstSettings, sampleRate: Double) -> (Int, Bool) {
        if let gap = settings.mergeGap { return (max(0, Int((gap * sampleRate).rounded())), false) }
        guard pieces.count >= 2 else { return (2, false) }
        let lengths = pieces.map(\.duration)
        let chip = max(2, FloatStats.percentile(lengths, 0.1))
        var gaps: [Int] = []
        for i in 1..<pieces.count { gaps.append(pieces[i].start - pieces[i - 1].end) }
        let short = gaps.filter { Double($0) >= 0.5 * Double(chip) && $0 <= 4 * chip }.count
        let keyed = pieces.count >= 4 && 2 * short >= gaps.count
        if keyed { return (4 * chip, true) }
        let typical = FloatStats.percentile(lengths, 0.5)
        return (max(2, typical / 50), false)
    }
}
