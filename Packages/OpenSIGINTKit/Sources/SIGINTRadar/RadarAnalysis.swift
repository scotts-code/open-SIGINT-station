// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTMeasure

/// How a radar emitter was seen.
public enum RadarEmitterKind: String, Sendable, Codable, Equatable, CaseIterable {
    /// A pulse train: PDWs, PRI pattern and scan from pulse amplitudes.
    case pulsed
    /// A frequency sweep, such as an FMCW or over-the-horizon radar.
    case swept

    /// The type shown to people, the same in every window.
    public var name: String {
        switch self {
        case .pulsed: return "pulsed radar"
        case .swept: return "swept radar"
        }
    }
}

/// One radar emitter found in the analyzed signal: the Phase 2 report, the
/// pulses behind it, and the radar parameters worked out from them.
public struct RadarEmitter: Sendable, Identifiable, Equatable {
    /// 1, 2, ... in frequency order, counting radars only. The report's id
    /// is the same.
    public var id: Int
    public var kind: RadarEmitterKind
    public var report: SignalReport
    /// The emitter's pulses in time order (empty for a sweep).
    public var pulses: [PulseDescriptor]
    public var derived: [DerivedRadarParameter]
    /// What the pulses carry inside (MOP), when it was analyzed.
    public var intrapulse: IntrapulseReport?

    public init(id: Int, kind: RadarEmitterKind, report: SignalReport, pulses: [PulseDescriptor], derived: [DerivedRadarParameter],
                intrapulse: IntrapulseReport? = nil) {
        self.id = id
        self.kind = kind
        self.report = report
        self.pulses = pulses
        self.derived = derived
        self.intrapulse = intrapulse
    }

    /// Pulses whose tops reached full scale.
    public var clippedPulseCount: Int { pulses.filter { $0.clipped == true }.count }

    /// Carrier (pulsed) or sweep center (swept), hertz.
    public var frequency: Double? { report.centerFrequency.value?.value }
}

/// The result of analyzing a stretch of signal as radar.
public struct RadarAnalysis: Sendable, Equatable {
    public var emitters: [RadarEmitter]
    /// Every pulse found, in time order, including pulses that did not
    /// join an emitter.
    public var pulses: [PulseDescriptor]
    /// Standard uncertainties of each of `pulses`, in the same order; empty
    /// when they were not worked out.
    public var pulseUncertainties: [PulseUncertainty] = []
    /// Reports that are not radar-like (continuous carriers, bursts,
    /// impulses), kept so the window can say what else was there.
    public var otherReports: [SignalReport]
    /// The analyzed band, hertz (absolute when the center was known).
    public var band: ClosedRange<Double>
    /// The analyzed time, seconds from the start of the samples given.
    public var time: ClosedRange<Double>
    public var sampleRate: Double
    /// Whether clipping could be checked (raw receiver samples were given).
    public var clippingChecked: Bool
    public var notes: [String]
    /// Frequencies with energy that were not measured, because there were
    /// more than the analysis takes on (0: everything was measured).
    public var unmeasuredFrequencies = 0
    /// Pulses left out because they leaked in from outside the band.
    public var outsidePulses = 0

    public init(emitters: [RadarEmitter], pulses: [PulseDescriptor], otherReports: [SignalReport], band: ClosedRange<Double>,
                time: ClosedRange<Double>, sampleRate: Double, clippingChecked: Bool, notes: [String]) {
        self.emitters = emitters
        self.pulses = pulses
        self.otherReports = otherReports
        self.band = band
        self.time = time
        self.sampleRate = sampleRate
        self.clippingChecked = clippingChecked
        self.notes = notes
    }

    public var duration: Double { time.upperBound - time.lowerBound }

    /// Pulses anywhere in the analysis that reached full scale.
    public var clippedPulseCount: Int { pulses.filter { $0.clipped == true }.count }

    /// Pulses that belong to a radar emitter.
    public var emitterPulseCount: Int { emitters.reduce(0) { $0 + $1.pulses.count } }

    public func emitter(id: Int) -> RadarEmitter? { emitters.first { $0.id == id } }
}

/// Runs the Phase 2 measurement pipeline on raw receiver samples and keeps
/// what matters for radar: pulsed and swept emitters with their pulses,
/// clipping marks and derived radar parameters. It measures nothing new;
/// everything comes from `SignalAnalyzer` and the `SIGINTMeasure` models.
public struct RadarAnalyzer: Sendable {
    public var signalAnalyzer = SignalAnalyzer()
    /// Speed of propagation for range figures, meters per second.
    public var propagationSpeed = DerivedRadarParameters.speedOfLight
    /// Classifies each pulsed emitter's intrapulse modulation; nil skips it.
    public var intrapulseAnalyzer: IntrapulseAnalyzer? = IntrapulseAnalyzer()

    public init() {}

    /// - Parameters:
    ///   - samples: interleaved IQ straight from the receiver (not a
    ///     filtered channel), so clipping at full scale can be seen.
    ///   - rawSamples: false when `samples` were already filtered, which
    ///     turns the clipping check off.
    ///   - recorded: the part of the spectrum a saved region holds, or nil.
    public func analyze<A: AccuracyModeling>(samples: [Float], sampleRate: Double, centerFrequency: Double?,
                                             band: AnalysisBand = .auto, usableBandwidth: Double? = nil,
                                             rawSamples: Bool = true, recorded: ClosedRange<Double>? = nil,
                                             accuracy: A) -> Result<RadarAnalysis, AnalysisBand.Problem> {
        var analyzer = signalAnalyzer
        if !rawSamples { analyzer.clipLevel = nil }
        switch analyzer.analyze(samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency, band: band,
                                usableBandwidth: usableBandwidth, recorded: recorded, accuracy: accuracy) {
        case let .failure(problem):
            return .failure(problem)
        case let .success(output):
            var analysis = Self.radarAnalysis(from: output, sampleRate: sampleRate, clippingChecked: analyzer.clipLevel != nil,
                                              propagationSpeed: propagationSpeed)
            analysis.pulseUncertainties = PulseUncertainty.all(analysis.pulses, accuracy: accuracy,
                                                               edgeBias: analyzer.edgeInterpolationBias)
            if let intrapulseAnalyzer {
                for i in analysis.emitters.indices where analysis.emitters[i].kind == .pulsed {
                    if Task.isCancelled { break }
                    analysis.emitters[i].intrapulse = intrapulseAnalyzer.analyze(
                        pulses: analysis.emitters[i].pulses, samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency)
                }
            }
            return .success(analysis)
        }
    }

    /// Sorts a measurement output into radar emitters and the rest.
    public static func radarAnalysis(from output: SignalAnalyzer.Output, sampleRate: Double, clippingChecked: Bool,
                                     propagationSpeed: Double = DerivedRadarParameters.speedOfLight) -> RadarAnalysis {
        let start = Double(output.band.samples.lowerBound) / sampleRate
        let end = Double(output.band.samples.upperBound) / sampleRate
        var emitters: [RadarEmitter] = []
        var others: [SignalReport] = []
        for var report in output.reports {
            if let kind = kind(of: report, duration: end - start) {
                let pulses = output.emitterPulses[report.id] ?? []
                report.id = emitters.count + 1
                let derived = DerivedRadarParameters.compute(for: report, kind: kind, propagationSpeed: propagationSpeed)
                emitters.append(RadarEmitter(id: report.id, kind: kind, report: report, pulses: pulses, derived: derived))
            } else {
                others.append(report)
            }
        }
        // The rest are numbered after the radars.
        for i in others.indices { others[i].id = emitters.count + i + 1 }
        var notes = output.notes
        if emitters.isEmpty {
            notes.append(output.reports.isEmpty ? "Nothing stood out from the noise."
                : output.unmeasuredCandidates > 0 ? "No clear radar: no pulse train or sweep was found among the signals that were measured."
                : "No clear radar: no steady pulse train or sweep was found.")
        }
        let clipped = output.pulses.filter { $0.clipped == true }.count
        if clipped > 0 {
            notes.append("\(clipped) pulses reached the receiver's full scale. Lower the gain (or add attenuation) to measure the main beam.")
        }
        if !clippingChecked {
            notes.append("Clipping was not checked: it needs the receiver's raw samples.")
        }
        var analysis = RadarAnalysis(emitters: emitters, pulses: output.pulses, otherReports: others, band: output.band.frequencies,
                                     time: start ... max(end, start), sampleRate: sampleRate, clippingChecked: clippingChecked, notes: notes)
        analysis.unmeasuredFrequencies = output.unmeasuredCandidates
        analysis.outsidePulses = output.outsidePulses
        return analysis
    }

    /// The shortest single sweep taken for a radar, as a share of the time
    /// analyzed.
    static let minimumSingleSweepShare = 0.05

    /// Longest mean PRI of a pulsed radar, seconds: 50 ms already reaches
    /// 7,500 km. Slower trains are events that repeat for another reason
    /// (in a short recording that loops, the same few pulses of two radars
    /// meet again every time round).
    static let longestPRI = 0.05

    /// Pulsed when the report has a pulse train with a PRI pattern, a PRI
    /// a radar could have and enough pulses that chance would not give it (`isRegular`): a few of
    /// many clicks always line up. Swept when it has a measured
    /// sweep that repeats, or that lasts a good part of the time analyzed:
    /// one short line is as likely a few clicks in a row.
    public static func kind(of report: SignalReport, duration: Double) -> RadarEmitterKind? {
        if let sweep = report.sweep, report.family == .swept, let rate = sweep.rate.value {
            if sweep.sweeps >= 2 { return .swept }
            let length = (sweep.span.value?.value ?? 0) / max(abs(rate.value), 1e-9)
            return length >= minimumSingleSweepShare * duration ? .swept : nil
        }
        guard report.family == .pulsed, SignalAnalyzer.isRegular(report) else { return nil }
        if let pri = report.pulses?.pri.meanPRI.value?.value, pri > longestPRI { return nil }
        return .pulsed
    }
}
