// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
import SIGINTStation

/// The waterfall history, raw signal, trace and detection settings, saved with the session.
public struct HistorySettings: Equatable, Sendable, Codable {
    /// How far back the waterfall can be scrolled.
    public var depth: HistoryDepth = .fifteenMinutes
    /// Seconds of raw IQ kept in memory.
    public var iqSeconds: Double = 30
    /// Most space the raw signal of a paused view may take, GB; 0 keeps
    /// none. There is no choice without a limit.
    public var pausedLimitGB: Double = 4 {
        didSet { pausedLimitGB = Self.pausedLimit(pausedLimitGB) }
    }
    /// Save the raw signal around each event to a SigMF file.
    public var autoSave = false
    public var autoSaveBefore: Double = 2
    public var autoSaveAfter: Double = 2
    public var autoSaveKinds: Set<SpectrumEventKind> = [.impulse]
    /// Event kinds listed and marked.
    public var shownKinds: Set<SpectrumEventKind> = [.impulse, .newCarrier]
    /// `shownKinds` with bursty signals, which show along with impulses.
    public var allShownKinds: Set<SpectrumEventKind> { shownKinds.contains(.impulse) ? shownKinds.union([.burstySignal]) : shownKinds }
    public var traceSide: TraceSide = .right
    public var traceMetric: IntensityMetric = .median
    public var occupancyThresholdDB: Float = 3
    /// Signal-free frequency segments (absolute, hertz) for watching the
    /// background alone: the trace, impulse marks and modulation spectrum use
    /// them when `useBackgroundZones` is on and a zone is in view.
    public var backgroundZones: [ClosedRange<Double>] = []
    public var useBackgroundZones = true
    /// Lines averaged when drawing the trace (1 is off); analysis uses the raw values.
    public var traceSmoothing = 1
    /// Tint the analysis band, selections and zones on the waterfall. Off by
    /// default: a tint over the waterfall reads like stronger signal, so
    /// they are drawn as outlines.
    public var tintOverlays = false
    /// Draw event marks on the waterfall.
    public var showEventMarks = true
    /// Draw event ticks on the history bar.
    public var showHistoryTicks = true
    /// Draw an open recording's SigMF annotations as boxes on the waterfall.
    public var showRecordingAnnotations = true
    /// Allow decoded bits to be written to disk (CSV, pcap). Off by default;
    /// the app shows `BitsSaving.warning` before turning it on.
    public var saveDecodedBits = false
    /// Order of the Events list in the sidebar.
    public var eventSort: EventSort = .newest
    /// Carrier inventory: on, how carriers are found and remembered, and
    /// which carriers get their data saved automatically.
    public var inventoryEnabled = true
    public var carrierSettings = CarrierSettings()
    public var carrierSaveRules: [CarrierSaveRule] = []
    /// Most disk the automatically saved carrier data may take; the oldest
    /// files go first.
    public var carrierStorageLimitMB: Double = 2_000
    /// What the Events list shows.
    public var eventListMode: EventListMode = .events
    /// Automatic event detection. Off: the detector does no work at all.
    public var detectionEnabled = true
    public var detectImpulses = true
    public var detectCarriers = true
    /// A broadband impulse: the band's median rises this far above its baseline.
    public var impulseThresholdDB: Float = 3
    /// A new carrier: this far above the slow background ...
    public var carrierThresholdDB: Float = 10
    /// ... for at least this long ...
    public var carrierSeconds: Double = 1
    /// ... and at least this wide (0 marks any width).
    public var carrierMinimumBandwidthHz: Double = 0

    /// Choices for the raw IQ buffer, seconds.
    public static let iqChoices: [Double] = [10, 30, 60, 120, 300]
    /// Choices for what a paused view may keep, GB.
    public static let pausedChoices: [Double] = [0, 1, 2, 4, 8, 16, 32]

    /// The limit within the range allowed, whatever a settings file says.
    static func pausedLimit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), pausedChoices.last ?? 0) : HistorySettings().pausedLimitGB
    }

    /// "4 GB", "Off".
    static func pausedLimitText(_ value: Double) -> String { value > 0 ? String(format: "%g GB", value) : "Off" }

    /// Most auto-saves in any hour, so a storm of impulses cannot fill the disk.
    public static let maximumAutoSavesPerHour = 60

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case depth, iqSeconds, pausedLimitGB, autoSave, autoSaveBefore, autoSaveAfter, autoSaveKinds, shownKinds, traceSide, traceMetric
        case occupancyThresholdDB, backgroundZones, useBackgroundZones, traceSmoothing, tintOverlays, showEventMarks
        case showHistoryTicks, showRecordingAnnotations, saveDecodedBits, detectionEnabled, detectImpulses, detectCarriers, impulseThresholdDB, carrierThresholdDB
        case carrierSeconds, carrierMinimumBandwidthHz, eventSort
        case inventoryEnabled, carrierSettings, carrierSaveRules, carrierStorageLimitMB, eventListMode
    }

    // Every field is optional in the file, so a session saved by an older
    // or newer build still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HistorySettings()
        depth = (try? c.decodeIfPresent(HistoryDepth.self, forKey: .depth)) ?? d.depth
        iqSeconds = (try? c.decodeIfPresent(Double.self, forKey: .iqSeconds)) ?? d.iqSeconds
        pausedLimitGB = Self.pausedLimit((try? c.decodeIfPresent(Double.self, forKey: .pausedLimitGB)) ?? d.pausedLimitGB)
        autoSave = (try? c.decodeIfPresent(Bool.self, forKey: .autoSave)) ?? d.autoSave
        autoSaveBefore = (try? c.decodeIfPresent(Double.self, forKey: .autoSaveBefore)) ?? d.autoSaveBefore
        autoSaveAfter = (try? c.decodeIfPresent(Double.self, forKey: .autoSaveAfter)) ?? d.autoSaveAfter
        autoSaveKinds = (try? c.decodeIfPresent(Set<SpectrumEventKind>.self, forKey: .autoSaveKinds)) ?? d.autoSaveKinds
        shownKinds = (try? c.decodeIfPresent(Set<SpectrumEventKind>.self, forKey: .shownKinds)) ?? d.shownKinds
        traceSide = (try? c.decodeIfPresent(TraceSide.self, forKey: .traceSide)) ?? d.traceSide
        traceMetric = (try? c.decodeIfPresent(IntensityMetric.self, forKey: .traceMetric)) ?? d.traceMetric
        occupancyThresholdDB = (try? c.decodeIfPresent(Float.self, forKey: .occupancyThresholdDB)) ?? d.occupancyThresholdDB
        backgroundZones = (try? c.decodeIfPresent([ClosedRange<Double>].self, forKey: .backgroundZones)) ?? d.backgroundZones
        useBackgroundZones = (try? c.decodeIfPresent(Bool.self, forKey: .useBackgroundZones)) ?? d.useBackgroundZones
        traceSmoothing = (try? c.decodeIfPresent(Int.self, forKey: .traceSmoothing)) ?? d.traceSmoothing
        tintOverlays = (try? c.decodeIfPresent(Bool.self, forKey: .tintOverlays)) ?? d.tintOverlays
        showEventMarks = (try? c.decodeIfPresent(Bool.self, forKey: .showEventMarks)) ?? d.showEventMarks
        showHistoryTicks = (try? c.decodeIfPresent(Bool.self, forKey: .showHistoryTicks)) ?? d.showHistoryTicks
        showRecordingAnnotations = (try? c.decodeIfPresent(Bool.self, forKey: .showRecordingAnnotations)) ?? d.showRecordingAnnotations
        saveDecodedBits = (try? c.decodeIfPresent(Bool.self, forKey: .saveDecodedBits)) ?? d.saveDecodedBits
        eventSort = (try? c.decodeIfPresent(EventSort.self, forKey: .eventSort)) ?? d.eventSort
        inventoryEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .inventoryEnabled)) ?? d.inventoryEnabled
        carrierSettings = (try? c.decodeIfPresent(CarrierSettings.self, forKey: .carrierSettings)) ?? d.carrierSettings
        carrierSaveRules = (try? c.decodeIfPresent([CarrierSaveRule].self, forKey: .carrierSaveRules)) ?? d.carrierSaveRules
        carrierStorageLimitMB = (try? c.decodeIfPresent(Double.self, forKey: .carrierStorageLimitMB)) ?? d.carrierStorageLimitMB
        eventListMode = (try? c.decodeIfPresent(EventListMode.self, forKey: .eventListMode)) ?? d.eventListMode
        detectionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .detectionEnabled)) ?? d.detectionEnabled
        detectImpulses = (try? c.decodeIfPresent(Bool.self, forKey: .detectImpulses)) ?? d.detectImpulses
        detectCarriers = (try? c.decodeIfPresent(Bool.self, forKey: .detectCarriers)) ?? d.detectCarriers
        impulseThresholdDB = (try? c.decodeIfPresent(Float.self, forKey: .impulseThresholdDB)) ?? d.impulseThresholdDB
        carrierThresholdDB = (try? c.decodeIfPresent(Float.self, forKey: .carrierThresholdDB)) ?? d.carrierThresholdDB
        carrierSeconds = (try? c.decodeIfPresent(Double.self, forKey: .carrierSeconds)) ?? d.carrierSeconds
        carrierMinimumBandwidthHz = (try? c.decodeIfPresent(Double.self, forKey: .carrierMinimumBandwidthHz))
            ?? d.carrierMinimumBandwidthHz
    }
}

/// Orders for the Events list.
public enum EventSort: String, CaseIterable, Identifiable, Sendable, Codable {
    case newest, oldest, frequency, strongest, longest, widest

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .newest: return "Newest first"
        case .oldest: return "Oldest first"
        case .frequency: return "Frequency"
        case .strongest: return "Strongest"
        case .longest: return "Longest"
        case .widest: return "Widest"
        }
    }

    /// The events in this order (ties newest first).
    public func sorted(_ events: [SpectrumEvent]) -> [SpectrumEvent] {
        let newestFirst = events.sorted { ($0.startTime, $0.id) > ($1.startTime, $1.id) }
        switch self {
        case .newest: return newestFirst
        case .oldest: return newestFirst.reversed()
        case .frequency: return newestFirst.sorted { $0.centerFrequency < $1.centerFrequency }
        case .strongest: return newestFirst.sorted { $0.peakExcessDB > $1.peakExcessDB }
        case .longest: return newestFirst.sorted { $0.duration > $1.duration }
        case .widest: return newestFirst.sorted { $0.bandwidth > $1.bandwidth }
        }
    }
}

/// What a waterfall line was made with; a change starts a new segment.
struct LineSettings: Equatable {
    var bins: Int
    var window: SpectrumWindow
    var averaging: Float
    var sampleRate: Double
    var centerFrequency: Double?
    var channel: Int
    var receiver: ReceiverSettings?

    /// Whether only the tuning changed (the centre frequency).
    func differsOnlyInTuning(from new: LineSettings) -> Bool {
        guard centerFrequency != new.centerFrequency else { return false }
        var a = self, b = new
        a.centerFrequency = nil
        b.centerFrequency = nil
        a.receiver?.centerFrequencyHz = 0
        b.receiver?.centerFrequencyHz = 0
        return a == b
    }

    /// Whether only the receiver's gain changed (IF gain, AGC or LNA state):
    /// a slider drag sends a run of these.
    func differsOnlyInGain(from new: LineSettings) -> Bool {
        guard var a = receiver, var b = new.receiver, a != b, channel == new.channel else { return false }
        a.gain = b.gain
        a.driverOptions = b.driverOptions
        var x = self, y = new
        x.receiver = a
        y.receiver = b
        return x == y
    }

    /// A short note on what changed, for the marker on the waterfall.
    func change(to new: LineSettings) -> String {
        var parts: [String] = []
        // Another tuner shown: its own frequency, gain and input are not a
        // change of this tuner's, so say which tuner and where it is.
        if channel != new.channel {
            var note = "switched to Tuner \(new.channel + 1)"
            if let center = new.centerFrequency { note += " at " + FrequencyFormatting.string(hertz: center) }
            parts.append(note)
            if sampleRate != new.sampleRate { parts.append("rate " + FrequencyFormatting.sampleRate(new.sampleRate)) }
            if bins != new.bins { parts.append("FFT \(bins) → \(new.bins)") }
            return parts.joined(separator: ", ")
        }
        if centerFrequency != new.centerFrequency, let center = new.centerFrequency {
            parts.append("retuned to " + FrequencyFormatting.string(hertz: center))
        }
        if sampleRate != new.sampleRate { parts.append("rate " + FrequencyFormatting.sampleRate(new.sampleRate)) }
        if bins != new.bins { parts.append("FFT \(bins) → \(new.bins)") }
        if window != new.window { parts.append("window") }
        if averaging != new.averaging { parts.append("averaging") }
        var receiverOld = receiver, receiverNew = new.receiver
        receiverOld?.centerFrequencyHz = 0
        receiverNew?.centerFrequencyHz = 0
        receiverOld?.sampleRate = 0
        receiverNew?.sampleRate = 0
        if receiverOld != receiverNew { parts.append("gain or input") }
        return parts.isEmpty ? "settings changed" : parts.joined(separator: ", ")
    }
}

/// An auto-save waiting for the seconds after its event to arrive.
struct PendingAutoSave: Sendable {
    var channel: Int
    var session: Int
    var samples: Range<Int>
    var sampleRate: Double
    var kind: SpectrumEventKind
    var eventStart: Double
}

extension StationController {
    // MARK: Lines in

    /// Starts a new run of sample indices (a source started or restarted).
    func beginHistorySession() {
        streamSession += 1
        lineClock = SampleClock()
        pendingCarrierSaves.removeAll()
        endCarriers()
        switchCarrierMemory()
        if let closing = displayHistory.newest {
            let line = displayHistory.appendedCount - 1
            spectrumEvents.apply(analysisState { detector, _ in
                defer { detector.reset() }
                return detector.closeAll(time: closing.time, line: line, sampleIndex: closing.sampleIndex)
            })
        } else {
            analysisState { detector, _ in detector.reset() }
        }
        // Last: the lines still being analyzed above can ask for a save too,
        // of samples the new run knows by other numbers.
        pendingAutoSaves.removeAll()
    }

    /// Stores a new waterfall line in the long history and looks for events.
    func appendHistoryLine(_ row: WaterfallRow) {
        let wanted = DisplayHistory.capacity(seconds: historySettings.depth.seconds, linesPerSecond: waterfall.rowsPerSecond)
        if displayHistory.capacity != wanted { displayHistory.resize(capacity: wanted) }
        if !hasRawSignal, bufferedSamples != nil { hasRawSignal = true }
        // Sample indices that go back mean the source started over without
        // stopping (a recording looping to its start, or moved back by
        // hand): a new run, like a restart, so nothing spans the jump.
        if let previous = displayHistory.newest, previous.session == streamSession, previous.channel == displayedChannel,
           row.sampleIndex < previous.sampleIndex {
            beginHistorySession()
        }
        let jump = arrivedPlaybackJump(at: row)
        let startsOver = jump == nil && recordingStartsOver(at: row)
        let time = lineTime(row)
        var line = HistoryLine(time: time, sampleIndex: row.sampleIndex, samplesPerLine: row.powerDB.count, channel: displayedChannel,
                               session: streamSession, centerFrequency: row.centerFrequency, sampleRate: row.sampleRate,
                               levels: DisplayHistory.quantize(row.powerDB), floorDB: coarseScale.floorDB,
                               ceilingDB: coarseScale.ceilingDB, recorded: recordedTime(ofLineAt: row.sampleIndex))
        if let detail = row.detail {
            let scale = detailScale ?? coarseScale
            line.detail = HistoryDetail(span: detail.span, levels: DisplayHistory.quantize(detail.powerDB),
                                        floorDB: scale.floorDB, ceilingDB: scale.ceilingDB)
        }
        let number = displayHistory.appendedCount
        let settings = LineSettings(bins: row.powerDB.count, window: waterfall.window, averaging: waterfall.averaging,
                                    sampleRate: row.sampleRate, centerFrequency: row.centerFrequency, channel: displayedChannel,
                                    receiver: appliedDisplayedSettings)
        if let previous = lastLineSettings, previous != settings {
            // Levels step when these change: start a new segment, and let
            // the detector start over instead of marking the step an impulse.
            historySegment += 1
            let retune = previous.differsOnlyInTuning(from: settings)
            // A tuning drag or a gain slider drag: one mark for the run.
            let run = retune || previous.differsOnlyInGain(from: settings)
            if run, let step = lastRetuneLine, let last = settingsChanges.last,
               RetuneRun.joins(line: number, previousStep: step, linesPerSecond: waterfall.rowsPerSecond) {
                // One step of a tuning drag or scroll: one mark for the
                // whole move, where it began, naming where it ended.
                settingsChangeNotes[last] = previous.change(to: settings)
            } else {
                settingsChanges.append(number)
                settingsChangeNotes[number] = previous.change(to: settings)
            }
            lastRetuneLine = run ? number : nil
            // FFT size, window, rate or gain move every bin's level (noise
            // per bin drops 3 dB per FFT doubling): Auto range jumps to the
            // new levels rather than gliding there over seconds.
            if !retune { autoRangeSnap = true }
            spectrumEvents.apply(analysisState { detector, _ in
                defer { detector.reset() }
                return detector.closeAll(time: time, line: number - 1, sampleIndex: row.sampleIndex)
            })
            traceTick = 0
        }
        lastLineSettings = settings
        if let jump { markPlaybackJump(jump, line: number) }
        if startsOver { markRecordingStart(line: number, clock: line.recorded) }
        line.segment = historySegment
        if let oldest = displayHistory.oldestNumber, let first = settingsChanges.first, first < oldest {
            settingsChanges.removeAll { $0 < oldest }
            settingsChangeNotes = settingsChangeNotes.filter { $0.key >= oldest }
            playbackJumpLines = playbackJumpLines.filter { $0 >= oldest }
        }
        if let oldest = displayHistory.oldestNumber, let first = recordingStartLines.first, first < oldest {
            recordingStartLines.removeAll { $0 < oldest }
        }
        displayHistory.append(line)
        linesSinceReset += 1
        if linesSinceReset == 1 || linesSinceReset == 60 { sideRefresh += 1 }
        keepAnchorInHistory()
        if historySettings.traceSide != .off {
            if traceRing.key == currentTraceKey { traceRing.append(line, number: number) } else { rebuildTraceRing() }
        }
        var usable: Double?
        if let profile = receiver?.profile, row.sampleRate > 0 {
            usable = min(profile.usableBandwidth(sampleRate: row.sampleRate) / row.sampleRate, 0.98)
            carrierUsableFraction = usable ?? carrierUsableFraction
        }
        // While a scan waits for the tuner to settle, the lines are not
        // worth detecting in.
        if scanning.isSettling { return }
        // What the self-test and a signal check tune across is not worth remembering, saving
        // or raising an alert for.
        if selfTest.isRunning || signalCheck.isRunning { return }
        let detect = historySettings.detectionEnabled
        let inventory = historySettings.inventoryEnabled
        guard detect || inventory else { return }
        // Detection and the inventory run on the analysis queue; what they
        // find comes back through `takeAnalysisResults`.
        let job = LineAnalysis.Line(powerDB: row.powerDB, number: number, time: time, sampleIndex: row.sampleIndex,
                                    channel: displayedChannel, centerFrequency: row.centerFrequency, sampleRate: row.sampleRate,
                                    linesPerSecond: waterfall.rowsPerSecond, usableFraction: usable, detect: detect,
                                    inventory: inventory, centerExclusion: receiverCenterZone(at: row.centerFrequency))
        lineAnalysis.submit(job) { [weak self] in
            Task { @MainActor [weak self] in self?.takeAnalysisResults() }
        }
    }

    /// When a line's samples were received (seconds since 2001-01-01): by
    /// the count of samples, not by when the line got here, which depends on
    /// how busy the Mac is. A recording's lines get the time they played.
    private func lineTime(_ row: WaterfallRow) -> Double {
        let now = Date().timeIntervalSinceReferenceDate
        if let fileSource {
            return lineClock.time(ofSample: row.sampleIndex, rate: row.sampleRate * fileSource.speed, seen: (row.sampleIndex, now))
        }
        // The receiver's driver notes about once a second which sample came
        // when.
        let anchor = capture.timeAnchor(channel: displayedChannel, near: row.sampleIndex)
        let seen = anchor.map { ($0.sampleIndex, $0.time - Date.timeIntervalBetween1970AndReferenceDate) } ?? (row.sampleIndex, now)
        return lineClock.time(ofSample: row.sampleIndex, rate: row.sampleRate, seen: seen)
    }

    /// Runs `body` on the detector and tracker after the lines sent so far,
    /// having applied what those lines found, and returns its result.
    @discardableResult
    func analysisState<R>(_ body: (inout SpectrumEventDetector, inout CarrierTracker) -> R) -> R {
        let value = lineAnalysis.withState(body)
        takeAnalysisResults()
        return value
    }

    /// Applies what the analysis found in lines since the last call: events
    /// and carriers, in line order.
    func takeAnalysisResults() {
        for result in lineAnalysis.takeResults() {
            if let slots = result.slots { carrierSlots = slots }
            if result.inventory {
                apply(result.carrierChanges, time: result.time)
                if let now = result.carriers, now != carriers { carriers = now }
            }
            guard result.detect, !result.events.isEmpty else { continue }
            spectrumEvents.apply(result.events)
            if let oldest = displayHistory.oldestNumber { spectrumEvents.prune(before: oldest) }
            if historySettings.autoSave {
                for event in result.events where historySettings.autoSaveKinds.contains(event.kind) { scheduleAutoSave(for: event) }
            }
        }
    }

    /// Waits for the analysis of the lines sent so far and applies it (for
    /// tests, and before reading events or carriers right after new lines).
    func settleLineAnalysis() {
        analysisState { _, _ in }
    }

    func historySettingsChanged(from old: HistorySettings) {
        if old.iqSeconds != historySettings.iqSeconds { capture.setRollingDuration(historySettings.iqSeconds) }
        if old.pausedLimitGB != historySettings.pausedLimitGB {
            // Another go with the new limit, from what the buffer still has.
            if pausedSignalLimit < pausedSignalBytes { releasePausedSignal() }
            pausedShortfall = nil
            pausedAnchor = nil
        }
        if old.depth != historySettings.depth {
            displayHistory.resize(capacity: DisplayHistory.capacity(seconds: historySettings.depth.seconds,
                                                                    linesPerSecond: waterfall.rowsPerSecond))
            if let anchor = historyAnchor, let oldest = displayHistory.oldestNumber, anchor < oldest { historyAnchor = oldest }
            if let most = timeSteps.first, timeScale.step > most { setTimeScale(step: most) }
        }
        if old.traceMetric != historySettings.traceMetric || old.occupancyThresholdDB != historySettings.occupancyThresholdDB
            || old.traceSide != historySettings.traceSide || old.backgroundZones != historySettings.backgroundZones
            || old.useBackgroundZones != historySettings.useBackgroundZones {
            traceTick = 0
        }
        let zones = historySettings.useBackgroundZones ? historySettings.backgroundZones : []
        let carrierSettings = historySettings.carrierSettings
        analysisState { detector, tracker in
            detector.zones = zones
            tracker.settings = carrierSettings
        }
        applyDetectionSettings(wasEnabled: old.detectionEnabled)
        if old.inventoryEnabled && !historySettings.inventoryEnabled { endCarriers() }
        scheduleSave()
    }

    /// Hands the detection settings to the detector. Switching detection
    /// off ends the open events; switching it on starts the detector fresh.
    func applyDetectionSettings(wasEnabled: Bool) {
        let s = historySettings
        let newest = displayHistory.newest
        let line = displayHistory.appendedCount - 1
        let restart = wasEnabled != s.detectionEnabled
        let closed = analysisState { detector, _ -> [SpectrumEvent] in
            detector.detectImpulses = s.detectImpulses
            detector.detectCarriers = s.detectCarriers
            detector.impulseThresholdDB = s.impulseThresholdDB
            detector.carrierThresholdDB = s.carrierThresholdDB
            detector.carrierSeconds = s.carrierSeconds
            detector.carrierMinimumBandwidthHz = s.carrierMinimumBandwidthHz
            guard restart else { return [] }
            defer { detector.reset() }
            guard let newest else { return [] }
            return detector.closeAll(time: newest.time, line: line, sampleIndex: newest.sampleIndex)
        }
        spectrumEvents.apply(closed)
    }

    // MARK: Detection menu

    /// Turns automatic event detection on or off.
    public func toggleDetection() { historySettings.detectionEnabled.toggle() }
    /// Turns one detector on or off.
    public func toggleDetector(_ kind: SpectrumEventKind) {
        switch kind {
        case .impulse, .burstySignal: historySettings.detectImpulses.toggle()
        case .newCarrier: historySettings.detectCarriers.toggle()
        }
    }
    /// Whether a detector is on (and detection as a whole).
    public func isDetecting(_ kind: SpectrumEventKind) -> Bool {
        switch kind {
        case .impulse, .burstySignal: return historySettings.detectImpulses
        case .newCarrier: return historySettings.detectCarriers
        }
    }
    public func toggleEventMarks() { historySettings.showEventMarks.toggle() }
    public func toggleHistoryTicks() { historySettings.showHistoryTicks.toggle() }

    /// Events drawn as ticks on the history bar.
    public var barEvents: [SpectrumEvent] { historySettings.showHistoryTicks ? shownEvents : [] }

    /// Called with the status refresh (five times a second).
    func refreshHistory() {
        runAutoSaves()
        runCarrierSaves()
        updatePausedSignal()
        traceTick += 1
        // The trace: twice a second while live, and whenever the view moved.
        if traceTick % 3 == 1 { updateIntensityTrace() }
        for inspector in inspectors where inspector.source == .live && !inspector.frozen {
            feedLive(inspector)
        }
    }

    // MARK: Scrolling

    /// The line at the top of the waterfall.
    public var topLineNumber: Int? { historyAnchor ?? displayHistory.newestNumber }

    /// The line at a height on the waterfall: 0 is the top, 1 the bottom.
    public func lineNumber(atFraction fraction: Double) -> Int? {
        guard let top = topEdgeLine, let newest = displayHistory.newestNumber else { return nil }
        return min(top - Int((min(max(fraction, 0), 0.9999) * Double(linesOnScreen)).rounded(.down)), newest)
    }

    /// Height on the waterfall of a line (0 top, 1 bottom; outside when off screen).
    public func fraction(ofLine number: Int) -> Double? {
        guard let top = topEdgeLine else { return nil }
        return Double(top - number) / Double(max(linesOnScreen, 1))
    }

    public var isFollowingLive: Bool { historyAnchor == nil }

    /// Time labels for a waterfall `height` points tall: each sits on the
    /// line where the clock passes a round time, so labels scroll with the
    /// lines (live or scrolled back) instead of staying put and changing.
    /// Spaced at least `minimumSpacing` points apart.
    /// A played-back recording's lines go by its own clock.
    public func timeTicks(height: Double, minimumSpacing: Double = 70) -> [TimeTicks.Tick] {
        guard height > 0, let top = topLineNumber else { return [] }
        var shown = sampledLinesOnScreen()
        // One row past the bottom, so a tick on the bottom line counts.
        if let last = shown.last, let next = displayHistory.line(number: last.number - timeScale.linesPerRow) {
            shown.append((last.number - timeScale.linesPerRow, next))
        }
        let runs = Self.clockRuns(shown)
        // One spacing for the whole view, from its longest run.
        guard let longest = runs.max(by: { $0.count < $1.count }), longest.count > 1,
              let first = longest.first, let last = longest.last else { return [] }
        // Lines per second as received (the setting is a ceiling).
        let elapsed = first.time - last.time
        let rate = elapsed > 0 ? Double(first.number - last.number) / elapsed : waterfall.rowsPerSecond
        let pointsPerLine = height / Double(max(linesOnScreen, 1))
        let interval = TimeTicks.interval(pointsPerSecond: rate * pointsPerLine, minimumSpacing: minimumSpacing)
        return runs.flatMap { TimeTicks.ticks(lines: $0, interval: interval) }.filter { $0.line <= top && $0.line > top - linesOnScreen }
    }

    // MARK: Recording annotations

    /// The open recording's annotations on the lines in view, one box per
    /// run of lines (a looping recording shows them again each time round).
    /// Their indices are into `shownAnnotations`, where crowded annotations
    /// (one per pulse, say) are joined.
    /// Cached until the view scrolls or a line arrives.
    public func annotationBoxes() -> [RecordingAnnotations.Box] {
        guard historySettings.showRecordingAnnotations, let annotations = recordingAnnotations, !annotations.isEmpty,
              let top = topLineNumber else { return [] }
        let key = [top, displayHistory.newestNumber ?? -1, linesOnScreen, streamSession]
        if let cache = annotationBoxCache, cache.key == key { return cache.boxes }
        // By row, so hours of lines cost no more than seconds: a row stands
        // for the samples from its oldest line to its newest.
        let scale = timeScale
        var lines: [(number: Int, samples: Range<Int>)] = []
        for (number, line) in sampledLinesOnScreen() {
            guard line.session == streamSession, line.samplesPerLine > 0 else { continue }
            var start = line.sampleIndex - line.samplesPerLine
            if scale.linesPerRow > 1, let oldest = displayHistory.line(number: scale.lines(inRow: scale.row(ofLine: number)).lowerBound),
               oldest.session == line.session {
                start = min(start, oldest.sampleIndex - oldest.samplesPerLine)
            }
            lines.append((scale.linesPerRow > 1 ? scale.row(ofLine: number) : number,
                          annotations.fileRange(max(start, 0) ..< line.sampleIndex)))
        }
        // Six rows: close enough that separate boxes would run together.
        let gap = Int(6 * Double(scale.linesPerRow) * (displayHistory.newest?.sampleRate ?? 0) / max(waterfall.rowsPerSecond, 1))
        if joinedAnnotations?.gap != gap { joinedAnnotations = (gap, annotations.joined(gap: gap)) }
        var boxes = joinedAnnotations?.annotations.boxes(lines: lines) ?? []
        if scale.linesPerRow > 1 {
            for i in boxes.indices {
                boxes[i].topLine = scale.lines(inRow: boxes[i].topLine).upperBound
                boxes[i].bottomLine = scale.lines(inRow: boxes[i].bottomLine).lowerBound
            }
        }
        annotationBoxCache = (key, boxes)
        return boxes
    }

    /// The annotations `annotationBoxes` draws from.
    public var shownAnnotations: RecordingAnnotations? { joinedAnnotations?.annotations }

    /// Seconds of raw IQ the buffer actually holds at the current rate (the
    /// memory limit can shorten the chosen duration).
    public var iqReach: Double { capture.bufferReach(sampleRate: captureRate) }

    /// Sample indices of the displayed channel held in the raw IQ buffer.
    public var bufferedSamples: Range<Int>? { capture.sampleRange(channel: displayedChannel) }

    /// Oldest line in the whole history whose raw signal is still in the
    /// IQ buffer (lines with IQ are always the newest run), or nil if none.
    public func oldestLineWithIQ() -> Int? {
        guard let oldest = displayHistory.oldestNumber, let newest = displayHistory.newestNumber,
              let range = bufferedSamples ?? (fileSource == nil ? nil : 0 ..< 0) else { return nil }
        func hasIQ(_ number: Int) -> Bool {
            guard let line = displayHistory.line(number: number) else { return false }
            if isOfOpenRecording(line) { return true }
            // (A paused recording can have been moved past what is held.)
            let first = line.sampleIndex - line.samplesPerLine
            return line.session == streamSession && first >= range.lowerBound && first < range.upperBound
        }
        guard hasIQ(newest) else { return nil }
        var low = oldest, high = newest
        while low < high {
            let mid = (low + high) / 2
            if hasIQ(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// Newest line on screen whose raw signal is gone; lines above it still
    /// have IQ. Nil when every line on screen has it.
    public func firstLineWithoutIQ() -> Int? {
        guard let top = topLineNumber, let oldest = displayHistory.oldestNumber else { return nil }
        var ranges: [Int: [Range<Int>]] = [:]
        /// What there is of a stream: in the buffer, and kept for the paused view.
        func available(_ session: Int) -> [Range<Int>] {
            if let known = ranges[session] { return known }
            let buffered = session == streamSession ? [bufferedSamples].compactMap { $0 } : []
            let found = buffered + pausedRanges(session: session, channel: displayedChannel)
            ranges[session] = found
            return found
        }
        var number = top
        let bottom = max(top - linesOnScreen, oldest)
        while number >= bottom {
            guard let line = displayHistory.line(number: number) else { return number }
            if isOfOpenRecording(line) {
                number -= timeScale.linesPerRow
                continue
            }
            let first = line.sampleIndex - line.samplesPerLine
            // (The newest line can be a little ahead of the buffer's range.)
            if !available(line.session).contains(where: { $0.lowerBound <= first && first < $0.upperBound }) { return number }
            number -= timeScale.linesPerRow
        }
        return nil
    }

    /// Moves the view `lines` back in time (negative: forward). Reaching the
    /// newest line goes back to live.
    public func scrollHistory(byLines lines: Int) {
        guard let newest = displayHistory.newestNumber, let oldest = displayHistory.oldestNumber else { return }
        let lowest = min(oldest + linesOnScreen - 1, newest)
        let target = (historyAnchor ?? newest) - lines
        if target >= newest {
            historyAnchor = nil
            releasePausedSignal()
        } else {
            historyAnchor = max(target, lowest)
        }
        traceTick = 0
    }

    /// A scrolled-back view whose lines have aged out of the history moves
    /// forward with the oldest lines, instead of showing nothing.
    func keepAnchorInHistory() {
        guard let anchor = historyAnchor, let oldest = displayHistory.oldestNumber,
              let newest = displayHistory.newestNumber else { return }
        // Only once lines are being dropped from the full history; a short
        // history simply shows what there is.
        guard displayHistory.count >= displayHistory.capacity, anchor - linesOnScreen + 1 < oldest else { return }
        historyAnchor = min(oldest + linesOnScreen - 1, newest)
    }

    /// Puts line `number` at the top of the view (or the newest, live).
    public func showHistory(topLine number: Int) {
        guard let newest = displayHistory.newestNumber else { return }
        historyAnchor = nil
        scrollHistory(byLines: newest - number)
    }

    public func goLive() {
        historyAnchor = nil
        releasePausedSignal()
        selectionHold = nil
        traceTick = 0
    }

    /// Time a line was received (seconds since 2001-01-01).
    public func time(ofLine number: Int) -> Double? { displayHistory.line(number: number)?.time }

    // MARK: Events

    /// Events of the kinds shown, oldest first.
    public var shownEvents: [SpectrumEvent] {
        let kinds = historySettings.allShownKinds
        return spectrumEvents.events.filter { kinds.contains($0.kind) }
    }

    /// Empties the Events list and takes its marks off the waterfall. Only
    /// the list: recordings and saved files stay. Kinds not shown stay too.
    public func clearEvents() {
        let ids = Set(shownEvents.map(\.id))
        guard !ids.isEmpty else { return }
        undoable("Clear Events") {
            spectrumEvents.clear(ids)
            displayUndo.openEvents.formUnion(ids)
        }
        if let id = selectedEventID, ids.contains(id) { selectedEventID = nil }
    }

    /// Scrolls to an event (a third of the way down the view) and selects it.
    /// The event, with a small margin, also becomes the selected region.
    public func show(_ event: SpectrumEvent) {
        selectedEventID = event.id
        flashEventID = event.id
        let id = event.id
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            if self?.flashEventID == id { self?.flashEventID = nil }
        }
        showHistory(topLine: event.lastLine + linesOnScreen / 3)
        let margin = max(2, Int(waterfall.rowsPerSecond / 4))
        let before = activeSelectionID
        selectRegion(fromLine: event.firstLine - margin, toLine: event.lastLine + margin,
                     frequencies: event.frequency.lowerBound, event.frequency.upperBound)
        if let box = activeSelectionID, box != before { eventBoxes[box] = event.id }
    }

    /// Steps to the next (older when `forward` is false) event of the kinds shown.
    public func stepEvent(forward: Bool) {
        if let event = spectrumEvents.step(from: selectedEventID, forward: forward, kinds: historySettings.allShownKinds) {
            show(event)
        }
    }

    /// How a kind of event repeats, over the events still in the history.
    public func repetition(of kind: SpectrumEventKind) -> RepetitionSummary? {
        RepetitionSummary(spectrumEvents.events.filter { $0.kind == kind && !$0.isOpen })
    }

    /// Whether an event's raw signal is still in memory.
    public func iqState(of event: SpectrumEvent) -> IQCoverage.State {
        guard let line = displayHistory.line(number: event.lastLine) else { return .displayOnly }
        if isOfOpenRecording(line) { return .full }
        let buffered = line.session == streamSession ? capture.sampleRange(channel: event.channel) : nil
        if let buffered, buffered.lowerBound <= event.firstSample { return .full }
        let paused = pausedRanges(session: line.session, channel: event.channel)
        if paused.contains(where: { $0.lowerBound <= event.firstSample && $0.upperBound >= event.lastSample }) { return .full }
        return buffered.map { $0.lowerBound < event.lastSample } == true
            || paused.contains { $0.lowerBound < event.lastSample && $0.upperBound > event.firstSample } ? .partial : .displayOnly
    }

    // MARK: Regions

    /// Selects the box between two lines and two frequencies. The analysis
    /// band stays as it is.
    public func selectRegion(fromLine a: Int, toLine b: Int, frequencies f0: Double, _ f1: Double) {
        guard let region = region(fromLine: a, toLine: b, frequencies: f0, f1) else { return }
        holdViewForSelection()
        addSelection(region)
    }

    /// The region a box between two lines and two frequencies covers, cut to
    /// the lines still held and, on a saved box played back, to the band it
    /// was cut to. Nil if nothing is left. Also measures a box while it is
    /// being drawn.
    public func region(fromLine a: Int, toLine b: Int, frequencies f0: Double, _ f1: Double) -> WaterfallRegion? {
        let low = min(a, b), high = max(a, b)
        let oldest = displayHistory.oldestNumber ?? low
        let newest = displayHistory.newestNumber ?? high
        // Off the ends of the capture is left to the extraction.
        guard let kept = f0 == f1 ? f0 ... f1 : Self.clamp(f0, f1, to: savedBand(ofLine: min(high, newest))) else { return nil }
        return WaterfallRegion.between(max(low, oldest), min(high, newest), frequencies: kept.lowerBound, kept.upperBound,
                                       in: displayHistory, linesPerSecond: waterfall.rowsPerSecond)
    }

    /// A live view stops scrolling, so a box being drawn or used stays on
    /// screen; the Live button resumes. A view already scrolled back stays
    /// where it is.
    public func holdViewForSelection() {
        guard isFollowingLive, let newest = displayHistory.newestNumber else { return }
        historyAnchor = newest
        selectionHold = newest
        traceTick = 0
    }

    /// When a sample was received by the recording being played, by the
    /// recording's own clock (seconds since 2001-01-01). Nil for a receiver,
    /// and for a recording that doesn't say when it was made.
    nonisolated static func recordedTime(ofSample index: Int, anchor: TimeAnchor?, length: Int?) -> Double? {
        guard let anchor, anchor.source == .recording else { return nil }
        return DecoderController.recordedTime(ofSample: index, anchor: anchor, length: length) - Date.timeIntervalBetween1970AndReferenceDate
    }

    /// When a source sample was received: by the recording's own clock, or
    /// for a receiver from the newest line.
    func timeOfSample(_ index: Int) -> Double {
        if let recorded = Self.recordedTime(ofSample: index, anchor: capture.timeAnchor(channel: displayedChannel, near: index),
                                            length: fileSource?.recording.sampleCount) { return recorded }
        guard let newest = displayHistory.newest, newest.sampleRate > 0 else { return Date().timeIntervalSinceReferenceDate }
        return newest.time - Double(newest.sampleIndex - index) / newest.sampleRate
    }

    /// Samples from the buffer, copied off the main thread (a slice of a
    /// few seconds at a high rate is tens of megabytes).
    func sliceOffMain(channel: Int, range: Range<Int>) async -> RollingIQBuffer.Slice? {
        let capture = self.capture
        return await Task.detached(priority: .userInitiated) { capture.slice(channel: channel, range: range) }.value
    }

    /// Cuts a region's raw signal out of its box's copy or the buffer (off
    /// the main thread).
    public func extract(_ region: WaterfallRegion) async -> ExtractedRegion? {
        guard let signal = await rawSignal(of: region) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> ExtractedRegion? in
            let rate = signal.slice.sampleRate
            var extracted = ExtractedRegion(region: region, slice: signal.slice, savedBand: signal.savedBand) { index in
                signal.startTime + Double(index - signal.slice.startIndex) / rate
            }
            extracted?.reception = signal.reception
            return extracted
        }.value
    }

    /// Saves the selected region's raw signal as SigMF.
    public func saveSelection() async {
        guard let selection else { return }
        guard let extracted = await extract(selection) else {
            errorMessage = "Only display data exists for this region: the raw signal is no longer in memory."
            return
        }
        save(extracted)
    }

    /// Writes an extracted region to the recordings folder. Signal that was
    /// saved before isn't written again: its file is returned.
    @discardableResult
    public func save(_ extracted: ExtractedRegion) -> URL? {
        checkSavedSignals()
        if let file = savedFile(of: extracted.region) { return file }
        do {
            let url = try newRecordingURL(prefix: "region", centerFrequency: extracted.knownCenter, date: extracted.startDate)
            try extracted.save(baseURL: url, context: savingContext(extracted))
            lastRecording = url
            savedSignals.note(extracted, in: url)
            noteSessionRecording(url)
            offerSaveFolder(for: url)
            return url
        } catch {
            errorMessage = "Could not save the region: \(error.localizedDescription)"
            return nil
        }
    }

    /// The recording context for regions: the receiver's when there is one,
    /// otherwise (a recording playing) a conservative unknown receiver.
    func regionContext(sampleRate: Double) -> RecordingContext {
        var context: RecordingContext
        if let receiver, let settings = displayedSettings {
            context = RecordingContext(receiver: calibratedProfile(receiver.profile), settings: settings, antenna: activeAntenna,
                                       chain: activeChain, levelCalibration: activeLevelCalibration)
        } else {
            let settings = ReceiverSettings(sampleRate: sampleRate, centerFrequencyHz: captureCenter ?? 0)
            context = RecordingContext(receiver: .conservativeDefault(sampleRate: sampleRate), settings: settings)
        }
        context.policy = privacyPolicy
        return context
    }

    // MARK: Auto-save

    func scheduleAutoSave(for event: SpectrumEvent) {
        guard event.sampleRate > 0 else { return }
        let before = Int(historySettings.autoSaveBefore * event.sampleRate)
        let after = Int(historySettings.autoSaveAfter * event.sampleRate)
        let wanted = (event.firstSample - before) ..< (event.lastSample + after)
        // Join an auto-save that overlaps (a long or repeated event).
        if let i = pendingAutoSaves.firstIndex(where: { $0.channel == event.channel && $0.samples.overlaps(wanted) }) {
            let joined = min(pendingAutoSaves[i].samples.lowerBound, wanted.lowerBound)
                ..< max(pendingAutoSaves[i].samples.upperBound, wanted.upperBound)
            pendingAutoSaves[i].samples = joined
            return
        }
        guard event.isOpen else { return }
        pendingAutoSaves.append(PendingAutoSave(channel: event.channel, session: streamSession, samples: wanted,
                                                sampleRate: event.sampleRate, kind: event.kind, eventStart: event.startTime))
    }

    func runAutoSaves() {
        guard !pendingAutoSaves.isEmpty else { return }
        let now = Date().timeIntervalSinceReferenceDate
        autoSaveTimes.removeAll { now - $0 > 3_600 }
        var waiting: [PendingAutoSave] = []
        for pending in pendingAutoSaves {
            guard pending.session == streamSession, let range = capture.sampleRange(channel: pending.channel) else { continue }
            guard range.upperBound >= pending.samples.upperBound else {
                waiting.append(pending)
                continue
            }
            guard autoSaveTimes.count < HistorySettings.maximumAutoSavesPerHour else { continue }
            autoSaveTimes.append(now)
            let url: URL
            do {
                url = try newRecordingURL(prefix: "event-\(pending.kind == .impulse ? "impulse" : "carrier")")
            } catch {
                errorMessage = "Auto-save failed: \(error.localizedDescription)"
                continue
            }
            let context = regionContext(sampleRate: pending.sampleRate)
            let reference = displayHistory.newest
            let newestTime = reference?.time ?? Date().timeIntervalSinceReferenceDate
            let newestIndex = reference?.sampleIndex
            let capture = self.capture
            let length = fileSource?.recording.sampleCount
            // The copy out of the buffer and the disk write happen off the
            // main thread; only the outcome comes back.
            Task { [weak self] in
                let outcome = await Task.detached(priority: .utility) { () -> Result<Bool, Error> in
                    guard let slice = capture.slice(channel: pending.channel, range: pending.samples) else { return .success(false) }
                    do {
                        var context = context
                        context.settings.sampleRate = slice.sampleRate
                        if let center = slice.centerFrequency { context.settings.centerFrequencyHz = center }
                        let anchor = capture.timeAnchor(channel: pending.channel, near: slice.startIndex)
                        let start = Self.recordedTime(ofSample: slice.startIndex, anchor: anchor, length: length)
                            ?? newestTime - Double((newestIndex ?? slice.startIndex) - slice.startIndex) / slice.sampleRate
                        let recorder = try IQRecorder(baseURL: url, context: context, channel: pending.channel,
                                                      startDate: Date(timeIntervalSinceReferenceDate: start),
                                                      description: "Auto-saved around a \(pending.kind.name.lowercased())")
                        try recorder.append(IQBlock(samples: slice.samples, sampleRate: slice.sampleRate,
                                                    centerFrequency: slice.centerFrequency, startIndex: slice.startIndex,
                                                    channel: pending.channel))
                        try recorder.finish()
                        return .success(true)
                    } catch {
                        return .failure(error)
                    }
                }.value
                guard let self else { return }
                switch outcome {
                case .success(true):
                    self.lastAutoSave = url
                    self.autoSaveCount += 1
                case .success(false):
                    break
                case .failure(let block as PrivacyBlock):
                    // Not an error to interrupt anyone with: note it and carry on.
                    self.log("Event not auto-saved. \(block.localizedDescription)")
                case .failure(let error):
                    self.errorMessage = "Auto-save failed: \(error.localizedDescription)"
                }
            }
        }
        pendingAutoSaves = waiting
    }

    // MARK: Intensity trace

    /// The band the trace summarises: the analysis band when one is set,
    /// else the active box's, otherwise what is on screen.
    public var traceBand: ClosedRange<Double> { chosenBand ?? viewport.visible }

    /// What the per-line trace is computed for now.
    var currentTraceKey: TraceRing.Key {
        TraceRing.Key(bands: traceBands, metric: historySettings.traceMetric,
                      occupancyThresholdDB: historySettings.occupancyThresholdDB)
    }

    /// Recomputes the per-line trace for the lines on screen (after a change
    /// of metric, band or zones, or scrolling to lines it does not hold).
    func rebuildTraceRing() {
        guard topLineNumber != nil else { return }
        let lines = Array(sampledLinesOnScreen().reversed())
        traceRing.rebuild(key: currentTraceKey, lines: lines, capacity: displayHistory.capacity)
    }

    func updateIntensityTrace() {
        if historySettings.traceSide != .off, let top = sampledLinesOnScreen().first?.number,
           traceRing.key != currentTraceKey || (traceRing.value(line: top) == nil && displayHistory.line(number: top) != nil) {
            rebuildTraceRing()
        }
        guard historySettings.traceSide != .off, traceTask == nil, topLineNumber != nil else { return }
        let lines = sampledLinesOnScreen().map(\.line)
        let bands = traceBands
        let metric = historySettings.traceMetric
        let threshold = historySettings.occupancyThresholdDB
        traceTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (IntensityTrace, PeriodicityEstimate?) in
                let trace = IntensityTrace(lines: lines, bands: bands, metric: metric, occupancyThresholdDB: threshold)
                var interval = 0.0
                if lines.count > 1, let first = lines.first, let last = lines.last {
                    // By samples in a recording: lines drawn while it is
                    // moved all come at once.
                    let bySamples = first.recorded != nil && first.session == last.session && first.sampleRate > 0
                    let seconds = bySamples ? Double(first.sampleIndex - last.sampleIndex) / first.sampleRate : first.time - last.time
                    interval = seconds / Double(lines.count - 1)
                }
                let oldestFirst = Array(trace.firstSegment.reversed())
                return (trace, PeriodicityEstimate(values: oldestFirst, interval: interval))
            }.value
            guard let self else { return }
            self.intensityTrace = result.0
            self.periodicity = result.1
            self.traceTask = nil
        }
    }

    // MARK: Inspectors

    /// Opens an inspector on a region (from the buffer) and returns its id.
    @discardableResult
    public func openInspector(for region: WaterfallRegion, tab: InspectorTab = .signal, with extracted: ExtractedRegion? = nil, scale: Double? = nil) -> Int {
        let inspector = InspectorController(id: nextInspectorID, station: self, region: region, scale: scale)
        inspector.tab = tab
        if let owner = selections.first(where: { $0.region == region }) {
            inspector.selectionID = owner.id
        }
        nextInspectorID += 1
        inspectors.append(inspector)
        Task {
            if let extracted { await inspector.load(extracted) } else { await inspector.loadRegion() }
            if tab == .bits || tab == .traces { await inspector.analyzeFrames() }
        }
        return inspector.id
    }

    /// Opens a live inspector on the trace's band and returns its id.
    @discardableResult
    public func openLiveInspector() -> Int {
        let inspector = InspectorController(id: nextInspectorID, station: self, band: traceBand)
        nextInspectorID += 1
        inspectors.append(inspector)
        return inspector.id
    }

    public func inspector(id: Int) -> InspectorController? { inspectors.first { $0.id == id } }

    public func closeInspector(id: Int) {
        inspectors.removeAll { $0.id == id }
    }

    /// Feeds a live inspector the newest samples of its band.
    func feedLive(_ inspector: InspectorController) {
        guard !inspector.isWorking, let range = capture.sampleRange(channel: displayedChannel),
              let newest = displayHistory.newest, newest.sampleRate > 0 else { return }
        if inspector.followsAnalysisBand { inspector.setBand(traceBand) }
        let rate = newest.sampleRate
        let margin = 4_096
        var start = inspector.liveEnd ?? (range.upperBound - Int(0.5 * rate))
        if range.upperBound - start > Int(2 * rate) { start = range.upperBound - Int(0.5 * rate) }
        let from = max(start - margin, range.lowerBound)
        guard range.upperBound - from > 3 * margin else { return }
        let capture = self.capture, channel = displayedChannel
        inspector.liveEnd = range.upperBound - margin
        inspector.process(liveSlice: { capture.slice(channel: channel, range: from ..< range.upperBound) },
                          keepFrom: start, keepTo: range.upperBound - margin)
    }
}
#endif
