// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Signal families told apart by shape alone, before any identification.
public enum SignalFamily: String, Sendable, Codable, Equatable, CaseIterable {
    /// On all the time: a carrier, broadcast or continuous data signal.
    case continuous
    /// A regular train of short pulses: radar-like.
    case pulsed
    /// On and off without radar-like regularity: packets, voice overs, bursts.
    case burst
    /// Frequency changing steadily with time: FMCW, chirp sounders, OTH radar.
    case swept
    /// Very short and very wide: lightning sferics, ignition and switching noise.
    case impulsive
    /// Not enough to say.
    case unknown
}

/// What the classifier looks at. Every field is a plain measured quantity,
/// so the decision can be shown to the user.
public struct ShapeFeatures: Sendable, Equatable {
    /// Fraction of the analyzed time the emission is on, 0 to 1.
    public var occupancy: Double
    /// Pulses or bursts found in the time domain.
    public var pulseCount: Int
    /// Median pulse or burst length, seconds.
    public var medianPulseWidth: Double
    /// PRI pattern, if PRI analysis ran.
    public var priPattern: PRIPattern?
    /// Frequency span covered by a straight-line ridge, hertz, and the
    /// fit's coefficient of determination.
    public var sweepSpan: Double
    public var sweepFitR2: Double
    /// Bandwidth over the width of the analysis band.
    public var bandFraction: Double
    /// Resolution of the time-frequency analysis.
    public var frequencyResolution: Double
    public var frameDuration: Double

    public init(occupancy: Double, pulseCount: Int, medianPulseWidth: Double, priPattern: PRIPattern?,
                sweepSpan: Double, sweepFitR2: Double, bandFraction: Double, frequencyResolution: Double,
                frameDuration: Double) {
        self.occupancy = occupancy
        self.pulseCount = pulseCount
        self.medianPulseWidth = medianPulseWidth
        self.priPattern = priPattern
        self.sweepSpan = sweepSpan
        self.sweepFitR2 = sweepFitR2
        self.bandFraction = bandFraction
        self.frequencyResolution = frequencyResolution
        self.frameDuration = frameDuration
    }
}

/// Sorts an emission into a family by shape, with the rule that decided it.
///
/// Rules, first match wins:
/// 1. Swept: a ridge spanning at least `minimumSweepBins` resolution bins
///    that a straight line explains (R^2 >= `minimumSweepR2`).
/// 2. Continuous: on for at least `continuousOccupancy` of the time.
/// 3. Impulsive: pulses shorter than two analysis frames that cover at least
///    `impulsiveBandFraction` of the band, unless they keep a radar's
///    regular PRI (constant, stagger or dwell-and-switch, 3 pulses or
///    more): very short radar pulses, such as a marine radar's 50 ns
///    pulses, are just as wide, and those go on to rule 4.
/// 4. Pulsed: at least 3 pulses, a radar-like PRI pattern (anything but
///    irregular) and a duty cycle under `maximumPulsedOccupancy`.
/// 5. Burst: anything else that switches on and off.
public struct ShapeClassifier: Sendable {
    public var minimumSweepBins: Double = 5
    public var minimumSweepR2: Double = 0.9
    public var continuousOccupancy: Double = 0.9
    public var impulsiveBandFraction: Double = 0.5
    public var maximumPulsedOccupancy: Double = 0.5

    public init() {}

    public func classify(_ f: ShapeFeatures) -> (family: SignalFamily, reason: String) {
        if f.sweepSpan >= minimumSweepBins * f.frequencyResolution, f.sweepFitR2 >= minimumSweepR2 {
            return (.swept, String(format: "frequency moves linearly over %.3g kHz (R^2 %.2f)", f.sweepSpan / 1e3, f.sweepFitR2))
        }
        if f.occupancy >= continuousOccupancy {
            return (.continuous, String(format: "on for %.0f%% of the time", 100 * f.occupancy))
        }
        let regularTrain = f.pulseCount >= 3 && [PRIPattern.constant, .stagger, .dwellSwitch].contains(f.priPattern)
        if f.pulseCount >= 1, f.medianPulseWidth < 2 * f.frameDuration, f.bandFraction >= impulsiveBandFraction, !regularTrain {
            return (.impulsive, String(format: "short events covering %.0f%% of the band", 100 * f.bandFraction))
        }
        if f.pulseCount >= 3, let p = f.priPattern, p != .irregular, f.occupancy < maximumPulsedOccupancy {
            let wide = f.medianPulseWidth < 2 * f.frameDuration && f.bandFraction >= impulsiveBandFraction
            return (.pulsed, String(format: "%d %@pulses with a %@ PRI, duty cycle %.2g%%", f.pulseCount,
                                    wide ? "short, wideband " : "", p.rawValue, 100 * f.occupancy))
        }
        if f.pulseCount >= 1 {
            let what = f.pulseCount == 1 ? "1 on/off transmission" : "\(f.pulseCount) on/off transmissions"
            return (.burst, what + " without a radar-like PRI, on " + Self.percentText(f.occupancy) + " of the time")
        }
        return (.unknown, "no time structure measured")
    }

    /// "12%", or "under 1%" rather than a misleading "0%".
    static func percentText(_ fraction: Double) -> String {
        let percent = 100 * fraction
        if percent > 0, percent < 1 { return "under 1%" }
        return String(format: "%.0f%%", percent)
    }
}
