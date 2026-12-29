// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What a source delivers to the host. The station engine carries each kind
/// (core engine refactor plan, contract 4), so a source that isn't I/Q needs
/// no special case.
public enum DataProduct: String, Codable, Sendable, CaseIterable {
    /// Complex baseband samples: everything in the measurement engine works.
    case iq
    /// Power against frequency, one reading per point, from a swept
    /// analyzer (such as a tinySA) or a sweep mode (such as hackrf_sweep).
    case powerSweep
    /// Demodulated audio only, from a radio without I/Q (an audio-only or
    /// CAT-scope source): measurements are limited to the audio passband.
    case audio
    /// Decoded packets or frames from a device that does its own receiving,
    /// such as a Flipper Zero Wi-Fi board.
    case packets

    public var label: String {
        switch self {
        case .iq: return "I/Q samples"
        case .powerSweep: return "Power sweeps"
        case .audio: return "Audio"
        case .packets: return "Packets"
        }
    }
}

extension ReceiverProfile {
    /// What the source delivers; I/Q only when the profile doesn't say.
    public var effectiveDataProducts: [DataProduct] { dataProducts ?? [.iq] }

    /// True when the source can stream I/Q samples.
    public var providesIQ: Bool { effectiveDataProducts.contains(.iq) }

    /// True when the source can deliver power sweeps.
    public var providesSweeps: Bool { effectiveDataProducts.contains(.powerSweep) && sweepCapability != nil }
}

/// The limits of a power-sweep source, as `SweepAccuracy` needs them.
///
/// A sweep is a list of power readings at evenly spaced frequencies, each
/// taken through a resolution bandwidth (RBW) filter. It has no phase and no
/// time detail inside a point, so only frequency, level, occupied bandwidth
/// (to the RBW) and occupancy over repeated sweeps can be measured. Pulse
/// width, PRI, time of arrival, modulation and decoding need I/Q
/// (`SweepAccuracy.iqOnlyMeasurements`).
public struct SweepCapability: Codable, Sendable, Equatable {
    /// How the frequency of a reading is specified.
    public enum FrequencyAccuracyRule: String, Codable, Sendable {
        /// The manufacturer states the frequency accuracy as the selected
        /// RBW (the tinySA's specification).
        case resolutionBandwidth
        /// Set by the reference oscillator and the point spacing, as for an
        /// SDR's FFT-based sweep.
        case reference
    }

    /// The RBW filters offered, in hertz, narrowest first.
    public var resolutionBandwidthsHz: [Double]
    /// True when any RBW between the narrowest and widest can be set (an
    /// FFT bin width), not only the listed ones.
    public var continuousRBW: Bool
    /// Most points one ordinary sweep command returns.
    public var maximumPointsPerSweep: Int
    /// True when a streaming command returns any number of points (the
    /// tinySA's `scanraw`).
    public var unlimitedPoints: Bool
    /// Readings per second with the widest RBW, if published. Narrower RBW
    /// filters settle more slowly, so this gives the fastest sweep only.
    public var pointsPerSecondAtWidestRBW: Double?
    /// Absolute level accuracy after the analyzer's own calibration, as a
    /// bound (treated as uniform), against frequency: each step applies from
    /// its frequency up. nil when levels are uncalibrated (relative dB only).
    public var levelAccuracyDB: [FrequencyPoint]?
    /// Smallest level step a reading resolves, in dB.
    public var levelResolutionDB: Double?
    public var frequencyAccuracy: FrequencyAccuracyRule
    /// Shortest burst whose level reads correctly, in seconds (zero span,
    /// widest RBW), if published.
    public var minimumBurstSeconds: Double?
    /// The highest level the input accepts without damage, in dBm.
    public var maximumInputDBm: Double?
    /// How sweeps reach the host, such as a USB serial command set.
    public var interface: String
    /// Whether this project has a driver for it.
    public var driverStatus: IQInterface.DriverStatus
    public var driverNotes: String?

    public init(resolutionBandwidthsHz: [Double], continuousRBW: Bool = false, maximumPointsPerSweep: Int,
                unlimitedPoints: Bool = false, pointsPerSecondAtWidestRBW: Double? = nil, levelAccuracyDB: [FrequencyPoint]? = nil,
                levelResolutionDB: Double? = nil, frequencyAccuracy: FrequencyAccuracyRule, minimumBurstSeconds: Double? = nil,
                maximumInputDBm: Double? = nil, interface: String, driverStatus: IQInterface.DriverStatus = .planned,
                driverNotes: String? = nil) {
        self.resolutionBandwidthsHz = resolutionBandwidthsHz.sorted()
        self.continuousRBW = continuousRBW
        self.maximumPointsPerSweep = maximumPointsPerSweep
        self.unlimitedPoints = unlimitedPoints
        self.pointsPerSecondAtWidestRBW = pointsPerSecondAtWidestRBW
        self.levelAccuracyDB = levelAccuracyDB
        self.levelResolutionDB = levelResolutionDB
        self.frequencyAccuracy = frequencyAccuracy
        self.minimumBurstSeconds = minimumBurstSeconds
        self.maximumInputDBm = maximumInputDBm
        self.interface = interface
        self.driverStatus = driverStatus
        self.driverNotes = driverNotes
    }

    public var narrowestRBW: Double { resolutionBandwidthsHz.first ?? 0 }
    public var widestRBW: Double { resolutionBandwidthsHz.last ?? 0 }

    /// True if the analyzer can be set to this RBW.
    public func offers(rbwHz: Double) -> Bool {
        if continuousRBW { return rbwHz >= narrowestRBW && rbwHz <= widestRBW }
        return resolutionBandwidthsHz.contains { abs($0 - rbwHz) <= 1e-6 * $0 }
    }

    /// The level accuracy bound at a frequency, if levels are calibrated.
    public func levelBoundDB(atHz frequency: Double) -> Double? {
        guard let steps = levelAccuracyDB, !steps.isEmpty else { return nil }
        let sorted = steps.sorted { $0.frequencyHz < $1.frequencyHz }
        return (sorted.last { $0.frequencyHz <= frequency } ?? sorted[0]).value
    }
}

/// One sweep's settings.
public struct SweepSettings: Codable, Sendable, Equatable {
    public var startHz: Double
    public var stopHz: Double
    public var points: Int
    public var rbwHz: Double

    public init(startHz: Double, stopHz: Double, points: Int, rbwHz: Double) {
        self.startHz = startHz
        self.stopHz = stopHz
        self.points = points
        self.rbwHz = rbwHz
    }

    public var spanHz: Double { stopHz - startHz }

    /// Spacing between readings.
    public var stepHz: Double { points > 1 ? spanHz / Double(points - 1) : 0 }
}

/// A problem with sweep settings against a profile.
public enum SweepIssue: Equatable, Sendable, CustomStringConvertible {
    case notASweepSource
    case outsideCoverage(frequencyHz: Double)
    case invalidSpan
    case rbwNotOffered(rbwHz: Double)
    case tooManyPoints(points: Int, maximum: Int)
    /// Points further apart than the RBW: a narrow carrier between two
    /// points reads low or not at all.
    case gapsBetweenPoints(stepHz: Double, rbwHz: Double)

    /// Gaps are a warning; everything else stops the sweep.
    public var isError: Bool {
        if case .gapsBetweenPoints = self { return false }
        return true
    }

    public var description: String {
        switch self {
        case .notASweepSource: return "This source does not deliver power sweeps."
        case .outsideCoverage(let f): return String(format: "%.0f Hz is outside the analyzer's range.", f)
        case .invalidSpan: return "The stop frequency must be above the start, with at least two points."
        case .rbwNotOffered(let rbw): return String(format: "The analyzer has no %.0f Hz RBW filter.", rbw)
        case .tooManyPoints(let points, let maximum): return "\(points) points is more than the \(maximum) one sweep returns."
        case .gapsBetweenPoints(let step, let rbw):
            return String(format: "Points are %.0f Hz apart with a %.0f Hz RBW: narrow signals between points read low or are missed.", step, rbw)
        }
    }
}

/// The measurement limits of a power sweep, from the source's profile and
/// the sweep settings. The sweep counterpart of `AccuracyModel`.
public struct SweepAccuracy: Sendable {
    public let receiver: ReceiverProfile
    public let settings: SweepSettings

    public init(receiver: ReceiverProfile, settings: SweepSettings) {
        self.receiver = receiver
        self.settings = settings
    }

    /// Measurements a sweep cannot make, because it has no phase and no
    /// time detail inside a reading. They need an I/Q source.
    public static let iqOnlyMeasurements = [
        "pulse width", "PRI", "time of arrival", "rise time", "scan period from pulses",
        "modulation", "decoding", "phase",
    ]

    var capability: SweepCapability? { receiver.providesSweeps ? receiver.sweepCapability : nil }

    // MARK: Settings

    public var issues: [SweepIssue] {
        guard let capability else { return [.notASweepSource] }
        var issues: [SweepIssue] = []
        if settings.points < 2 || settings.stopHz <= settings.startHz { issues.append(.invalidSpan) }
        for f in [settings.startHz, settings.stopHz] where !receiver.covers(f) {
            issues.append(.outsideCoverage(frequencyHz: f))
        }
        if !capability.offers(rbwHz: settings.rbwHz) { issues.append(.rbwNotOffered(rbwHz: settings.rbwHz)) }
        if settings.points > capability.maximumPointsPerSweep, !capability.unlimitedPoints {
            issues.append(.tooManyPoints(points: settings.points, maximum: capability.maximumPointsPerSweep))
        }
        if settings.points >= 2, settings.stepHz > settings.rbwHz {
            issues.append(.gapsBetweenPoints(stepHz: settings.stepHz, rbwHz: settings.rbwHz))
        }
        return issues
    }

    // MARK: Frequency

    /// Frequency of a peak read from the sweep.
    ///
    /// Contributions: the reference oscillator (as for I/Q sources), and the
    /// readout. With `FrequencyAccuracyRule.resolutionBandwidth` the readout
    /// is the manufacturer's +/- RBW bound taken as uniform, RBW / sqrt(3),
    /// or the point spacing, step / sqrt(12), if that is larger. With
    /// `.reference` it is the point spacing alone.
    public func frequency(atHz frequency: Double) -> MeasurementAssessment {
        guard let capability else { return .notMeasurable(.invalidInput("not a sweep source")) }
        guard receiver.covers(frequency) else { return .notMeasurable(.outsideTuningRange(frequencyHz: frequency)) }
        let referenceName = receiver.decisiveReference.map { "reference (\($0.label))" } ?? "reference oscillator"
        var contributions = [Uncertainty.Contribution(name: referenceName,
                                                      standard: receiver.referenceStandardUncertaintyPPM * 1e-6 * abs(frequency))]
        let grid = settings.stepHz / 12.0.squareRoot()
        switch capability.frequencyAccuracy {
        case .resolutionBandwidth:
            contributions.append(.init(name: "readout (specified as the RBW)", standard: max(settings.rbwHz / 3.0.squareRoot(), grid)))
        case .reference:
            contributions.append(.init(name: "point spacing", standard: grid))
        }
        return .measurable(Uncertainty(unit: .hertz, contributions: contributions, resolution: resolvableSeparationHz))
    }

    /// The closest two carriers of similar level can be and still show as
    /// two peaks: the RBW, and at least two points apart.
    public var resolvableSeparationHz: Double { max(settings.rbwHz, 2 * settings.stepHz) }

    /// Occupied bandwidth read from a sweep is widened by the RBW filter and
    /// quantized to the point spacing; signals narrower than the RBW read
    /// as the RBW. This is the narrowest bandwidth the sweep can report.
    public var narrowestMeasurableBandwidthHz: Double { max(settings.rbwHz, settings.stepHz) }

    // MARK: Level

    /// Absolute level (dBm at the analyzer input) of a reading.
    ///
    /// Contributions: the specified level accuracy, a bound taken as
    /// uniform (/ sqrt(3)), and the detector resolution (/ sqrt(12)).
    /// Without a published level accuracy the level is relative only.
    public func level(atHz frequency: Double) -> MeasurementAssessment {
        guard let capability else { return .notMeasurable(.invalidInput("not a sweep source")) }
        guard let bound = capability.levelBoundDB(atHz: frequency) else {
            return .notMeasurable(.notCalibrated(parameter: "Absolute level"))
        }
        var contributions = [Uncertainty.Contribution(name: "level accuracy (specification)", standard: bound / 3.0.squareRoot())]
        if let step = capability.levelResolutionDB {
            contributions.append(.init(name: "detector resolution", standard: step / 12.0.squareRoot()))
        }
        return .measurable(Uncertainty(unit: .decibels, contributions: contributions, resolution: capability.levelResolutionDB))
    }

    // MARK: Time

    /// The fastest the sweep can repeat, in seconds: points over the
    /// published rate at the widest RBW. A narrower RBW is slower, so this
    /// is a lower bound. nil when no rate is published.
    public var minimumSweepTimeSeconds: Double? {
        guard let rate = capability?.pointsPerSecondAtWidestRBW, rate > 0 else { return nil }
        return Double(settings.points) / rate
    }

    /// The best chance that one sweep sees a burst of the given length at a
    /// fixed frequency: the burst must overlap the moment its point is read,
    /// (duration + dwell) / sweep time, capped at 1. An upper bound, since it
    /// uses the fastest sweep time. A continuous signal is always seen.
    public func maximumInterceptProbability(burstSeconds: Double) -> Double? {
        guard let sweep = minimumSweepTimeSeconds, sweep > 0, let rate = capability?.pointsPerSecondAtWidestRBW else { return nil }
        return min(1, (max(0, burstSeconds) + 1 / rate) / sweep)
    }
}
