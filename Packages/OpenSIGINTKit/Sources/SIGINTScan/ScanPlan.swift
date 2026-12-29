// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One frequency range to scan, hertz.
public struct ScanRange: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var lowerHz: Double
    public var upperHz: Double
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, lowerHz: Double, upperHz: Double, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.lowerHz = min(lowerHz, upperHz)
        self.upperHz = max(lowerHz, upperHz)
        self.enabled = enabled
    }

    public init(_ name: String, lowerMHz: Double, upperMHz: Double) {
        self.init(name: name, lowerHz: lowerMHz * 1e6, upperHz: upperMHz * 1e6)
    }

    public var widthHz: Double { upperHz - lowerHz }
    public var range: ClosedRange<Double> { lowerHz ... upperHz }
}

/// How a scan steps, dwells and comes back. Every value has a default, so
/// settings saved by an older version still load.
public struct ScanPlan: Codable, Sendable, Equatable {
    public var ranges: [ScanRange] = []
    /// Share of each step's usable bandwidth that overlaps the next step, so
    /// a carrier on a step edge is seen whole by one of the two (0 to 0.5).
    public var overlapFraction: Double = 0.1
    /// Lines thrown away after each retune while the tuner, the filters and
    /// the spectrum average settle, seconds.
    public var settleSeconds: Double = 0.15
    /// Time spent on every step, signal or not, seconds.
    public var surveyDwellSeconds: Double = 0.4
    /// Stay longer on a step with candidate carriers until their
    /// measurements reach the precision targets (or `maximumDwellSeconds`).
    public var adaptiveDwell = true
    /// Longest stay on one step, seconds.
    public var maximumDwellSeconds: Double = 5
    /// Also wait until the inventory has measured each candidate's
    /// modulation (needs about a second of signal after it is confirmed).
    public var waitForCharacterization = true
    /// Precision targets (one standard uncertainty): mean level, dB.
    public var levelPrecisionDB: Double = 0.5
    /// Center frequency, hertz. Never tighter than the receiver's reference allows.
    public var frequencyPrecisionHz: Double = 200
    /// Bandwidth, as a share of the bandwidth (0.1 is 10 %).
    public var bandwidthPrecisionFraction: Double = 0.1
    /// A candidate stands this far above the local noise floor, dB.
    public var detectionThresholdDB: Double = 8
    /// Occupancy counts the time a column is this far above its floor, dB.
    public var occupancyThresholdDB: Double = 6
    /// Come back to steps that had signals this often, seconds (0 = never).
    public var revisitSeconds: Double = 30
    /// Most of the visits that may go to revisits, so the sweep keeps moving (0 to 0.5).
    public var revisitShare: Double = 0.25
    /// Passes before the scan stops (0 = until stopped).
    public var passes: Int = 0
    /// Tune back to where the receiver was when the scan ends or is
    /// stopped from the menu (not when the user retunes, which stops it too).
    public var returnWhenDone = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScanPlan()
        ranges = try c.decodeIfPresent([ScanRange].self, forKey: .ranges) ?? d.ranges
        overlapFraction = try c.decodeIfPresent(Double.self, forKey: .overlapFraction) ?? d.overlapFraction
        settleSeconds = try c.decodeIfPresent(Double.self, forKey: .settleSeconds) ?? d.settleSeconds
        surveyDwellSeconds = try c.decodeIfPresent(Double.self, forKey: .surveyDwellSeconds) ?? d.surveyDwellSeconds
        adaptiveDwell = try c.decodeIfPresent(Bool.self, forKey: .adaptiveDwell) ?? d.adaptiveDwell
        maximumDwellSeconds = try c.decodeIfPresent(Double.self, forKey: .maximumDwellSeconds) ?? d.maximumDwellSeconds
        waitForCharacterization = try c.decodeIfPresent(Bool.self, forKey: .waitForCharacterization) ?? d.waitForCharacterization
        levelPrecisionDB = try c.decodeIfPresent(Double.self, forKey: .levelPrecisionDB) ?? d.levelPrecisionDB
        frequencyPrecisionHz = try c.decodeIfPresent(Double.self, forKey: .frequencyPrecisionHz) ?? d.frequencyPrecisionHz
        bandwidthPrecisionFraction = try c.decodeIfPresent(Double.self, forKey: .bandwidthPrecisionFraction) ?? d.bandwidthPrecisionFraction
        detectionThresholdDB = try c.decodeIfPresent(Double.self, forKey: .detectionThresholdDB) ?? d.detectionThresholdDB
        occupancyThresholdDB = try c.decodeIfPresent(Double.self, forKey: .occupancyThresholdDB) ?? d.occupancyThresholdDB
        revisitSeconds = try c.decodeIfPresent(Double.self, forKey: .revisitSeconds) ?? d.revisitSeconds
        revisitShare = try c.decodeIfPresent(Double.self, forKey: .revisitShare) ?? d.revisitShare
        passes = try c.decodeIfPresent(Int.self, forKey: .passes) ?? d.passes
        returnWhenDone = try c.decodeIfPresent(Bool.self, forKey: .returnWhenDone) ?? d.returnWhenDone
    }

    /// The enabled ranges, merged where they overlap, lowest first.
    public var mergedRanges: [ClosedRange<Double>] {
        let sorted = ranges.filter { $0.enabled && $0.widthHz > 0 }.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for r in sorted {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ... max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Lowest to highest enabled frequency.
    public var span: ClosedRange<Double>? {
        let m = mergedRanges
        guard let low = m.first?.lowerBound, let high = m.last?.upperBound else { return nil }
        return low ... high
    }
}

/// One tuning of the receiver in a scan.
public struct ScanStep: Codable, Sendable, Equatable, Identifiable {
    public var index: Int
    public var centerHz: Double
    /// Clean spectrum this step contributes (its usable bandwidth, clipped
    /// to the scan ranges), hertz.
    public var usableLowHz: Double
    public var usableHighHz: Double
    public var id: Int { index }
    public var usable: ClosedRange<Double> { usableLowHz ... usableHighHz }
}

public enum ScanStepPlanner {
    /// Steps that tile the plan's ranges with the usable bandwidth, each
    /// overlapping the next by `overlapFraction` of it.
    ///
    /// - Parameters:
    ///   - usableWidth: clean spectrum per tuning (the receiver profile's
    ///     usable bandwidth at the sample rate), hertz.
    ///   - tunable: the receiver's tuning range; steps whose center would
    ///     fall outside are moved in and ranges outside are skipped.
    public static func steps(for plan: ScanPlan, usableWidth: Double, tunable: ClosedRange<Double>? = nil) -> [ScanStep] {
        guard usableWidth > 0 else { return [] }
        let overlap = min(max(plan.overlapFraction, 0), 0.5)
        let advance = usableWidth * (1 - overlap)
        var steps: [ScanStep] = []
        for var range in plan.mergedRanges {
            if let tunable {
                let low = max(range.lowerBound, tunable.lowerBound), high = min(range.upperBound, tunable.upperBound)
                guard high > low else { continue }
                range = low ... high
            }
            let width = range.upperBound - range.lowerBound
            // Fewest steps that cover the range, spread evenly.
            let count = width <= usableWidth ? 1 : Int(((width - usableWidth) / advance).rounded(.up)) + 1
            let spacing = count > 1 ? (width - usableWidth) / Double(count - 1) : 0
            for i in 0 ..< count {
                var center = count == 1 ? (range.lowerBound + range.upperBound) / 2
                    : range.lowerBound + usableWidth / 2 + Double(i) * spacing
                if let tunable { center = min(max(center, tunable.lowerBound), tunable.upperBound) }
                let low = max(center - usableWidth / 2, range.lowerBound)
                let high = min(center + usableWidth / 2, range.upperBound)
                steps.append(ScanStep(index: steps.count, centerHz: center, usableLowHz: low, usableHighHz: high))
            }
        }
        return steps
    }

    /// Rough time for one pass with no extended dwells, seconds.
    public static func passSeconds(steps: Int, plan: ScanPlan) -> Double {
        Double(steps) * (max(plan.settleSeconds, 0) + max(plan.surveyDwellSeconds, 0))
    }
}

/// Ready-made scan ranges (US allocations; the band plan's bands can be
/// added one by one too).
public struct ScanPreset: Sendable, Identifiable, Equatable {
    public var name: String
    public var ranges: [ScanRange]
    public var id: String { name }

    public static let all: [ScanPreset] = [
        ScanPreset(name: "HF, 1.8 to 30 MHz", ranges: [ScanRange("HF", lowerMHz: 1.8, upperMHz: 30)]),
        ScanPreset(name: "MF and HF, 0.5 to 30 MHz", ranges: [ScanRange("MF and HF", lowerMHz: 0.5, upperMHz: 30)]),
        ScanPreset(name: "HF amateur bands", ranges: [
            ScanRange("160 m", lowerMHz: 1.8, upperMHz: 2.0), ScanRange("80 m", lowerMHz: 3.5, upperMHz: 4.0),
            ScanRange("60 m", lowerMHz: 5.3305, upperMHz: 5.4065), ScanRange("40 m", lowerMHz: 7.0, upperMHz: 7.3),
            ScanRange("30 m", lowerMHz: 10.1, upperMHz: 10.15), ScanRange("20 m", lowerMHz: 14.0, upperMHz: 14.35),
            ScanRange("17 m", lowerMHz: 18.068, upperMHz: 18.168), ScanRange("15 m", lowerMHz: 21.0, upperMHz: 21.45),
            ScanRange("12 m", lowerMHz: 24.89, upperMHz: 24.99), ScanRange("10 m", lowerMHz: 28.0, upperMHz: 29.7),
        ]),
        ScanPreset(name: "Shortwave broadcast bands", ranges: [
            ScanRange("120 m", lowerMHz: 2.3, upperMHz: 2.5), ScanRange("90 m", lowerMHz: 3.2, upperMHz: 3.4),
            ScanRange("75 m", lowerMHz: 3.9, upperMHz: 4.0), ScanRange("60 m", lowerMHz: 4.75, upperMHz: 5.06),
            ScanRange("49 m", lowerMHz: 5.9, upperMHz: 6.2), ScanRange("41 m", lowerMHz: 7.2, upperMHz: 7.45),
            ScanRange("31 m", lowerMHz: 9.4, upperMHz: 9.9), ScanRange("25 m", lowerMHz: 11.6, upperMHz: 12.1),
            ScanRange("22 m", lowerMHz: 13.57, upperMHz: 13.87), ScanRange("19 m", lowerMHz: 15.1, upperMHz: 15.8),
            ScanRange("16 m", lowerMHz: 17.48, upperMHz: 17.9), ScanRange("13 m", lowerMHz: 21.45, upperMHz: 21.85),
        ]),
        ScanPreset(name: "VHF low, 30 to 88 MHz", ranges: [ScanRange("VHF low", lowerMHz: 30, upperMHz: 88)]),
        ScanPreset(name: "VHF aviation and marine", ranges: [
            ScanRange("Airband", lowerMHz: 118, upperMHz: 137), ScanRange("Marine VHF", lowerMHz: 156, upperMHz: 162.025),
            ScanRange("NOAA weather radio", lowerMHz: 162.4, upperMHz: 162.55),
        ]),
        ScanPreset(name: "VHF high, 136 to 174 MHz", ranges: [ScanRange("VHF high", lowerMHz: 136, upperMHz: 174)]),
        ScanPreset(name: "UHF, 400 to 470 MHz", ranges: [ScanRange("UHF", lowerMHz: 400, upperMHz: 470)]),
        ScanPreset(name: "ISM and LoRa (US)", ranges: [
            ScanRange("ISM 433 MHz", lowerMHz: 433.05, upperMHz: 434.79), ScanRange("902 to 928 MHz", lowerMHz: 902, upperMHz: 928),
        ]),
    ]
}
