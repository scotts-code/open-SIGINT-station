// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
    /// When the running analysis started, for the elapsed time shown.
    public internal(set) var workStarted: Date?
    /// The running analysis, so it can be stopped.
    @ObservationIgnored private var job: Task<Result<RadarAnalysis, AnalysisBand.Problem>, Never>?
    /// Counts analyses, so that a stopped one that ends late is told apart
    /// from the one started after it.
    @ObservationIgnored private var jobNumber = 0
    /// Radar Analysis windows on screen.
    @ObservationIgnored private(set) var openWindows = 0
    /// The box these results are of, or nil for the newest signal.
    public let selectionID: Int?
    /// What was analyzed, in words ("Selection: 1.2 MHz around 1.030 GHz, 4.8 s").
    public internal(set) var sourceDescription = ""
    /// When the first analyzed sample was received (seconds since 2001-01-01).
    public internal(set) var startTime: Double?
    /// What the running or last refused request asked for, in words.
    public internal(set) var requestDescription = ""
    /// Radio frequency of the capture center when the analysis ran.
    public internal(set) var captureCenter: Double?
    /// Why the last request could not run, if it couldn't.
    public internal(set) var problem: String?
    public var selectedEmitterID: Int?
    public var plotKind: RadarPlotKind = .amplitude
    /// Seconds of the newest raw signal that Analyze Recent Signal takes.
    public var recentSeconds: Double = 10
    /// Where the analyzed signal came from, for the exported files.
    @ObservationIgnored var exportContext: RadarExportContext?
    /// The last pulse table written by Export.
    public internal(set) var lastExport: URL?

    // Labeling

    /// Hand labels for the current analysis (nil until labeling starts).
    public var labels: RadarLabelSet?
    /// Pulses picked in the Labels tab's table.
    public var selectedLabelPulses: Set<Int> = []
    /// The analysis compared with the open recording's labels.
    public internal(set) var score: RadarLabelScore?
    /// The last labeled clip saved.
    public internal(set) var lastClip: URL?
    /// The analyzed samples, kept (when not too long) so they can be saved
    /// as a labeled clip.
    @ObservationIgnored var analyzedSlice: RollingIQBuffer.Slice?
    /// The recording that was analyzed, if one was.
    @ObservationIgnored var recordingURL: URL?
    /// Where the analyzed samples start in the source (sample index).
    public internal(set) var analyzedStartIndex: Int?
    /// Pulse picked in the Intrapulse tab, by its index in the emitter.
    public var intrapulsePulse: Int?
    /// Longest stretch kept for a labeled clip, interleaved floats (32 M
    /// samples: 128 MB).
    static let clipLimit = 64_000_000

    init(selectionID: Int? = nil) { self.selectionID = selectionID }

    /// Runs one analysis off the main thread, replacing one still running.
    /// Returns nil when it was stopped.
    func run(_ work: @escaping @Sendable () -> Result<RadarAnalysis, AnalysisBand.Problem>) async
        -> Result<RadarAnalysis, AnalysisBand.Problem>? {
        job?.cancel()
        jobNumber += 1
        let number = jobNumber
        isWorking = true
        workStarted = Date()
        problem = nil
        let task = Task.detached(priority: .userInitiated, operation: work)
        job = task
        let result = await task.value
        guard number == jobNumber, !task.isCancelled else { return nil }
        finishJob()
        return result
    }

    /// Stops the running analysis. The window is free again at once; the
    /// work ends, and its memory goes, at its next check (a second or so).
    /// The results of the analysis before it stay.
    public func stop() {
        guard isWorking else { return }
        job?.cancel()
        finishJob()
        problem = "Stopped before it finished."
    }

    private func finishJob() {
        job = nil
        isWorking = false
        workStarted = nil
    }

    func windowOpened() { openWindows += 1 }

    /// Closing the last Radar Analysis window stops the analysis: nobody is
    /// waiting for it.
    func windowClosed() {
        openWindows = max(0, openWindows - 1)
        if openWindows == 0 { stop() }
    }

    /// True when the results shown are from an earlier request than the
    /// latest one, which is still running, was stopped or could not run.
    public var showsEarlierResults: Bool { analysis != nil && (isWorking || problem != nil) }

    /// The window's title.
    public var windowTitle: String {
        "Radar Analysis: " + (selectionID.map { WaterfallSelection.name($0) } ?? "Recent Signal")
    }

    /// The header's title.
    public var title: String {
        if showsEarlierResults { return "Earlier result: " + sourceDescription }
        if isWorking, !requestDescription.isEmpty { return "Analyzing: " + requestDescription }
        return sourceDescription.isEmpty ? "No radar analysis yet" : sourceDescription
    }

    /// True when the analyzed samples are kept and can be saved as a clip.
    public var canSaveClip: Bool { labels != nil && analyzedSlice != nil }

    /// Why a clip can't be saved, if it can't.
    public var clipProblem: String? {
        if labels == nil { return "Start labeling first." }
        if analyzedSlice == nil {
            return "The analyzed signal was too long to keep in memory: analyze a shorter selection (32 million samples at most) to save it as a clip."
        }
        return nil
    }

    /// Starts labeling from the analysis: every radar pulse as detected.
    public func startLabeling() {
        guard let analysis else { return }
        labels = RadarLabelSet.draft(from: analysis)
        selectedLabelPulses = []
        score = nil
    }

    public var selectedEmitter: RadarEmitter? {
        guard let analysis else { return nil }
        if let id = selectedEmitterID, let e = analysis.emitter(id: id) { return e }
        return analysis.emitters.first
    }

    /// Clears the results.
    public func clear() {
        analysis = nil
        labels = nil
        score = nil
        analyzedSlice = nil
        analyzedStartIndex = nil
        selectedLabelPulses = []
        intrapulsePulse = nil
        selectedEmitterID = nil
        sourceDescription = ""
        requestDescription = ""
        startTime = nil
        exportContext = nil
        problem = nil
    }
}

public extension StationController {
    /// True when a box is drawn on the waterfall.
    var canAnalyzeSelectionAsRadar: Bool {
        guard let id = activeSelectionID else { return false }
        return radarWorkspaces[id]?.isWorking != true
    }

    /// True when raw signal is flowing or buffered.
    var canAnalyzeRecentAsRadar: Bool { hasRawSignal && !recentRadar.isWorking }

    /// Analyzes a box (by default the active one) as radar: its band and its
    /// time, from its raw signal. The results go to the box's own workspace.
    func analyzeSelectionAsRadar(id: Int? = nil) async {
        guard let id = id ?? activeSelectionID, let chosen = selection(id: id) else {
            radar.problem = "Draw a box on the waterfall first."
            return
        }
        let region = chosen.region
        openRadar(forSelection: id)
        guard let radar = radarWorkspaces[id], !radar.isWorking else { return }
        guard let signal = await rawSignal(of: region) else {
            radar.problem = noRawSignalReason(region)
            return
        }
        let band = AnalysisBand(mode: .manual(lower: region.frequency.lowerBound, upper: region.frequency.upperBound))
        let description = String(format: "%@: %@ around %@, %.1f s", chosen.name,
                                 FrequencyFormatting.string(hertz: region.bandwidth),
                                 FrequencyFormatting.string(hertz: (region.frequency.lowerBound + region.frequency.upperBound) / 2, decimals: 3),
                                 signal.slice.duration)
        await runRadarAnalysis(slice: signal.slice, band: band, description: description, in: radar,
                               signal: signal)
    }

    /// Why a box has no raw signal to analyze, and what to do about it.
    internal func noRawSignalReason(_ region: WaterfallRegion) -> String {
        let why = sourceRestarted(since: region)
            ? "The signal has started over since this part of the waterfall (a recording was moved back, or the source restarted), and its raw signal went with it."
            : "This box is older than the raw signal buffer."
        return why + " Only the display data is left, and radar analysis needs the raw signal. Draw a box on newer signal, near the top of the waterfall."
    }

    /// Analyzes the newest `radar.recentSeconds` of raw signal as radar, in
    /// the analysis band (or the whole capture when the band is automatic).
    func analyzeRecentAsRadar() async {
        let radar = recentRadar
        currentRadarID = 0
        guard let range = capture.sampleRange(channel: displayedChannel), let newest = displayHistory.newest,
              newest.sampleRate > 0 else {
            radar.problem = "No raw signal yet: start a receiver or open a recording."
            return
        }
        let want = Int(radar.recentSeconds * newest.sampleRate)
        let start = max(range.lowerBound, range.upperBound - max(want, 1))
        guard let slice = await sliceOffMain(channel: displayedChannel, range: start ..< range.upperBound) else {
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
                               description: String(format: "Last %.1f s of %@", slice.duration, what), in: radar)
    }

    /// Writes three files next to the recordings, and returns the CSV's URL:
    /// the pulse table (`.csv`), what its columns refer to (`.json`), and one
    /// observation per emitter (`.observations.json`). The formats are in
    /// `Docs/signal-characteristics-format.md`.
    @discardableResult
    func exportRadarAnalysis(_ workspace: RadarWorkspace? = nil) -> URL? {
        let radar = workspace ?? self.radar
        guard let analysis = radar.analysis else { return nil }
        do {
            let base = try newRecordingURL(prefix: "radar", centerFrequency: radar.captureCenter)
            let csv = base.appendingPathExtension("csv")
            let context = radar.exportContext ?? RadarExportContext(frequencyIsAbsolute: radar.captureCenter != nil)
            let table = analysis.pulseTable(name: csv.lastPathComponent, context: context)
            try table.csv().write(to: csv, atomically: true, encoding: .utf8)
            try table.description.jsonData().write(to: base.appendingPathExtension("json"), options: .atomic)
            try analysis.observations(context: context).jsonData()
                .write(to: base.appendingPathExtension("observations.json"), options: .atomic)
            radar.lastExport = csv
            offerSaveFolder(for: csv)
            log("Radar pulse table saved: \(csv.lastPathComponent)")
            return csv
        } catch {
            errorMessage = "Could not save the radar results: \(error.localizedDescription)"
            return nil
        }
    }

    /// Where an analyzed slice came from, as things stand now: its clock
    /// time, recording, receiver model and level calibration.
    internal func radarExportContext(for analysis: RadarAnalysis, slice: RollingIQBuffer.Slice, signal: BoxSignal? = nil) -> RadarExportContext {
        var start: RecordTime?
        var recording: RecordingPlayback?
        let reception = signal?.reception
        if let file = reception == nil ? fileSource?.recording : reception?.recording {
            let playback = RecordingPlayback(file: file.metadataURL.lastPathComponent, fileSamples: file.sampleCount,
                                             startIndex: slice.startIndex, count: slice.samples.count / 2)
            recording = playback
            start = FileSource.recordingAnchor(startDate: file.metadata.startDate, sampleRate: file.sampleRate)
                .map { RecordTime(ofSample: playback.start, anchor: $0) }
        } else {
            start = (signal?.anchor ?? capture.timeAnchor(channel: slice.channel, near: slice.startIndex))
                .map { RecordTime(ofSample: slice.startIndex, anchor: $0) }
        }
        let profile = reception == nil ? receiver?.profile ?? activeProfile : reception?.profile
        // The calibration is the open source's: not for a box from another.
        let calibrated = reception.map { $0.source == sourceNumber } ?? true
        return RadarExportContext(start: start, recording: recording, receiver: profile.map { $0.model ?? $0.name },
                                  level: calibrated ? radarLevelReference(band: analysis.band) : nil,
                                  frequencyIsAbsolute: slice.centerFrequency != nil, emitters: analysis.emitters)
    }

    /// The level calibration over a band, copied so that it still holds
    /// after the receiver's settings change. Nil without a calibration.
    private func radarLevelReference(band: ClosedRange<Double>) -> LevelReference? {
        let steps = 64
        let width = band.upperBound - band.lowerBound
        var points: [FrequencyPoint] = []
        for i in 0 ... steps {
            let frequency = band.lowerBound + width * Double(i) / Double(steps)
            guard let offset = calibratedLevelOffset(atHz: frequency) else { return nil }
            points.append(FrequencyPoint(frequencyHz: frequency, value: offset))
        }
        let table = points
        // The same choice of calibration as calibratedLevelOffset makes.
        let middle = band.lowerBound + width / 2
        let isMenuCalibration = calibratedAccuracy?.dBm(fromDBFS: 0, atHz: middle, at: levelPlane) != nil
        let uncertainty = isMenuCalibration ? activeLevelCalibration?.uncertaintyDB
            : receiver?.profile.calibration?.amplitudeUncertaintyDB
        return LevelReference(plane: levelPlane.rawValue, uncertainty: uncertainty) { table.interpolated(atHz: $0) }
    }

    // MARK: Labels

    /// The open recording's radar labels, if it has any.
    var recordingRadarLabels: RadarLabelSet? {
        fileSource.flatMap { RadarLabelSet(metadata: $0.recording.metadata) }
    }

    /// True when the open recording has radar labels and there is an
    /// analysis of it to score.
    var canScoreAgainstRecordingLabels: Bool { canScore(radar) }

    internal func canScore(_ radar: RadarWorkspace) -> Bool {
        guard radar.analysis != nil, radar.analyzedStartIndex != nil, recordingRadarLabels != nil else { return false }
        // Not against the labels of another recording opened since.
        return radar.recordingURL == nil || radar.recordingURL == fileSource?.recording.metadataURL
    }

    /// Compares the radar analysis with the open recording's labels.
    @discardableResult
    func scoreAgainstRecordingLabels(_ workspace: RadarWorkspace? = nil) -> RadarLabelScore? {
        let radar = workspace ?? self.radar
        guard let analysis = radar.analysis, let start = radar.analyzedStartIndex, let file = fileSource else {
            radar.problem = "Open a labeled recording and analyze part of it first."
            return nil
        }
        guard let labels = RadarLabelSet(metadata: file.recording.metadata) else {
            radar.problem = "\(file.recording.name) has no radar labels."
            return nil
        }
        // A looping recording counts its samples on from the end: wrap, and
        // carry the labels on for an analysis that runs past the end.
        let count = max(file.recording.sampleCount, 1)
        let offset = Double(start % count) / analysis.sampleRate
        let round = Double(count) / analysis.sampleRate
        let score = labels.repeated(every: round, until: offset + analysis.time.upperBound).score(analysis, analysisStart: offset)
        radar.score = score
        log("Radar analysis scored against the labels of \(file.recording.name): " + (score.summary().first ?? ""))
        return score
    }

    /// Saves the analyzed signal as a new SigMF recording with the labels
    /// as annotations, and returns its metadata file.
    @discardableResult
    func saveLabeledClip(_ workspace: RadarWorkspace? = nil) -> URL? {
        let radar = workspace ?? self.radar
        guard let labels = radar.labels, let slice = radar.analyzedSlice else {
            radar.problem = radar.clipProblem
            return nil
        }
        do {
            // Written with SigMFWriter, not IQRecorder, so checked here.
            try privacyPolicy.requireRecordable(centerFrequency: slice.centerFrequency, sampleRate: slice.sampleRate)
            var global: [String: JSONValue] = [:]
            SigMFMetadata.declareExtension(in: &global, name: SigMFMetadata.projectNamespace, version: SigMFMetadata.projectNamespaceVersion)
            let emitters = labels.emitters.map(\.name).joined(separator: ", ")
            let startDate = Date(timeIntervalSinceReferenceDate: radar.startTime ?? timeOfSample(slice.startIndex))
            let writer = try SigMFWriter(
                baseURL: try newRecordingURL(prefix: "radar-labels", centerFrequency: slice.centerFrequency, date: startDate), sampleRate: slice.sampleRate, centerFrequency: slice.centerFrequency,
                startDate: startDate,
                description: "Radar labels: \(emitters.isEmpty ? "none" : emitters) (\(radar.sourceDescription))",
                extraGlobal: global)
            try writer.append(slice.samples)
            for annotation in labels.annotations() {
                var fields = annotation
                let start = Int(fields.removeValue(forKey: "core:sample_start")?.intValue ?? 0)
                let count = Int(fields.removeValue(forKey: "core:sample_count")?.intValue ?? 1)
                writer.annotate(sampleStart: start, sampleCount: count, fields: fields)
            }
            let recording = try writer.finish()
            radar.lastClip = recording.metadataURL
            offerSaveFolder(for: recording.metadataURL)
            log("Labeled radar clip saved: \(recording.metadataURL.lastPathComponent) (\(labels.pulses.filter { $0.state.isPulse }.count) pulses)")
            return recording.metadataURL
        } catch {
            errorMessage = "Could not save the labeled clip: \(error.localizedDescription)"
            return nil
        }
    }

    /// Runs the radar analysis off the main thread and publishes it.
    internal func runRadarAnalysis(slice: RollingIQBuffer.Slice, band: AnalysisBand, description: String, in workspace: RadarWorkspace,
                                   signal: BoxSignal? = nil) async {
        // As it was when the box was drawn, if that was noted.
        let reception = signal?.reception
        workspace.requestDescription = description
        let profile = (reception == nil ? receiver?.profile ?? activeProfile : reception?.profile) ?? ReceiverProfile.conservativeDefault(sampleRate: slice.sampleRate)
        var settings = (reception == nil ? displayedSettings : reception?.settings) ?? ReceiverSettings(sampleRate: slice.sampleRate, centerFrequencyHz: slice.centerFrequency ?? 0)
        settings.sampleRate = slice.sampleRate
        if let center = slice.centerFrequency { settings.centerFrequencyHz = center }
        let accuracy = ProfileAccuracy(receiver: profile, settings: settings, antenna: reception == nil ? activeAntenna : reception?.antenna)
        let savedBand = signal == nil ? savedBand : signal?.savedBand
        let usable = profile.usableBandwidth(sampleRate: slice.sampleRate, modeName: settings.modeName)
        var notes: [String] = []
        if slice.tooOldSamples > 0 {
            notes.append(String(format: "The first %.1f s asked for is older than the raw signal buffer and is left out.",
                                Double(slice.tooOldSamples) / slice.sampleRate))
        }
        if slice.missingSamples > 0 { notes.append("\(slice.missingSamples) samples the receiver dropped are zeros: pulses there are missing.") }
        if slice.retuned { notes.append("The receiver was retuned: only the part after the retune is used.") }
        if overloaded, reception.map({ $0.source == sourceNumber }) ?? true { notes.append("The receiver reports an overload now: pulse levels and the scan fit may be wrong. Turn down the IF gain.") }
        let result = await workspace.run {
            RadarAnalyzer().analyze(samples: slice.samples, sampleRate: slice.sampleRate, centerFrequency: slice.centerFrequency,
                                    band: band, usableBandwidth: usable, recorded: savedBand, accuracy: accuracy)
        }
        guard let result else { return }
        switch result {
        case let .failure(problem):
            workspace.problem = "Could not analyze: \(problem)"
        case var .success(analysis):
            analysis.notes = notes + analysis.notes
            workspace.analysis = analysis
            workspace.labels = nil
            workspace.score = nil
            workspace.selectedLabelPulses = []
            workspace.intrapulsePulse = nil
            workspace.analyzedSlice = slice.samples.count <= RadarWorkspace.clipLimit ? slice : nil
            workspace.analyzedStartIndex = slice.startIndex
            workspace.sourceDescription = description
            workspace.startTime = signal?.startTime ?? timeOfSample(slice.startIndex)
            workspace.captureCenter = slice.centerFrequency
            workspace.exportContext = radarExportContext(for: analysis, slice: slice, signal: signal)
            workspace.recordingURL = (reception == nil ? fileSource?.recording : reception?.recording)?.metadataURL
            if workspace.selectedEmitterID.flatMap({ analysis.emitter(id: $0) }) == nil {
                workspace.selectedEmitterID = analysis.emitters.first?.id
            }
            log("Radar analysis: \(counted(analysis.emitters.count, "emitter")) in \(description.prefix(1).lowercased() + description.dropFirst())")
        }
    }
}
#endif
