// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What to analyze: the whole capture (auto, requirement A-01) or a band the
/// user chose on the waterfall (A-02), optionally limited to a time window
/// (A-03).
public struct AnalysisBand: Sendable, Codable, Equatable {
    public enum Mode: Sendable, Codable, Equatable {
        case auto
        /// Absolute frequencies in hertz when the capture's center is known,
        /// otherwise relative to the center.
        case manual(lower: Double, upper: Double)
    }

    public var mode: Mode
    /// Seconds from the start of the capture.
    public var timeWindow: ClosedRange<Double>?

    public init(mode: Mode = .auto, timeWindow: ClosedRange<Double>? = nil) {
        self.mode = mode
        self.timeWindow = timeWindow
    }

    public static let auto = AnalysisBand()

    /// A band checked against a capture, in the capture's baseband terms.
    public struct Resolved: Sendable, Equatable {
        /// Offset of the band center from the capture center, hertz.
        public var offset: Double
        /// Width of the band, hertz.
        public var width: Double
        /// First and one-past-last sample to analyze.
        public var samples: Range<Int>
        /// The band in absolute (or relative) frequency, for reports.
        public var frequencies: ClosedRange<Double>
        /// Warnings to show alongside the results.
        public var notes: [String]
    }

    public enum Problem: Error, Sendable, Equatable, CustomStringConvertible {
        case emptyBand
        case outsideCapture(String)
        case emptyTimeWindow

        public var description: String {
            switch self {
            case .emptyBand: return "the band's upper frequency must be above its lower one"
            case let .outsideCapture(why): return why
            case .emptyTimeWindow: return "the time window does not overlap the capture"
            }
        }
    }

    /// Checks the band against a capture of `sampleCount` samples at
    /// `sampleRate`, centered on `centerFrequency` (nil if unknown), whose
    /// usable bandwidth is `usableBandwidth` (sample rate less the anti-alias
    /// filter roll-off, from the receiver profile). A band partly outside the
    /// usable span is clipped with a note; one wholly outside is refused,
    /// since retuning (A-04) is the receiver's job.
    public func resolve(sampleRate: Double, sampleCount: Int, centerFrequency: Double?,
                        usableBandwidth: Double? = nil) -> Result<Resolved, Problem> {
        let center = centerFrequency ?? 0
        let usable = min(usableBandwidth ?? sampleRate, sampleRate)
        let spanLow = center - usable / 2, spanHigh = center + usable / 2
        var notes: [String] = []
        var low = spanLow, high = spanHigh
        if case let .manual(lower, upper) = mode {
            guard upper > lower else { return .failure(.emptyBand) }
            guard upper > spanLow, lower < spanHigh else {
                return .failure(.outsideCapture(String(format: "the band %@ to %@ is outside the capture's usable span %@ to %@; retune the receiver",
                                                       FrequencyText.hz(lower), FrequencyText.hz(upper), FrequencyText.hz(spanLow), FrequencyText.hz(spanHigh))))
            }
            low = max(lower, spanLow)
            high = min(upper, spanHigh)
            if low > lower || high < upper {
                notes.append(String(format: "band clipped to the usable span %@ to %@", FrequencyText.hz(low), FrequencyText.hz(high)))
            }
        }
        var first = 0, end = sampleCount
        if let w = timeWindow {
            first = max(0, Int((w.lowerBound * sampleRate).rounded(.down)))
            end = min(sampleCount, Int((w.upperBound * sampleRate).rounded(.up)))
            guard end > first else { return .failure(.emptyTimeWindow) }
        }
        return .success(Resolved(offset: 0.5 * (low + high) - center, width: high - low,
                                 samples: first ..< end, frequencies: low ... high, notes: notes))
    }
}

/// Small frequency formatter for messages (the UI has its own).
enum FrequencyText {
    static func hz(_ f: Double) -> String {
        switch abs(f) {
        case 1e9...: return String(format: "%.6f GHz", f / 1e9)
        case 1e6...: return String(format: "%.6f MHz", f / 1e6)
        case 1e3...: return String(format: "%.3f kHz", f / 1e3)
        default: return String(format: "%.1f Hz", f)
        }
    }
}
