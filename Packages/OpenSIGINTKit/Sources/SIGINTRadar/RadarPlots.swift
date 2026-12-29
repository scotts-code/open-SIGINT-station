// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// One point of a radar plot.
public struct RadarPlotPoint: Sendable, Equatable, Identifiable {
    public var id: Int
    public var x: Double
    public var y: Double
    /// The pulse behind the point reached full scale.
    public var clipped: Bool

    public init(id: Int, x: Double, y: Double, clipped: Bool = false) {
        self.id = id
        self.x = x
        self.y = y
        self.clipped = clipped
    }
}

/// A histogram bar, with the detection threshold at its position.
public struct RadarHistogramBin: Sendable, Equatable, Identifiable {
    public var id: Int
    /// Bin center, seconds.
    public var interval: Double
    public var count: Int
    public var threshold: Double
}

/// The plots of the Radar Analysis window, as data. Times are seconds from
/// the start of the analyzed signal; drawing is the UI's job.
public enum RadarPlotKind: String, Sendable, CaseIterable, Identifiable {
    case pulseWidth = "Pulse width over time"
    case frequency = "Frequency over time"
    case amplitude = "Amplitude over time (scan)"
    case priSequence = "PRI sequence"
    case deltaTOA = "Delta-TOA"
    case cdif = "CDIF histogram"
    case sdif = "SDIF histogram"

    public var id: String { rawValue }

    /// Axis titles: x, then y.
    public var axes: (x: String, y: String) {
        switch self {
        case .pulseWidth: return ("Time (s)", "Pulse width (µs)")
        case .frequency: return ("Time (s)", "Offset from mean carrier (kHz)")
        case .amplitude: return ("Time (s)", "Pulse amplitude (dBFS)")
        case .priSequence: return ("Pulse number", "Interval to next pulse (µs)")
        case .deltaTOA: return ("Time (s)", "Interval to next pulse (µs)")
        case .cdif, .sdif: return ("Interval (µs)", "Count")
        }
    }

    public var isHistogram: Bool { self == .cdif || self == .sdif }

    /// What the plot shows and how to read it, for a tooltip.
    public var help: String {
        switch self {
        case .pulseWidth: return "Each pulse's width. One band of points is one pulse width; several bands mean several radars or a radar switching modes."
        case .frequency: return "Each pulse's carrier, relative to the emitter's mean. A flat line is a fixed-frequency radar; a spread means frequency agility."
        case .amplitude: return "Each pulse's level. A rotating radar shows a main-beam hump every scan; red points reached full scale (clipped)."
        case .priSequence: return "The interval after each pulse, in order. A constant PRI is a flat line, stagger repeats a few levels, a sliding PRI ramps, jitter scatters."
        case .deltaTOA: return "The same intervals against time, so mode changes line up with the scan. Gaps between beam hits are left out."
        case .cdif: return "Cumulative difference histogram (levels 1 to 4): peaks at the PRIs and their sums. Good for seeing every PRI present."
        case .sdif: return "Sequential difference histogram at level 1, with the Milojevic and Popovic threshold (line): bars above it are PRIs."
        }
    }
}

public enum RadarPlots {
    /// The points of a scatter plot for one emitter's pulses (time order).
    public static func points(_ kind: RadarPlotKind, pulses: [PulseDescriptor]) -> [RadarPlotPoint] {
        switch kind {
        case .pulseWidth:
            return pulses.enumerated().map { i, p in
                RadarPlotPoint(id: i, x: p.timeOfArrival, y: p.pulseWidth * 1e6, clipped: p.clipped == true)
            }
        case .frequency:
            let mean = pulses.isEmpty ? 0 : pulses.map(\.frequency).reduce(0, +) / Double(pulses.count)
            return pulses.enumerated().map { i, p in
                RadarPlotPoint(id: i, x: p.timeOfArrival, y: (p.frequency - mean) / 1e3, clipped: p.clipped == true)
            }
        case .amplitude:
            return pulses.enumerated().map { i, p in
                RadarPlotPoint(id: i, x: p.timeOfArrival, y: p.amplitudeDBFS, clipped: p.clipped == true)
            }
        case .priSequence, .deltaTOA:
            let intervals = self.intervals(pulses)
            return intervals.map { item in
                RadarPlotPoint(id: item.index, x: kind == .priSequence ? Double(item.index) : item.time, y: item.interval * 1e6)
            }
        case .cdif, .sdif:
            return []
        }
    }

    /// Intervals between consecutive pulses, leaving out the long silences
    /// between beam hits (more than 10 times the median interval).
    public static func intervals(_ pulses: [PulseDescriptor]) -> [(index: Int, time: Double, interval: Double)] {
        guard pulses.count >= 2 else { return [] }
        let toas = pulses.map(\.timeOfArrival).sorted()
        var all: [Double] = []
        all.reserveCapacity(toas.count - 1)
        for i in 1 ..< toas.count { all.append(toas[i] - toas[i - 1]) }
        let median = Statistics.median(all)
        var result: [(index: Int, time: Double, interval: Double)] = []
        for (i, d) in all.enumerated() where median <= 0 || d <= 10 * median {
            result.append((index: i, time: toas[i], interval: d))
        }
        return result
    }

    /// CDIF (levels 1 to 4) or SDIF (level 1) histogram of one emitter's
    /// TOAs, over intervals up to `maximumInterval` (default: four times
    /// the median interval), in `bins` bins.
    public static func histogram(_ kind: RadarPlotKind, pulses: [PulseDescriptor], bins: Int = 300,
                                 maximumInterval: Double? = nil) -> [RadarHistogramBin] {
        guard kind.isHistogram, pulses.count >= 3, bins > 0 else { return [] }
        let toas = pulses.map(\.timeOfArrival).sorted()
        let typical = Statistics.median(intervals(pulses).map(\.interval))
        let reach = maximumInterval ?? 4 * typical
        guard reach > 0 else { return [] }
        let width = reach / Double(bins)
        let histogram = kind == .cdif
            ? DifferenceHistogram.cdif(toas: toas, upToLevel: 4, binWidth: width, maxInterval: reach)
            : DifferenceHistogram.sdif(toas: toas, level: 1, binWidth: width, maxInterval: reach)
        return (0 ..< histogram.binCount).map { i in
            RadarHistogramBin(id: i, interval: histogram.center(of: i), count: histogram.counts[i],
                              threshold: kind == .sdif ? histogram.threshold(at: i) : 0)
        }
    }
}
