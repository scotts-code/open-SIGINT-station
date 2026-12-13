// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
import SIGINTSources

/// What the Radar Analysis window shows: the latest radar analysis, which
/// emitter is selected and which plot. One per station.
@MainActor
@Observable
public final class RadarWorkspace {
    public internal(set) var analysis: RadarAnalysis?
    public internal(set) var isWorking = false
    /// What was analyzed, in words ("Selection: 1.2 MHz around 1.030 GHz, 4.8 s").
    public internal(set) var sourceDescription = ""
    /// Wall-clock time of the first analyzed sample (seconds since 2001-01-01).
    public internal(set) var startTime: Double?
    /// Radio frequency of the capture center when the analysis ran.
    public internal(set) var captureCenter: Double?
    /// Why the last request could not run, if it couldn't.
    public internal(set) var problem: String?
    public var selectedEmitterID: Int?
    public var plotKind: RadarPlotKind = .amplitude
    /// Seconds of the newest raw signal that Analyze Recent Signal takes.
    public var recentSeconds: Double = 10
    /// The last pulse table written by Export.
    public internal(set) var lastExport: URL?

    init() {}

    public var selectedEmitter: RadarEmitter? {
        guard let analysis else { return nil }
        if let id = selectedEmitterID, let e = analysis.emitter(id: id) { return e }
        return analysis.emitters.first
    }

    /// Clears the results.
    public func clear() {
        analysis = nil
        selectedEmitterID = nil
        sourceDescription = ""
        startTime = nil
        problem = nil
    }
}

public extension StationController {
    /// True when a box is drawn on the waterfall.
    var canAnalyzeSelectionAsRadar: Bool { selection != nil && !radar.isWorking }

    /// True when raw signal is flowing or buffered.
    var canAnalyzeRecentAsRadar: Bool { bufferedSamples != nil && !radar.isWorking }

    /// Analyzes the box drawn on the waterfall as radar: its band and its
    /// time, from the raw signal buffer.
    func analyzeSelectionAsRadar() async {
        guard let region = selection else {
            radar.problem = "Draw a box on the waterfall first."
            return
        }
        guard coverage(of: region).state != .displayOnly,
              let slice = capture.slice(channel: region.channel, range: region.samples) else {
            radar.problem = coverage(of: region).summary
            return
        }
        let band = AnalysisBand(mode: .manual(lower: region.frequency.lowerBound, upper: region.frequency.upperBound))
        let description = String(format: "Selection: %@ around %@, %.1f s",
                                 FrequencyFormatting.string(hertz: region.bandwidth),
                                 FrequencyFormatting.string(hertz: (region.frequency.lowerBound + region.frequency.upperBound) / 2, decimals: 3),
                                 slice.duration)
        await runRadarAnalysis(slice: slice, band: band, description: description)
    }

    /// Analyzes the newest `radar.recentSeconds` of raw signal as radar, in
    /// the analysis band (or the whole capture when the band is automatic).
    func analyzeRecentAsRadar() async {
        guard let range = capture.sampleRange(channel: displayedChannel), let newest = displayHistory.newest,
              newest.sampleRate > 0 else {
            radar.problem = "No raw signal yet: start a receiver or open a recording."
            return
        }
        let want = Int(radar.recentSeconds * newest.sampleRate)
        let start = max(range.lowerBound, range.upperBound - max(want, 1))
        guard let slice = capture.slice(channel: displayedChannel, range: start ..< range.upperBound) else {
            radar.problem = "The raw signal buffer is empty."
            return
        }
        let band = AnalysisBand(mode: analysisBand.mode)
        let what: String
        switch band.mode {
        case .auto: what = "the whole capture"
        case let .manual(lower, upper):
            what = String(format: "%@ around %@", FrequencyFormatting.string(hertz: upper - lower),
                          FrequencyFormatting.string(hertz: (lower + upper) / 2, decimals: 3))
        }
        await runRadarAnalysis(slice: slice, band: band,
                               description: String(format: "Last %.1f s of %@", slice.duration, what))
    }

    /// Writes the pulse table (CSV) and the emitter reports (JSON) next to
    /// the recordings, and returns the CSV's URL.
    @discardableResult
    func exportRadarAnalysis() -> URL? {
        guard let analysis = radar.analysis else { return nil }
        do {
            let base = try newRecordingURL(prefix: "radar")
            let csv = base.appendingPathExtension("csv")
            try analysis.pulseTableCSV().write(to: csv, atomically: true, encoding: .utf8)
            try analysis.reportsJSON().write(to: base.appendingPathExtension("json"))
            radar.lastExport = csv
            log("Radar pulse table saved: \(csv.lastPathComponent)")
            return csv
        } catch {
            errorMessage = "Could not save the radar results: \(error.localizedDescription)"
            return nil
        }
    }

    /// Runs the radar analysis off the main thread and publishes it.
    internal func runRadarAnalysis(slice: RollingIQBuffer.Slice, band: AnalysisBand, description: String) async {
        let workspace = radar
        workspace.isWorking = true
        workspace.problem = nil
        defer { workspace.isWorking = false }
        let profile = receiver?.profile ?? activeProfile ?? ReceiverProfile.conservativeDefault(sampleRate: slice.sampleRate)
        var settings = displayedSettings ?? ReceiverSettings(sampleRate: slice.sampleRate, centerFrequencyHz: slice.centerFrequency ?? 0)
        settings.sampleRate = slice.sampleRate
        if let center = slice.centerFrequency { settings.centerFrequencyHz = center }
        let accuracy = ProfileAccuracy(receiver: profile, settings: settings, antenna: activeAntenna)
        let usable = profile.usableBandwidth(sampleRate: slice.sampleRate, modeName: settings.modeName)
        var notes: [String] = []
        if slice.tooOldSamples > 0 {
            notes.append(String(format: "The first %.1f s asked for is older than the raw signal buffer and is left out.",
                                Double(slice.tooOldSamples) / slice.sampleRate))
        }
        if slice.missingSamples > 0 { notes.append("\(slice.missingSamples) samples the receiver dropped are zeros: pulses there are missing.") }
        if slice.retuned { notes.append("The receiver was retuned: only the part after the retune is used.") }
        if overloaded { notes.append("The receiver reports an overload now: pulse levels and the scan fit may be wrong. Raise the gain reduction.") }
        let result = await Task.detached(priority: .userInitiated) {
            RadarAnalyzer().analyze(samples: slice.samples, sampleRate: slice.sampleRate, centerFrequency: slice.centerFrequency,
                                    band: band, usableBandwidth: usable, accuracy: accuracy)
        }.value
        switch result {
        case let .failure(problem):
            workspace.problem = "Could not analyze: \(problem)"
        case var .success(analysis):
            analysis.notes = notes + analysis.notes
            workspace.analysis = analysis
            workspace.sourceDescription = description
            workspace.startTime = timeOfSample(slice.startIndex)
            workspace.captureCenter = slice.centerFrequency
            if workspace.selectedEmitterID.flatMap({ analysis.emitter(id: $0) }) == nil {
                workspace.selectedEmitterID = analysis.emitters.first?.id
            }
            log("Radar analysis: \(analysis.emitters.count) emitter(s) in \(description.prefix(1).lowercased() + description.dropFirst())")
        }
    }
}
#endif
