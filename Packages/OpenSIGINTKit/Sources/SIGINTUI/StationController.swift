// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Like PlaybackController, this needs only Observation, so it builds and is
// tested on Linux; the SwiftUI and Metal views are Apple-only.
#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTDisplay
import SIGINTHackRF
import SIGINTMeasure
import SIGINTOperations
import SIGINTProfiles
import SIGINTScan
import SIGINTSDRplay
import SIGINTSources
import SIGINTStation

extension WaterfallSettings {
    /// The part of the settings that shapes the lines the engine makes.
    var lineConfig: SpectrumLineMaker.Config {
        SpectrumLineMaker.Config(fftSize: fftSize, window: window, averaging: averaging, rowsPerSecond: rowsPerSecond)
    }
}

/// How the waterfall and spectrum are computed and shown (F-03).
public struct WaterfallSettings: Equatable, Sendable, Codable {
    public var fftSize = 4_096
    public var window: SpectrumWindow = .blackmanHarris
    /// Exponential averaging factor in (0, 1]; 1 is off.
    public var averaging: Float = 0.5
    /// Waterfall lines per second.
    public var rowsPerSecond = 30.0
    public var colorMap: ColorMap = .classic
    /// Where the middle color falls (`WaterfallColors.midtones`).
    public var midtones = WaterfallColors.evenMidtones
    /// Fit the dB range to the noise and the strongest signal continuously.
    public var autoScale = true
    public var scale = DisplayScale.default
    public var showPeakHold = false
    /// After a retune, older waterfall lines move sideways to stay under
    /// their own frequencies (on, the default). Off is the classic
    /// screen-fixed waterfall of hardware radios: older lines stay where
    /// they were drawn, so the frequency scale only fits lines since the
    /// last retune.
    public var historyFollowsTuning = true
    /// ⌥-click puts a marker on the strongest signal within a few points
    /// (Snap Markers to Peaks).
    public var snapMarkersToPeaks = true
    /// Draws the measurement bar between the readout's two markers (kept
    /// bars are drawn either way).
    public var showMarkerBar = true
    /// While zoomed in, analyze the part on screen with finer bins.
    public var zoomDetail = true
    /// The band plan bars between the spectrum and the waterfall: the band's
    /// name, the modes to expect, and single channels.
    public var showBandNames = true
    public var showExpectedModes = true
    public var showChannels = true
    /// The user's own band plan entries, on a bar of their own.
    public var showMine = true
    /// The Memory bar: saved memories where they lie.
    public var showMemories = true
    /// Violet marks where the running decoders read.
    public var showDecoderMarks = true
    /// The bars' and the Band Plan window's color scheme.
    public var bandPlanColors = BandPlanColors.clear

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case fftSize, window, averaging, rowsPerSecond, colorMap, midtones, autoScale, scale, showPeakHold, historyFollowsTuning
        case snapMarkersToPeaks, showMarkerBar, zoomDetail, showBandNames, showExpectedModes, showChannels, showMine, showMemories, showDecoderMarks
        case bandPlanColors
    }

    // Every field is optional in the file, so settings saved by an older
    // or newer build still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WaterfallSettings()
        fftSize = (try? c.decodeIfPresent(Int.self, forKey: .fftSize)) ?? d.fftSize
        window = (try? c.decodeIfPresent(SpectrumWindow.self, forKey: .window)) ?? d.window
        averaging = (try? c.decodeIfPresent(Float.self, forKey: .averaging)) ?? d.averaging
        rowsPerSecond = (try? c.decodeIfPresent(Double.self, forKey: .rowsPerSecond)) ?? d.rowsPerSecond
        colorMap = (try? c.decodeIfPresent(ColorMap.self, forKey: .colorMap)) ?? d.colorMap
        midtones = WaterfallColors.clamped((try? c.decodeIfPresent(Double.self, forKey: .midtones)) ?? d.midtones)
        autoScale = (try? c.decodeIfPresent(Bool.self, forKey: .autoScale)) ?? d.autoScale
        scale = (try? c.decodeIfPresent(DisplayScale.self, forKey: .scale)) ?? d.scale
        showPeakHold = (try? c.decodeIfPresent(Bool.self, forKey: .showPeakHold)) ?? d.showPeakHold
        historyFollowsTuning = (try? c.decodeIfPresent(Bool.self, forKey: .historyFollowsTuning)) ?? d.historyFollowsTuning
        snapMarkersToPeaks = (try? c.decodeIfPresent(Bool.self, forKey: .snapMarkersToPeaks)) ?? d.snapMarkersToPeaks
        showMarkerBar = (try? c.decodeIfPresent(Bool.self, forKey: .showMarkerBar)) ?? d.showMarkerBar
        zoomDetail = (try? c.decodeIfPresent(Bool.self, forKey: .zoomDetail)) ?? d.zoomDetail
        showBandNames = (try? c.decodeIfPresent(Bool.self, forKey: .showBandNames)) ?? d.showBandNames
        showExpectedModes = (try? c.decodeIfPresent(Bool.self, forKey: .showExpectedModes)) ?? d.showExpectedModes
        showChannels = (try? c.decodeIfPresent(Bool.self, forKey: .showChannels)) ?? d.showChannels
        showMine = (try? c.decodeIfPresent(Bool.self, forKey: .showMine)) ?? d.showMine
        showMemories = (try? c.decodeIfPresent(Bool.self, forKey: .showMemories)) ?? d.showMemories
        showDecoderMarks = (try? c.decodeIfPresent(Bool.self, forKey: .showDecoderMarks)) ?? d.showDecoderMarks
        bandPlanColors = (try? c.decodeIfPresent(BandPlanColors.self, forKey: .bandPlanColors)) ?? d.bandPlanColors
    }

    /// How levels become colors.
    public var colors: WaterfallColors { WaterfallColors(colorMap, midtones: midtones) }
}

/// Where demodulated audio goes.
public enum AudioOutput: String, CaseIterable, Identifiable, Sendable, Codable {
    /// The system's default output device.
    case speakers
    /// Nothing is played; use Record Audio to keep it in a WAV file.
    case fileOnly

    public var id: String { rawValue }
    public var name: String { self == .speakers ? "Speakers" : "File only" }
}

/// The listening controls (the sidebar's Listen section).
public struct AudioSettings: Equatable, Sendable, Codable {
    public var enabled = false
    public var demod = DemodSettings(mode: .am)
    /// A digital mode in place of `demod.mode`, or nil. Set it with
    /// `StationController.setListenMode`.
    public var digital: DigitalMode?
    /// The last filter width used in each mode.
    public var bandwidths: [DemodMode: Double] = [:]
    /// 0 to 1.
    public var volume: Float = 0.5
    public var muted = false
    public var output: AudioOutput = .speakers
    /// Silences clicks this far above the average power, dB; nil is off.
    public var blankerDB: Double?
    /// Optional, so that settings saved before it existed still open.
    private var notch: Bool?
    /// Takes steady whistles out of the sound.
    public var automaticNotch: Bool {
        get { notch ?? false }
        set { notch = newValue ? true : nil }
    }
    /// Optional for the same reason.
    private var placed: PlacedNotchUse?
    /// How the notches the user placed are used.
    public var placedNotches: PlacedNotchUse {
        get { placed ?? PlacedNotchUse() }
        set { placed = newValue == PlacedNotchUse() ? nil : newValue }
    }
    /// Both rest in a digital mode: its decoder has the signal to itself, as
    /// it was received, and their controls are not shown.
    var blankerInUse: Double? { digital == nil ? blankerDB : nil }
    var notchInUse: Bool { digital == nil && automaticNotch }

    public init() {}

    /// Speaker gain for the volume slider: squared, so the slider feels even.
    public var speakerGain: Float { muted || output == .fileOnly ? 0 : volume * volume }
}

/// The live station screen's state: one signal source (a receiver or a
/// recording), its waterfall and spectrum, the analysis band, the antenna
/// in use and recording.
///
/// UI state lives on the main actor; FFTs and recording run on a
/// background task.
@MainActor
@Observable
public final class StationController {
    // MARK: Sources

    public private(set) var catalog: [ReceiverCatalog.Entry] = []
    public private(set) var receiver: (any ReceiverSource)?
    public private(set) var fileSource: FileSource?
    /// A raw IQ file waiting for the user to confirm its sample rate,
    /// frequency and format (see `RawImportSheet`).
    public var pendingRawImport: RawImportDraft?
    /// The open recording's SigMF annotations, drawn as boxes on the waterfall.
    public private(set) var recordingAnnotations: RecordingAnnotations?
    /// The band the open recording was cut to, when it is a saved box: beyond
    /// it there is only what the cutting filter left.
    public internal(set) var savedBand: ClosedRange<Double>? { didSet { noteSavedBand() } }
    /// The waterfall lines from saved boxes, oldest first.
    var savedBandRuns: [SavedBandRun] = []
    @ObservationIgnored var annotationBoxCache: (key: [Int], boxes: [RecordingAnnotations.Box])?
    /// `recordingAnnotations` with the crowded ones joined, for a line gap.
    @ObservationIgnored var joinedAnnotations: (gap: Int, annotations: RecordingAnnotations)?
    public private(set) var sourceName: String?
    /// Blocked bands and modes for decoders (the bits workspace included),
    /// recording and listening (N-12).
    public var privacyPolicy: PrivacyPolicy = .usDefault {
        didSet { updateSound() }
    }
    public internal(set) var errorMessage: String?
    /// Why the last recording was refused or stopped by itself: shown by the
    /// Record button until a recording starts or it is dismissed.
    public private(set) var recordingProblem: RecordingProblem?
    /// A receiver failure the user has read and closed. The receiver keeps
    /// reporting it, so it is remembered here rather than shown again.
    @ObservationIgnored private var dismissedMessage: String?

    public struct RecordingProblem: Equatable, Sendable {
        public var message: String
        /// A running recording ended. Unlike a refusal to start, this stays
        /// true after a retune, so it is not cleared by one.
        public var endedRecording: Bool
    }

    /// What the message bar under the status bar shows, newest concern first.
    public var messages: [String] {
        let recording = recordingProblem?.message
        return [recording, errorMessage == recording ? nil : errorMessage, memories.problem].compactMap { $0 }
    }

    public func dismissMessages() {
        dismissedMessage = errorMessage
        errorMessage = nil
        recordingProblem = nil
        memories.dismissProblem()
    }
    /// What macOS allowed at the last notification post (Monitoring window).
    public internal(set) var notificationPermission: NotificationPermission = .notAsked

    /// Settings being edited; `applyReceiverSettings()` sends them to the
    /// receiver. One entry per channel.
    public var channelSettings: [ReceiverSettings] = [] {
        didSet { if receiver != nil { scheduleSave() } }
    }
    /// Which channel the waterfall shows in dual-tuner mode.
    public var displayedChannel = 0 {
        didSet {
            scheduleSave()
            channelBox.value = displayedChannel
            if displayedChannel != oldValue {
                resetDisplay()
                refreshAntennas()
                moveListeningToTuner(from: oldValue, to: displayedChannel)
            }
            updateSound()
        }
    }

    // MARK: Display

    /// The display's settings without the level range, for menus. Auto
    /// range moves `waterfall.scale` many times a second, and a menu that
    /// reads `waterfall` is rebuilt every time: an open menu then loses its
    /// highlight and can't be clicked.
    public private(set) var displayChoices = WaterfallSettings()
    public var waterfall = WaterfallSettings() {
        didSet {
            settingsBox.value = waterfall
            if waterfall.zoomDetail != oldValue.zoomDetail { requestDetail() }
            if !waterfall.autoScale { lineRange = AutoRange() }
            // Auto range moves the scale many times a second; save only real choices.
            var old = oldValue, new = waterfall
            old.scale = .default
            new.scale = .default
            if new != displayChoices { displayChoices = new }
            // Every stored line is placed again.
            if new.historyFollowsTuning != old.historyFollowsTuning { displayGeneration += 1 }
            if old != new || (!waterfall.autoScale && waterfall.scale != oldValue.scale) {
                if !restoring { noteChange("Display: \(Self.describe(waterfall))") }
                scheduleSave()
            }
        }
    }
    /// The color key of the band plan bars is open over the waterfall.
    public var showBandColorKey = false
    public private(set) var history: WaterfallHistory
    /// The latest averaged spectrum in dBFS, lowest frequency first.
    public private(set) var spectrum: [Float] = []
    /// Counts the lines taken, for the waterfall to see that there is a new
    /// one: the histories are not observed, and a line can have the same
    /// levels as the last (a silent recording).
    private(set) var linesShown = 0
    public private(set) var peakHold = PeakHold()
    /// The zoomed-in part of the latest line at finer resolution, while the
    /// display is zoomed in far enough to need it.
    public private(set) var spectrumDetail: WaterfallDetail?
    /// Peak hold over `spectrumDetail`; starts again when its bins change.
    public private(set) var detailPeakHold = PeakHold()
    /// Auto range for the lines' own levels. While the fine part is shown,
    /// `waterfall.scale` fits that instead, whose noise reads lower. Nil
    /// with Auto range off: one scale for both.
    @ObservationIgnored private var lineRange = AutoRange()
    private var lineScale: DisplayScale? { lineRange.scale }
    private var secondsPerLine: Double { 1 / max(waterfall.rowsPerSecond, 1) }
    /// Auto range for the fine part, nil when there is none.
    @ObservationIgnored private var detailRange = AutoRange()
    var detailScale: DisplayScale? { detailRange.scale }
    public var viewport = FrequencyViewport(centerFrequency: 0, sampleRate: 1) {
        didSet { if viewport != oldValue { requestDetail() } }
    }
    /// What part of the capture the processing task should analyze finely.
    @ObservationIgnored private let detailBox = LockedBox<ClosedRange<Double>?>(nil)
    /// Earlier zoom levels, newest last, for "Zoom Back".
    public internal(set) var zoomHistory: [ZoomStep] = []
    @ObservationIgnored var lastZoomRecord = Date.distantPast
    /// The capture the display is showing: center (nil if unknown) and rate.
    public private(set) var captureCenter: Double?
    public private(set) var captureRate: Double = 0
    /// Bumped whenever the history is cleared, so renderers start over.
    public private(set) var displayGeneration = 0
    /// Bumped on a stream's first lines, so the strips beside the waterfall
    /// (intensity trace, history bar) lay out and draw again: when a stream
    /// starts while the window is still opening they could stay blank until
    /// the window was resized.
    public internal(set) var sideRefresh = 0
    /// Lines shown since the display was last cleared.
    @ObservationIgnored var linesSinceReset = 0

    // MARK: Analysis band (A-01, A-02)

    public var analysisBand = AnalysisBand.auto {
        didSet {
            guard analysisBand != oldValue else { return }
            analysisBandSetAt = Date()
            if !restoring { noteChange("Analysis band: \(Self.describe(analysisBand))") }
            scheduleSave()
        }
    }

    // MARK: Antennas (AN-01 to AN-03)

    public private(set) var antennas: [AntennaProfile] = []
    public private(set) var activeAntenna: AntennaProfile?

    // MARK: Signal chain and calibration

    /// The user's component library, chains and level calibrations.
    public internal(set) var components: [ChainComponent] = []
    public internal(set) var chains: [SignalChain] = []
    public internal(set) var levelCalibrations: [LevelCalibration] = []
    /// The chain in front of the displayed channel's input.
    public internal(set) var activeChain: SignalChain?
    /// The best level calibration for the displayed channel's conditions.
    public internal(set) var activeLevelCalibration: LevelCalibration?
    /// The frequency reference saved for the open receiver, if the user set one.
    public internal(set) var savedFrequencyReference: FrequencyReference?
    /// Draw the stopbands of the chain and the receiver's filters over the spectrum.
    public var shadeStopbands = true
    /// Where measured levels are referred: the antenna terminals (the
    /// signal chain's gain or loss taken out at each frequency) or the
    /// receiver input (as the receiver saw them). Needs an amplitude
    /// calibration to give dBm; without one levels stay in dBFS.
    public var levelPlane: ReferencePlane = .antennaTerminals
    /// The Calibration window's open tab: "chain", "components", "antenna", "reference" or "levels".
    public var calibrationTab = "chain"
    /// Measured band-edge roll-offs, and the one for the displayed channel's
    /// sample rate and IF filter.
    public internal(set) var passbandResponses: [PassbandResponse] = []
    public internal(set) var activePassband: PassbandResponse?
    /// The name the user gives the open receiver unit for calibrations
    /// ("Shack RSPduo"). Never a serial number.
    public var calibrationUnitName = "My RSPduo"
    /// A guided level or passband calibration in progress, or just finished.
    public internal(set) var guidedRun: GuidedRunStatus?
    @ObservationIgnored var guidedTask: Task<Void, Never>?
    @ObservationIgnored var guidedPlan: GuidedLevelPlan?
    @ObservationIgnored var guidedRestore: ReceiverSettings?

    // MARK: Recording (F-14)

    public private(set) var isRecording = false
    public private(set) var recordingSeconds: Double = 0
    public internal(set) var lastRecording: URL?
    /// The boxes whose raw signal is in a file already.
    var savedSignals = SavedSignals()
    /// The IQ recording just saved, for the note in the status bar (with
    /// Show in Finder) until it is dismissed or another recording starts.
    public var savedRecording: URL? {
        didSet {
            guard let savedRecording else { return }
            noteSessionRecording(savedRecording)
            offerSaveFolder(for: savedRecording)
        }
    }
    /// Recordings made since the app opened.
    var sessionRecordings = SessionRecordings()
    /// A recording from the buffer still writing out the buffered part.
    @ObservationIgnored var recordingStart: Task<Void, Never>?

    /// The files of a saved recording, metadata first (what Finder selects).
    public static func recordingFiles(_ base: URL) -> [URL] {
        [URL(fileURLWithPath: base.path + ".sigmf-meta"), URL(fileURLWithPath: base.path + ".sigmf-data")]
    }
    /// Seconds of raw IQ kept in memory (Raw I/Q buffer, in the Raw Signal section).
    public var rollingBufferSeconds: Double {
        get { historySettings.iqSeconds }
        set { historySettings.iqSeconds = newValue }
    }

    // MARK: Timers and event log

    public let sessionStart = Date()
    /// When samples started flowing from the current stream.
    public private(set) var streamStart: Date?
    public internal(set) var lastChange = Date()
    public private(set) var analysisBandSetAt = Date()
    /// Timers shown in the status bar; all are tracked all the time.
    public var visibleTimers: Set<StationTimer> = StationTimer.defaultVisible {
        didSet { scheduleSave() }
    }
    @ObservationIgnored public let events: EventLog
    /// Bumped when the event log grows, so a log view refreshes.
    public private(set) var eventCount = 0

    /// Seconds for a timer at `now`, or nil when it does not apply.
    public func elapsed(_ timer: StationTimer, at now: Date = Date()) -> Double? {
        switch timer {
        case .session: return now.timeIntervalSince(sessionStart)
        case .stream: return streamStart.map { now.timeIntervalSince($0) }
        case .sinceChange: return now.timeIntervalSince(lastChange)
        case .recording:
            if isRecording { return recordingSeconds }
            if isRecordingAudio { return audioRecordingSeconds }
            if let fileSource {
                let rate = fileSource.recording.sampleRate
                return rate > 0 ? fileProgress * Double(fileSource.recording.sampleCount) / rate : nil
            }
            return nil
        case .bandDwell:
            if case .manual = analysisBand.mode { return now.timeIntervalSince(analysisBandSetAt) }
            return nil
        }
    }

    /// Adds a line to the event log.
    public func log(_ text: String) {
        events.add(text)
        eventCount += 1
    }

    static func describe(_ settings: [ReceiverSettings]) -> String {
        settings.enumerated().map { (index: Int, s: ReceiverSettings) -> String in
            let frequency: String = FrequencyFormatting.string(hertz: s.centerFrequencyHz)
            let rate: String = FrequencyFormatting.sampleRate(s.sampleRate)
            let gain: String
            switch s.gain {
            case .agc: gain = "AGC"
            case .fixed(let dB):
                // SDRplay's figure is a gain reduction: say "less gain"
                // rather than mixing up and down.
                gain = s.driverOptions?["sdrplay.lnaState"] != nil
                    ? String(format: "IF gain %.0f dB less", dB) : String(format: "gain %.0f dB", dB)
            }
            var parts: [String] = [frequency, s.inputName ?? "default input", rate, gain]
            if let lna = s.driverOptions?["sdrplay.lnaState"] { parts.append(String(format: "LNA %.0f", lna)) }
            let text: String = parts.joined(separator: ", ")
            return settings.count > 1 ? "tuner \(index + 1) " + text : text
        }.joined(separator: "; ")
    }

    static func describe(_ waterfall: WaterfallSettings) -> String {
        let range: String = waterfall.autoScale
            ? "auto range"
            : String(format: "%.0f to %.0f dB", waterfall.scale.floorDB, waterfall.scale.ceilingDB)
        let average: String = String(format: "%.2f", 1 - waterfall.averaging)
        return "FFT \(waterfall.fftSize), \(waterfall.window.name), average \(average), \(range)"
    }

    static func describe(_ audio: AudioSettings) -> String {
        guard audio.enabled else { return "off" }
        let d = audio.demod
        let vfo: String = FrequencyFormatting.string(hertz: d.vfoFrequency)
        let width: String = FrequencyFormatting.string(hertz: d.bandwidth, decimals: 1)
        let squelch: String = d.squelchDB.map { String(format: "squelch %.0f dB", $0) } ?? "squelch off"
        let blanker: String = audio.blankerInUse.map { String(format: ", noise blanker %.0f dB", $0) } ?? ""
        let notch: String = audio.notchInUse ? ", automatic notch" : ""
        return "\(audio.mode.name) \(vfo), filter \(width), AGC \(d.agc.name), \(squelch)\(blanker)\(notch), \(audio.output.name)"
    }

    static func describe(_ band: AnalysisBand) -> String {
        switch band.mode {
        case .auto: return "auto"
        case .manual(let lower, let upper):
            let low: String = FrequencyFormatting.string(hertz: lower)
            let high: String = FrequencyFormatting.string(hertz: upper)
            return low + " to " + high
        }
    }

    /// Marks a user change for the "since change" timer and logs it.
    private func noteChange(_ text: String) {
        lastChange = Date()
        log(text)
    }

    // MARK: Tuning aids

    /// Share of the display height for the spectrum plot, above the waterfall.
    /// Holds off idle system sleep while a receiver streams (the screen can
    /// still lock and sleep). Off by default.
    public var keepAwakeWhileStreaming = false {
        didSet {
            guard keepAwakeWhileStreaming != oldValue else { return }
            scheduleSave()
            updateSleepBlocker()
            if !restoring { noteChange(keepAwakeWhileStreaming ? "Keep awake while streaming: on" : "Keep awake while streaming: off") }
        }
    }

    public var spectrumFraction: Double = 0.3 {
        didSet {
            let clamped = min(max(spectrumFraction, 0.1), 0.8)
            if clamped != spectrumFraction { spectrumFraction = clamped }
            scheduleSave()
        }
    }

    /// Sidebar sections folded down to their header line.
    public var collapsedSections: Set<SidebarSection> = [] {
        didSet { scheduleSave() }
    }
    /// The panes beside the spectrum.
    public let layout: WindowLayout
    /// The sidebar tab showing, remembered between launches.
    public var sidebarTab: SidebarTab = .radio {
        didSet { if sidebarTab != oldValue { scheduleSave() } }
    }
    /// Order of the sidebar's carrier list. Here, not in the view, which is
    /// gone while another tab shows.
    public var carrierSort: CarrierSort = .frequency
    /// The Open Recording file panel (the sidebar button and File menu).
    public var showingImporter = false
    /// A frequency typed for Listen that the receiver's span doesn't hold:
    /// see `waitingListenEntry`.
    var listenEntryOutside: Double?
    /// The tab the Settings window shows.
    public var settingsTab = SettingsTab.general

    /// Modifier keys held over the display (drives the status-bar legend).
    public var heldModifiers: PointerModifiers = []
    /// Measurement markers (⌥-click), in the order placed. Not kept between
    /// launches: saved analyses carry them.
    public internal(set) var markers: [MeasureMarker] = []
    /// What Edit > Undo can take back on the display (DisplayUndo).
    var displayUndo = DisplayUndo()
    @ObservationIgnored var displayUndoHooks: DisplayUndoHooks?
    /// What the text about each measured pair shows (MarkerReading).
    var markerReadings: [Set<UUID>: MarkerReading] = [:]
    @ObservationIgnored var markerReadingsTime = 0.0
    @ObservationIgnored var recentSpectrum = RecentSpectrum()
    @ObservationIgnored var recentDetail = RecentSpectrum()
    /// Seconds, for the readings' timing; tests set their own.
    @ObservationIgnored var markerClock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    /// The marker the readout measures from; nil: the one placed before
    /// the newest.
    public internal(set) var referenceMarkerID: UUID?
    /// The marker the readout measures to: the newest, last moved or
    /// picked one.
    public internal(set) var activeMarkerID: UUID?
    /// Measurement bars kept between pairs of markers (MarkerMeasurement).
    public internal(set) var measurementBars: [MeasurementBar] = []
    /// The marker list popover (the marker chip and the Analysis menu).
    public var showingMarkerList = false
    // Saved analyses (StationController+Analysis).
    /// Saved analyses, newest first.
    public internal(set) var analyses: [AnalysisSummary] = []
    /// Show the save panel when quitting with something worth saving.
    public var askToSaveAnalysisOnQuit = true {
        didSet { if askToSaveAnalysisOnQuit != oldValue { scheduleSave() } }
    }
    /// File name of the analysis saved or opened last.
    public internal(set) var lastAnalysisFile: String?
    /// The analysis offered by the "Continue" bar at launch; nil once used or dismissed.
    public var continueAnalysisOffer: AnalysisSummary?
    /// The analysis the user declined to continue, so launch stops offering it.
    var declinedAnalysis: DeclinedAnalysis?
    /// Name of the analysis in use (saved or opened), the save panel's default.
    public internal(set) var currentAnalysisName: String?
    /// Notes of the analysis in use.
    public internal(set) var currentAnalysisNotes: String?
    /// False after a save from the quit panel: the quit snapshot is not needed.
    @ObservationIgnored public var quitSnapshotNeeded = true
    public var showingSaveAnalysis = false
    public var showingOpenAnalysis = false
    /// The Save Folder sheet (after the first save).
    public var showingSaveFolder = false
    @ObservationIgnored var saveFolderProblemReported = false
    @ObservationIgnored var lastSpaceCheck: ContinuousClock.Instant?
    @ObservationIgnored var isCheckingSpace = false
    /// Seconds missing from the recording because the disk fell behind.
    public private(set) var recordingSkippedSeconds: Double = 0
    /// Zoom and tuning from an analysis, waiting for a capture they fit.
    @ObservationIgnored var pendingAnalysisView: ClosedRange<Double>?
    @ObservationIgnored var pendingAnalysisTuning: AnalysisSession.Tuning?
    /// Bands the user saved, shown in the Band menu.
    public private(set) var userBands: [BandPreset] = []
    /// Ids of the bands last picked from the Band menu, newest first.
    public internal(set) var recentBandIDs: [String] = []
    /// How many bands the Band menu's Recent list keeps.
    public static let recentBandLimit = 5

    // MARK: History, events and regions

    /// Scrollable depth, raw IQ buffer, auto-save and the intensity trace.
    public var historySettings = HistorySettings() {
        didSet { historySettingsChanged(from: oldValue) }
    }
    /// How much time the waterfall's rows stand for (`setTimeScale`).
    public internal(set) var timeScale = TimeScale()
    /// `history.capacity`, for menus: reading `history` itself would rebuild
    /// them at every line.
    @ObservationIgnored let waterfallRows: Int
    /// Every waterfall line for as far back as the depth setting reaches, at
    /// screen resolution. Not observed: the renderer reads it every frame,
    /// and `history` changing already redraws the overlay.
    @ObservationIgnored public internal(set) var displayHistory = DisplayHistory(capacity: 27_000)
    /// The line at the top of the waterfall while scrolled back; nil while
    /// following live.
    public internal(set) var historyAnchor: Int?
    public internal(set) var spectrumEvents = SpectrumEventList()
    public var selectedEventID: Int?
    /// The boxes drawn on the waterfall with ⇧-drag, each with its raw signal
    /// (see `WaterfallSelection`).
    public internal(set) var selections: [WaterfallSelection] = []
    /// The box the commands and the tool bar use.
    public internal(set) var activeSelectionID: Int?
    /// Discarded boxes whose raw signal is still there for Undo, oldest first.
    var discardedBoxes: [DiscardedBox] = []
    /// How long that lasts (tests set their own).
    @ObservationIgnored var discardedSignalTime = Duration.seconds(60 * StationController.discardedSignalMinutes)
    /// The label of the box being drawn.
    var boxLabel: BoxLabel?
    @ObservationIgnored var nextSelectionID = 1
    /// The newest copy of a box's raw signal being made.
    @ObservationIgnored var holdTask: Task<Void, Never>?
    /// Counts closed sources, to tell the open one from those before it.
    @ObservationIgnored var sourceNumber = 0
    /// For tests: the memory limit of the boxes' raw signal.
    @ObservationIgnored var heldMemoryLimitOverride: Int?
    /// Raw signal kept while the waterfall is paused, and why it isn't all
    /// of it (see `PausedSignal`).
    var pausedSignals: [PausedSignal] = []
    var pausedShortfall: PausedShortfall?
    /// Where the paused view stands, since when, and whether that was dealt with.
    @ObservationIgnored var pausedAnchor: (line: Int, date: Date, settled: Bool)?
    @ObservationIgnored var pausedTask: Task<Void, Never>?
    /// What the drive can spare for raw signal (tests).
    @ObservationIgnored var spareRoom: Int?
    /// Where boxes keep their raw signal: the system's temporary folder, on
    /// the internal drive. Nil keeps it in memory.
    @ObservationIgnored var heldSignalDirectory: URL? = FileManager.default.temporaryDirectory
    /// The line the view was held at because a selection was being made
    /// while live; clearing the selection goes back to live if the view is
    /// still there.
    @ObservationIgnored var selectionHold: Int?
    /// The intensity trace for the lines on screen, with its periodicity.
    public internal(set) var intensityTrace: IntensityTrace?
    public internal(set) var periodicity: PeriodicityEstimate?
    /// Open inspector windows.
    public internal(set) var inspectors: [InspectorController] = []
    /// The details pane's look at the active box (StationController+Details).
    public internal(set) var detailsInspector: InspectorController?
    @ObservationIgnored var detailsRegion: WaterfallRegion?
    @ObservationIgnored var detailsTask: Task<Void, Never>?
    /// Boxes drawn by clicking a detected event: the event's id, by box.
    /// Kept for a discarded box too, which Undo can bring back.
    var eventBoxes: [Int: Int] = [:]
    /// How the next inspector starts out drawing its waterfall.
    @ObservationIgnored var inspectorLook = WaterfallLook()
    /// The main spectrum and waterfall together, points.
    @ObservationIgnored var mainDisplaySize: (width: Double, height: Double) = (0, 0)
    public internal(set) var lastAutoSave: URL?
    public internal(set) var autoSaveCount = 0
    /// Event detection and the carrier inventory, on a queue of their own
    /// (station engine step 3). See StationController+History.
    @ObservationIgnored let lineAnalysis = LineAnalysis()
    /// A copy of the event detector as it is after the lines sent so far
    /// (for reading its settings; it is changed through `lineAnalysis`).
    var eventDetector: SpectrumEventDetector { analysisState { detector, _ in detector } }

    // Carrier inventory (StationController+Inventory).
    /// The tracker's slots, copied from the analysis a few times a second.
    @ObservationIgnored var carrierSlots: [Int: CarrierSlot] = [:]
    /// The clean fraction of the capture the tracker uses.
    @ObservationIgnored var carrierUsableFraction = 0.9
    /// Carriers on now, refreshed a few times a second.
    public internal(set) var carriers: [TrackedCarrier] = [] {
        didSet { followSelectedCarrier() }
    }
    /// The carrier picked in the sidebar's list, as last seen: the details
    /// pane shows it in place of the active box.
    public internal(set) var selectedCarrier: TrackedCarrier?
    /// Measurements and users of carriers on now (and of recent ones).
    public internal(set) var carrierInfo: [Int: CarrierInfo] = [:]
    /// Transmitters seen per slot.
    public internal(set) var slotUsers: [Int: [CarrierUser]] = [:]
    /// The newest log records (the rest are on disk).
    public internal(set) var recentCarrierRecords: [CarrierRecord] = []
    @ObservationIgnored let carrierLog: CarrierLogStore
    /// Slots and users remembered between runs, per receiver.
    @ObservationIgnored let carrierMemory: CarrierMemoryStore
    /// The receiver profile whose memory is loaded (nil for a recording,
    /// whose carriers are not remembered).
    @ObservationIgnored var carrierMemoryKey: String?
    @ObservationIgnored var carrierMemoryDirty = false
    @ObservationIgnored var carrierMemoryTask: Task<Void, Never>?
    @ObservationIgnored var pendingCarrierSaves: [PendingCarrierSave] = []
    @ObservationIgnored var carrierSaveTimes: [Double] = []
    public internal(set) var carrierSaveCount = 0
    @ObservationIgnored var lastLineSettings: LineSettings?
    /// Line of the latest step when the newest settings change is a run of
    /// retunes alone (nil otherwise), so the next retune soon after (a
    /// tuning drag or scroll) can join the run.
    @ObservationIgnored var lastRetuneLine: Int?
    /// The trace value of every line, kept as lines arrive so the strip
    /// beside the waterfall moves with it line by line.
    @ObservationIgnored public internal(set) var traceRing = TraceRing()
    @ObservationIgnored var historySegment = 0
    /// Line numbers where the display settings changed (newest last).
    public internal(set) var settingsChanges: [Int] = []
    /// What changed at each of those lines, such as "retuned to 9.927 MHz".
    public internal(set) var settingsChangeNotes: [Int: String] = [:]
    /// Lines where the open recording was moved by hand (also in
    /// `settingsChanges`, which draws their marks).
    @ObservationIgnored var playbackJumpLines: Set<Int> = []
    /// Lines where the open recording started over by itself, oldest first.
    /// (Not in `settingsChanges`: a short recording would fill the history
    /// bar with them.)
    public internal(set) var recordingStartLines: [Int] = []
    /// When the open recording began, if it says (read once: every line asks).
    @ObservationIgnored var recordingAnchor: TimeAnchor?
    /// A move whose first waterfall line has not come yet.
    @ObservationIgnored var pendingPlaybackJump: PlaybackJump?
    /// The playback slider being dragged, or just let go.
    @ObservationIgnored var browse: PlaybackBrowse?
    /// Lines drawn from the file and not yet sharp after the slider was let go.
    @ObservationIgnored var sharpening: Task<Void, Never>?
    /// After a move, lines from before it are still on their way: only ones
    /// past this sample are taken, until the first has come.
    @ObservationIgnored var playsOnFrom: (sample: Int, until: Date)?
    /// The whole recording in small, along the playback slider. Nil until
    /// it is made.
    public internal(set) var overview: RecordingOverview?
    @ObservationIgnored var overviewTask: Task<Void, Never>?
    /// The first run of lines of the open recording.
    @ObservationIgnored var recordingSession: Int?
    /// Counts changes of lines already in the history.
    @ObservationIgnored var historyRevision = 0
    /// The latest display-data sweep track of a selected box.
    public internal(set) var sweepTrack: SweepTrackResult?
    /// An event just jumped to, drawn highlighted for a moment.
    public internal(set) var flashEventID: Int?
    /// The event tick under the pointer on the history bar, with its height
    /// (0 top, 1 bottom of the waterfall area), for a popup over the waterfall.
    public var barHoverEvent: (id: Int, fraction: Double)?
    /// The settings-change line (white) under the pointer on the history
    /// bar, with its height, for a popup saying when and what changed.
    public var barHoverChange: (line: Int, fraction: Double)?
    /// The pointer is over, or dragging, the divider between the spectrum
    /// and the waterfall: the waterfall's cursor and readout stand aside.
    public var dividerActive = false
    @ObservationIgnored var pendingAutoSaves: [PendingAutoSave] = []
    @ObservationIgnored var autoSaveTimes: [Double] = []
    @ObservationIgnored var streamSession = 0
    /// Times the waterfall's lines by their samples.
    @ObservationIgnored var lineClock = SampleClock()
    /// True once raw signal is in the buffer. Menus follow this: it changes
    /// when a source starts or its buffer is emptied, not with every block.
    public internal(set) var hasRawSignal = false
    /// Set when a settings change moves every bin's level: the next line's
    /// Auto range fit applies at once instead of easing.
    @ObservationIgnored var autoRangeSnap = false
    @ObservationIgnored var traceTick = 0
    @ObservationIgnored var traceTask: Task<Void, Never>?
    @ObservationIgnored var nextInspectorID = 1

    // MARK: Unattended monitoring (StationController+Monitoring)

    /// Schedules, alert rules and summaries at work.
    public let monitoring = MonitorRunner()
    @ObservationIgnored var monitorNotifier: MonitorNotifier?
    /// When the scan a session started began, so ending the session stops
    /// that scan and not one started later by hand.
    @ObservationIgnored var scheduledScanStart: Date?

    // MARK: Automatic scanning

    /// Scans at work (StationController+Scan).
    @ObservationIgnored public let scanning: ScanRunner
    /// Set while Receiver follows Listen is moving the receiver or the VFO,
    /// so the moves it makes don't start another.
    @ObservationIgnored var followingListen = false
    /// The newest gain settings for the receiver, and whether a send is
    /// under way (`sendGainChange`).
    @ObservationIgnored let gainSettingsBox = LockedBox<[ReceiverSettings]>([])
    @ObservationIgnored var gainSendRunning = false
    /// When the last gain step came in (see sendGainChange).
    @ObservationIgnored let gainStepTimeBox = LockedBox<ContinuousClock.Instant>(.now)
    /// True while a gain change is on its way to the receiver with both
    /// tuners running, where each takes the SDRplay driver about 1.4 s: the
    /// IF gain slider says "Applying" until the receiver has it.
    public private(set) var gainApplying = false

    // MARK: Audio

    /// The zoom on the listening frequency: its span, where it is shown,
    /// and the lines for it from the processing task.
    @ObservationIgnored public let listenZoom = ListenZoomState()
    /// Saved memories, banks and station lists.
    @ObservationIgnored let memories: MemoryDesk
    /// The VFO last used on each tuner, so switching tuners and back returns
    /// to the same signal.
    @ObservationIgnored var vfoByTuner: [Int: Double] = [:]

    public var audio = AudioSettings() {
        didSet {
            audioBox.value = audio
            updateSpeaker()
            updateSound()
            if !restoring && audio != oldValue { noteChange("Audio: \(Self.describe(audio))") }
            if !restoring && audio.enabled && audio.demod.vfoFrequency != oldValue.demod.vfoFrequency {
                noteTuningMoved(oldVFO: oldValue.enabled ? oldValue.demod.vfoFrequency : nil)
            }
            if audio.readsDStar != oldValue.readsDStar { decoders.listenModeChanged() }
            if audio.playsFreeDV != oldValue.playsFreeDV { decoders.freeDV.listenChanged() }
            scheduleSave()
        }
    }
    /// Channel power under the VFO, dBFS, for the squelch meter.
    public private(set) var audioLevelDB: Double = -200
    public private(set) var squelchOpen = true
    public private(set) var isRecordingAudio = false
    public private(set) var audioRecordingSeconds: Double = 0
    public internal(set) var lastAudioRecording: URL?

    // MARK: Status

    /// Set while the receiver has stopped delivering samples.
    public private(set) var stallMessage: String?
    /// True once automatic restarts have given up; the UI offers Restart.
    public private(set) var needsManualRestart = false
    @ObservationIgnored var overloadReportsLogged = 0
    @ObservationIgnored var overloadReportsSeen = 0
    /// When each channel last reported an overload.
    @ObservationIgnored var overloadSeen: [Int: Date] = [:]
    /// Channels overloaded now or within the last `overloadHold` seconds.
    public private(set) var overloadChannels: Set<Int> = []
    /// How long the overload warning stays on after the last overload.
    public nonisolated static let overloadHold: TimeInterval = 3
    @ObservationIgnored var overloadLoggedAt = Date.distantPast
    public private(set) var overloaded = false
    /// The IF gain reduction Receiver AGC is using, per channel, while it is
    /// on (refreshed twice a second, so the number stays readable).
    public internal(set) var agcGainReductionDB: [Int: Double] = [:]
    /// The access tone (CTCSS) heard on the narrowband FM signal being
    /// listened to, Hz, when the reader is sure of it.
    public private(set) var listenTone: Double?
    /// The share of the signal the noise blanker silences, percent to one
    /// decimal; nil while it is off.
    public private(set) var blankedPercent: Double?
    /// The whistles the automatic notch takes out now, whole Hz.
    public private(set) var notchedTones: [Double] = []
    /// Which Listen mode a Listen action picked and why, until the person
    /// picks one.
    public internal(set) var listenModeNote: String?
    var agcGainRefreshed = Date.distantPast
    public private(set) var droppedSamples = 0
    public private(set) var isPlayingFile = false
    public internal(set) var fileProgress: Double = 0

    @ObservationIgnored public let drivers: [any ReceiverDriver]
    @ObservationIgnored public let profileStore: ProfileStore
    /// Where recordings, reports and saved analyses go.
    @ObservationIgnored public let saveFolder: SaveFolder
    /// What each kind of signal looks like: Help > Signal Catalog.
    @ObservationIgnored public let signalCatalog: SignalCatalog
    @ObservationIgnored private let settingsBox = LockedBox(WaterfallSettings())
    @ObservationIgnored private let channelBox = LockedBox(0)
    @ObservationIgnored let capture: SourceEngine
    @ObservationIgnored private var processingTask: Task<Void, Never>?
    /// Lines on their way from the current stream's processing task.
    @ObservationIgnored private var rowMailbox = RowMailbox()
    /// Lines waiting to be shown at an even pace: a receiver can deliver its
    /// samples in groups.
    @ObservationIgnored private var linePacer = LinePacer<WaterfallRow>()
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    /// Most waterfall lines taken in one go by the main actor.
    static let drainLimit = 8
    /// Display lines skipped because the main thread fell behind (the raw
    /// IQ and audio carry on regardless).
    @ObservationIgnored public private(set) var skippedDisplayLines = 0
    /// For tests: runs before the screen work on each block of the stream
    /// started next, to stand in for a slow display.
    @ObservationIgnored var beforeDisplayBlock: (@Sendable () -> Void)?
    @ObservationIgnored private var retuneSettleTask: Task<Void, Never>?
    /// Receiver center frequencies visited this session, for Back and
    /// Forward in the Receiver section (StationController+TuningHistory).
    public internal(set) var receiverHistory = FrequencyHistory()
    /// Listening frequencies visited this session, for Back and Forward in
    /// the Listen section.
    public internal(set) var listenHistory = FrequencyHistory()
    @ObservationIgnored var tuningHistoryTask: Task<Void, Never>?
    @ObservationIgnored var steppingThroughHistory = false
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var securityScopedURL: URL?
    @ObservationIgnored private let audioBox = LockedBox(AudioSettings())
    @ObservationIgnored private let audioSink = AudioSink()
    /// Everything that plays live. Listen is its one input so far.
    @ObservationIgnored private let soundMixer = SoundMixer()
    /// Makes Listen's sound, on a thread of its own.
    @ObservationIgnored let soundPath: SoundPath
    /// The S meter beside Listen's squelch and in Listen Zoom's header.
    @ObservationIgnored let sMeter = SMeter()
    /// HD Radio sound for Listen, from the decoder the user installed.
    @ObservationIgnored let hdRadioAudio = HDRadioAudio()
    #if canImport(AVFoundation)
    @ObservationIgnored private var speaker: SpeakerOutput?
    #endif
    @ObservationIgnored public let sessionURL: URL?
    /// Modulation spectra kept for comparison, next to the session file
    /// (Application Support, never the repository).
    @ObservationIgnored public let modulationReferences: ModulationReferenceStore
    @ObservationIgnored public let backgroundSurveys: BackgroundSurveyStore
    /// Space weather and ionosonde context for the timeline (off until the
    /// user turns it on).
    @ObservationIgnored public let propagation: PropagationController
    /// The Radar Analysis window's results and choices.
    /// Radar results of the newest signal; each box has its own, by its number.
    @ObservationIgnored public let recentRadar: RadarWorkspace
    public internal(set) var radarWorkspaces: [Int: RadarWorkspace] = [:]
    /// The box whose Radar Analysis window was used last (0: the window for
    /// the newest signal).
    public internal(set) var currentRadarID = 0
    /// FT8, FT4, WSPR and Meshtastic decoding and Flipper imports (the Decode menu).
    @ObservationIgnored public let decoders: DecoderController
    /// Chirp sounders heard, live or in a recording (Tools > Chirp Finder).
    @ObservationIgnored public let chirps: ChirpController
    /// The band plan with the user's edits (View > Band Plan…).
    @ObservationIgnored public let bandPlan: BandPlanStore
    /// Combs of evenly spaced lines and the site noise survey (Tools > Interference).
    @ObservationIgnored public let interference: InterferenceController
    /// Electron content from GNSS observation files (the Ionosphere window).
    @ObservationIgnored public let ionosphere = IonosphereController()
    /// The Self-Test window (Tools > Self-Test…).
    @ObservationIgnored public let selfTest: SelfTestController
    /// The notches the user placed on radio frequencies.
    public let notches: NotchController
    /// Where a line is made, from how it moves when the receiver retunes
    /// (the marker list's Check Signal).
    @ObservationIgnored public let signalCheck = SignalCheckController()
    /// Counts what the displays drew, for the self-test.
    @ObservationIgnored let displayProbe = DisplayProbe()
    /// Redraws what lies over and beside the waterfall along with it.
    @ObservationIgnored let waterfallRedraw = WaterfallRedraw()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var restoring = false
    /// The receiver that was in use last time, to reopen at launch.
    @ObservationIgnored private var savedSource: SessionState.Source?
    @ObservationIgnored private var restartAttempts = 0
    @ObservationIgnored private var isRecovering = false
    @ObservationIgnored private var streamGeneration = 0
    @ObservationIgnored private var healthySince: ContinuousClock.Instant?
    /// The receiver now open, for reopening it after a sleep or a lost device.
    @ObservationIgnored private(set) var openDevice: ReceiverDeviceInfo?
    /// What to reopen when the Mac wakes.
    @ObservationIgnored private var resumeAfterWake: (device: ReceiverDeviceInfo, settings: [ReceiverSettings], channel: Int)?
    /// No automatic recovery before this (backoff between tries).
    @ObservationIgnored private var nextRecoveryAt = ContinuousClock.now
    @ObservationIgnored private let sleepBlocker = SleepBlocker()

    /// Seconds without samples before the receiver counts as stalled.
    public nonisolated static let stallTimeout = 3.0
    /// Automatic restarts before the UI asks for one.
    public nonisolated static let automaticRestarts = 3

    /// - Parameters:
    ///   - drivers: receiver drivers to offer, the SDRplay and HackRF
    ///     drivers and the simulated receiver by default.
    ///   - profileDirectory: where receiver and antenna profiles are kept.
    ///   - recordingsDirectory: where recordings go until the user picks a
    ///     save folder.
    public init(drivers: [any ReceiverDriver] = [SDRplayDriver(), HackRFDriver(), SimulatedReceiverDriver()],
                profileDirectory: URL = StationController.defaultDirectory("Profiles"),
                recordingsDirectory: URL = StationController.defaultDirectory("Recordings"),
                historyRows: Int = 1_024,
                sessionURL: URL? = StationController.defaultDirectory("Session").appendingPathComponent("session.json"),
                layout: WindowLayout? = nil) {
        self.sessionURL = sessionURL
        self.layout = layout ?? WindowLayout()
        let stamp = EventLog.fileStamp(Date())
        events = EventLog(fileURL: sessionURL?.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("events_\(stamp).log"))
        modulationReferences = ModulationReferenceStore(
            url: sessionURL?.deletingLastPathComponent().appendingPathComponent("modulation-references.json"))
        carrierLog = CarrierLogStore(directory: sessionURL?.deletingLastPathComponent().appendingPathComponent("Inventory",
                                                                                                          isDirectory: true))
        carrierMemory = CarrierMemoryStore(directory: sessionURL?.deletingLastPathComponent().appendingPathComponent("CarrierMemory",
                                                                                                                isDirectory: true))
        backgroundSurveys = BackgroundSurveyStore(
            url: sessionURL?.deletingLastPathComponent().appendingPathComponent("background-surveys.json"))
        scanning = ScanRunner(store: ScanStore(directory: sessionURL?.deletingLastPathComponent()))
        propagation = PropagationController(directory: sessionURL?.deletingLastPathComponent())
        recentRadar = RadarWorkspace()
        decoders = DecoderController(directory: sessionURL?.deletingLastPathComponent())
        chirps = ChirpController(directory: sessionURL?.deletingLastPathComponent())
        bandPlan = BandPlanStore(url: sessionURL?.deletingLastPathComponent().appendingPathComponent("band-plan-edits.json"))
        memories = MemoryDesk(directory: sessionURL?.deletingLastPathComponent())
        interference = InterferenceController(directory: sessionURL?.deletingLastPathComponent())
        selfTest = SelfTestController(directory: sessionURL?.deletingLastPathComponent())
        notches = NotchController(directory: sessionURL?.deletingLastPathComponent())
        self.drivers = drivers
        profileStore = ProfileStore(directory: profileDirectory)
        saveFolder = SaveFolder(libraryRecordings: recordingsDirectory,
                                fileURL: sessionURL?.deletingLastPathComponent().appendingPathComponent("save-folder.json"))
        signalCatalog = SignalCatalog(bundled: Bundle.main.url(forResource: "signals", withExtension: nil),
                                      ownFolders: { [saveFolder] in saveFolder.signalCatalogDirectories })
        history = WaterfallHistory(capacity: historyRows)
        waterfallRows = max(historyRows, 1)
        capture = SourceEngine(rollingSeconds: HistorySettings().iqSeconds)
        soundMixer.add(audioSink.input)
        soundPath = SoundPath(engine: capture, sink: audioSink, sources: [hdRadioAudio, decoders.freeDV.audio])
        settingsBox.value = waterfall
        refreshAntennas()
        restoreSession()
        refreshAnalyses()
        continueAnalysisOffer = analysisToOffer
        scanning.station = self
        restoreMonitoring()
        log("Session started: open-SIGINT-station " + AppVersion.current.text)
        propagation.onAlert = { [weak self] alert in self?.log(alert.text) }
        decoders.attach(self)
        chirps.attach(self)
        interference.attach(self)
        notches.station = self
        selfTest.attach(self)
        signalCheck.station = self
    }

    /// `~/Library/Application Support/open-SIGINT-station/<name>` (or the
    /// platform's equivalent). These folders hold serial numbers, antenna
    /// details and recordings, and are never part of the repository.
    public nonisolated static func defaultDirectory(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("open-SIGINT-station", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    /// The profile of the receiver in use, or a stand-in for a recording.
    public var activeProfile: ReceiverProfile? {
        if let receiver { return calibratedProfile(receiver.profile) }
        if let fileSource { return ProfileMetadata.read(from: fileSource.recording.metadata).receiver }
        return nil
    }

    public var isRunning: Bool { processingTask != nil }

    // MARK: Receivers

    /// Looks for receivers.
    public func scanReceivers() {
        catalog = ReceiverCatalog(drivers: drivers).scan()
    }

    /// Looks for receivers off the main thread, then runs `then`. Listing
    /// asks each driver's service, and a hung SDRplay service must not keep
    /// the window from opening.
    public func scanReceiversInBackground(then: (@MainActor @Sendable () -> Void)? = nil) {
        let scanner = ReceiverCatalog(drivers: drivers)
        Task { [weak self] in
            let entries = await Task.detached(priority: .userInitiated) { scanner.scan() }.value
            self?.catalog = entries
            then?()
        }
    }

    /// Opens the receiver used last time, with its last settings, if it is
    /// plugged in and nothing is open yet. Returns true when it opened.
    @discardableResult
    public func reopenLastReceiver() -> Bool {
        guard sourceName == nil, let saved = savedSource, saved.autoOpen != false,
              let device = catalog.flatMap(\.devices).first(where: saved.matches) else { return false }
        open(device)
        return receiver != nil
    }

    /// The receiver used last, while nothing is open and it is plugged in:
    /// the toolbar's Start opens it.
    public var startableReceiver: ReceiverDeviceInfo? {
        guard sourceName == nil, let saved = savedSource else { return nil }
        return catalog.flatMap(\.devices).first(where: saved.matches)
    }

    /// Start: opens the receiver used last, with the settings it had.
    public func startLastReceiver() {
        if let device = startableReceiver { open(device) }
    }

    /// Opens the receiver used last, for a scheduled session: like
    /// `reopenLastReceiver`, but also after Stop. Returns true when one is open.
    @discardableResult
    func openLastReceiverForSession() -> Bool {
        if receiver != nil { return true }
        guard sourceName == nil, let saved = savedSource else { return false }
        scanReceivers()
        guard let device = catalog.flatMap(\.devices).first(where: saved.matches) else { return false }
        open(device)
        return receiver != nil
    }

    /// Settings to start a receiver with: the RSPduo's Hi-Z input at 10 MHz
    /// (WWV, the Phase 1 test signal), 2 MS/s, fixed gain. The HackRF One
    /// starts at 10 MHz too, at 10 MS/s and 32 dB.
    public nonisolated static func startingSettings(for profile: ReceiverProfile) -> [ReceiverSettings] {
        if profile.id == ReceiverProfile.hackrfOne.id {
            // 10 MS/s (the HackRF aliases below 8 MS/s) and GSG's suggested
            // IF 16 + baseband 16 dB, RF amp and antenna power off.
            return [ReceiverSettings(sampleRate: 10e6, centerFrequencyHz: 10e6, inputName: profile.inputs.first?.name,
                                     modeName: profile.operatingModes.first?.name, gain: .fixed(dB: 32))]
        }
        let mode = profile.operatingModes.first { $0.channels == 1 } ?? profile.operatingModes.first
        let rate = mode.map { mode -> Double in
            switch mode.sampleRates {
            case .discrete(let rates): return rates.first ?? 2e6
            case .range(let low, let high): return min(max(2e6, low), high)
            }
        } ?? 2e6
        let input = profile.inputs.first { $0.range.contains(10e6) && $0.name.contains("Hi-Z") } ?? profile.inputs.first
        let gain = profile.gainControl.manualGainRangeDB.map { GainSetting.fixed(dB: (($0.minimum + $0.maximum) / 2).rounded()) }
            ?? .fixed(dB: 0)
        return [ReceiverSettings(sampleRate: rate, centerFrequencyHz: 10e6, inputName: input?.name, modeName: mode?.name, gain: gain)]
    }

    /// Opens a receiver and starts streaming.
    public func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings]? = nil) {
        // The last settings used with this receiver, if none are given.
        if settings == nil, let saved = savedSource, saved.matches(device), let last = saved.channelSettings {
            open(device, settings: last)
            if receiver != nil {
                if let channel = saved.displayedChannel, channelSettings.indices.contains(channel) { displayedChannel = channel }
                return
            }
            // They no longer suit it: fall through to the defaults.
        }
        close()
        guard let driver = drivers.first(where: { $0.name == device.driverName }) else {
            errorMessage = "No driver for \(device.name)."
            return
        }
        let saved = try? profileStore.receiver(id: device.profileID)
        let profile = saved ?? ReceiverProfile.builtIn(id: device.profileID)
        let starting = settings ?? Self.startingSettings(for: profile ?? .rspduo)
        do {
            let receiver = try driver.open(device, settings: starting, profile: saved)
            // Each receiver's samples are kept at its own resolution: an
            // 8-bit HackRF takes half the memory of 16-bit storage.
            capture.setStorage(.fitting(adcBits: receiver.profile.adcBits))
            self.receiver = receiver
            openDevice = device
            channelSettings = receiver.channelSettings
            sourceName = device.name
            errorMessage = nil
            dismissedMessage = nil
            // What the Dual tuner switch goes back to is kept: each tuner's
            // last settings and the single-tuner rate.
            let before = savedSource.flatMap { $0.matches(device) ? $0 : nil }
            savedSource = SessionState.Source(driverName: device.driverName, deviceName: device.name, profileID: device.profileID)
            savedSource?.firstTuner = before?.firstTuner
            savedSource?.secondTuner = before?.secondTuner
            savedSource?.singleTunerRate = before?.singleTunerRate
            noteChange("Opened \(device.name): \(Self.describe(channelSettings))")
            scheduleSave()
            refreshAntennas()
            keepVFOInTunedSpan()
            start(receiver)
            updateSpeaker()
            applyPendingAnalysisTuning()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Sends `channelSettings` to the receiver. Retunes and gain changes take
    /// effect at once; the display and any recording follow.
    public func applyReceiverSettings() {
        guard let receiver else { return }
        clampLNAStates()
        selfTest.receiverWillChange()
        signalCheck.receiverWillChange()
        if scanStatus.isRunning && !scanning.isTuning {
            scanning.stop(reason: "Stopped: the receiver was retuned or reconfigured by hand.", returnToStart: false)
        }
        // A gain step (a slider drag sends many) goes to the receiver off the
        // main thread, newest first: the SDRplay API waits on its service for
        // each, which held up the screen with both tuners running.
        // While a send is running, a step back to the value the receiver
        // already has also goes this way: it used to fall through to the
        // full apply below, which waited on the main thread for the send's
        // lock and then for its own Update (Scott's sample: 1,740 of 3,159 ms
        // of a back-and-forth drag spent there).
        if Self.differOnlyInGain(receiver.channelSettings, channelSettings)
            || (gainSendRunning && Self.differOnlyInGain(receiver.channelSettings, channelSettings, orEqual: true)) {
            sendGainChange(to: receiver)
            return
        }
        do {
            let retuneOnly = Self.differOnlyInFrequency(receiver.channelSettings, channelSettings)
            let oldCenter = receiver.channelSettings.indices.contains(displayedChannel)
                ? receiver.channelSettings[displayedChannel].centerFrequencyHz : nil
            let oldVFO = audio.demod.vfoFrequency
            gainSettingsBox.value = channelSettings
            try receiver.apply(channelSettings)
            if let oldCenter, oldCenter != displayedSettings?.centerFrequencyHz { noteTuningMoved(oldCenter: oldCenter) }
            errorMessage = nil
            // A refusal was about the old settings.
            if recordingProblem?.endedRecording == false { recordingProblem = nil }
            capture.settingsChanged(channelSettings, antenna: activeAntenna)
            if !carryListenAlong(oldCenter: oldCenter, oldVFO: oldVFO) { keepVFOInTunedSpan() }
            // A reconfiguration can pause the stream briefly; that gap is not
            // a loss worth reporting.
            capture.resetDropCount()
            droppedSamples = 0
            if retuneOnly {
                // Dragging the tuner retunes up to 20 times a second: the log
                // line and the profile reload (which reads several files
                // from disk) wait until the tuning settles, so the main
                // thread stays free.
                lastChange = Date()
                settleRetune()
            } else {
                retuneSettleTask?.cancel()
                retuneSettleTask = nil
                noteChange("Receiver: \(Self.describe(channelSettings))")
                refreshAntennas()
            }
        } catch {
            errorMessage = error.localizedDescription
            channelSettings = receiver.channelSettings
        }
    }

    /// While listening, moves a VFO that the receiver's settings leave
    /// outside the captured span to its middle: nothing could be heard there.
    /// The scanner's own steps leave it alone, since the scan comes back.
    private func keepVFOInTunedSpan() {
        guard audio.enabled, !scanning.isTuning, !signalCheck.isRunning, let settings = displayedSettings else { return }
        if abs(audio.demod.vfoFrequency - settings.centerFrequencyHz) >= settings.sampleRate / 2 {
            setVFO(settings.centerFrequencyHz)
        }
    }

    /// Whether two sets of channel settings differ only in gain: IF gain,
    /// AGC or the LNA state.
    nonisolated static func differOnlyInGain(_ a: [ReceiverSettings]?, _ b: [ReceiverSettings], orEqual: Bool = false) -> Bool {
        guard let a, a.count == b.count, orEqual || a != b else { return false }
        for (x, y) in zip(a, b) {
            var x = x
            x.gain = y.gain
            var options = x.driverOptions ?? [:]
            options[SDRplayConfiguration.Option.lnaState] = y.driverOptions?[SDRplayConfiguration.Option.lnaState]
            x.driverOptions = options.isEmpty && y.driverOptions == nil ? nil : options
            if x != y { return false }
        }
        return true
    }

    static let gainSendSpacing = Duration.milliseconds(50)
    /// With both tuners running, how long the slider must rest before its
    /// value is sent. Each gain change then takes the SDRplay driver about
    /// 1.4 s whatever came before it (Scott's trace on baa8673: 119 of 119
    /// between 1.1 and 1.5 s), so a send early in a drag only delayed the
    /// final value by one more of those waits.
    /// Longer in tests, so that a slow machine can't look like a rest.
    @ObservationIgnored var dualGainQuiet = Duration.milliseconds(150)

    /// Sends the newest gain settings to the receiver on a thread of its
    /// own; steps that arrive meanwhile are folded into the next send.
    private func sendGainChange(to receiver: any ReceiverSource) {
        gainSettingsBox.value = channelSettings
        gainStepTimeBox.value = .now
        capture.settingsChanged(channelSettings, antenna: activeAntenna)
        lastChange = Date()
        settleRetune()
        if channelSettings.count > 1 { gainApplying = true }
        guard !gainSendRunning else { return }
        gainSendRunning = true
        let box = gainSettingsBox
        let stepTime = gainStepTimeBox
        let quiet = dualGainQuiet
        Task.detached(priority: .userInitiated) { [weak self] in
            var failure: String?
            var sent: [ReceiverSettings]?
            var lastSend: ContinuousClock.Instant?
            // The slowest step of this send, for the event log.
            var slowest: GainChangeTiming?
            var slowestApplyMS: Int?
            while failure == nil {
                // At most one gain change every 50 ms, and always the newest
                // value: a fast drag skips the steps in between. The SDRplay
                // shim also waits for the receiver to confirm each change
                // before the next goes out, which paces the sends; a longer
                // spacing here only delayed the last value (up to 1.8 s
                // behind the slider in Scott's test).
                if let lastSend { try? await Task.sleep(until: lastSend + Self.gainSendSpacing, clock: .continuous) }
                // Both tuners: wait for the slider to rest (or be let go).
                if receiver.channelSettings.count > 1 {
                    while true {
                        let ready = stepTime.value + quiet
                        if ContinuousClock.now >= ready { break }
                        try? await Task.sleep(until: ready, clock: .continuous)
                    }
                }
                let wanted = box.value
                if wanted == sent { break }
                // A restart, retune or tuner switch on the main thread since
                // this step: sending these older settings would undo it, or
                // restart the receiver from this thread with the wrong mode.
                guard Self.differOnlyInGain(receiver.channelSettings, wanted, orEqual: true) else { break }
                lastSend = .now
                do {
                    let started = ContinuousClock.now
                    try receiver.apply(wanted)
                    let took = started.duration(to: .now)
                    let tookMS = Int(took.components.seconds * 1_000 + took.components.attoseconds / 1_000_000_000_000_000)
                    sent = wanted
                    if tookMS > (slowestApplyMS ?? -1) {
                        slowestApplyMS = tookMS
                        slowest = (receiver as? any GainTimingReporting)?.lastGainChangeTiming
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
            let slowestStep = slowest
            let slowestMS = slowestApplyMS ?? 0
            await MainActor.run {
                guard let self else { return }
                self.gainSendRunning = false
                self.gainApplying = false
                // The whole step, and of it the driver call and the wait for
                // the receiver's confirmation; the rest waited for the
                // receiver to be free (another Update, such as an overload
                // acknowledgment, still going).
                if slowestMS > 300 {
                    var text = "Gain change slow: \(slowestMS) ms"
                    if let timing = slowestStep {
                        text += " (driver \(timing.updateMS) ms, confirmation "
                            + (timing.timedOut ? "not received" : "\(timing.confirmMS) ms")
                            + ", waiting for the receiver \(max(0, slowestMS - timing.totalMS)) ms)"
                    }
                    self.log(text)
                }
                if let failure {
                    self.errorMessage = failure
                    self.channelSettings = receiver.channelSettings
                } else if self.receiver === receiver, receiver.channelSettings != self.channelSettings,
                          Self.differOnlyInGain(receiver.channelSettings, self.channelSettings) {
                    // A step came in as this one finished.
                    self.sendGainChange(to: receiver)
                }
            }
        }
    }

    /// Whether two sets of channel settings differ only in their center
    /// frequencies (a plain retune).
    static func differOnlyInFrequency(_ a: [ReceiverSettings]?, _ b: [ReceiverSettings]) -> Bool {
        guard let a, a.count == b.count, a != b else { return false }
        for (x, y) in zip(a, b) {
            var x = x
            x.centerFrequencyHz = y.centerFrequencyHz
            if x != y { return false }
        }
        return true
    }

    /// Logs a retune and reloads what depends on it once the tuning has
    /// rested for a moment.
    private func settleRetune() {
        retuneSettleTask?.cancel()
        retuneSettleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.retuneSettleTask = nil
            self.log("Receiver: \(Self.describe(self.channelSettings))")
            self.refreshAntennas()
        }
    }

    /// Retunes the displayed channel.
    public func tune(to frequency: Double) {
        guard channelSettings.indices.contains(displayedChannel) else { return }
        channelSettings[displayedChannel].centerFrequencyHz = frequency
        applyReceiverSettings()
    }

    /// Switches between single- and dual-tuner modes (RSPduo), with
    /// sensible inputs for each.
    public func setDualTuner(_ dual: Bool) {
        guard let profile = receiver?.profile, var first = channelSettings.first else { return }
        let dualMode = profile.operatingModes.first { $0.channels == 2 }
        let singleMode = profile.operatingModes.first { $0.channels == 1 }
        if dual, let dualMode, profile.inputs.count >= 2 {
            // Both tuners may need another rate (the RSPduo: 2 MS/s each).
            if channelSettings.count == 1 { savedSource?.singleTunerRate = first.sampleRate }
            first.modeName = dualMode.name
            first.sampleRate = dualMode.sampleRates.maximum
            // Running on tuner 2 alone: it stays as it is, as tuner 2, and
            // tuner 1 goes back to how it was last time.
            let onSecond = first.inputName == profile.inputs.last?.name
            func shared(_ settings: ReceiverSettings) -> ReceiverSettings {
                var settings = settings
                settings.modeName = first.modeName
                settings.sampleRate = first.sampleRate
                settings.fftSize = first.fftSize
                return settings
            }
            var second = first
            if onSecond {
                first.inputName = profile.inputs.first?.name
                if let back = savedSource?.firstTuner.map(shared), back.inputName != profile.inputs.last?.name,
                   (try? profile.validate([back, second])) != nil {
                    first = back
                }
            } else {
                second.inputName = profile.inputs.last?.name
                // Tuner 2 goes back to how it was last time (frequency, input,
                // gain, LNA state, AGC, notches), where it can: its antenna may
                // be nothing like tuner 1's. The capture's mode, rate and FFT
                // size are shared.
                if let back = savedSource?.secondTuner.map(shared), (try? profile.validate([first, back])) != nil {
                    second = back
                }
            }
            channelSettings = [first, second]
            displayedChannel = onSecond ? 1 : 0
        } else if let singleMode {
            // Keeps the tuner that is shown, with all its own settings.
            var kept = first
            if channelSettings.count > 1 {
                savedSource?.firstTuner = channelSettings[0]
                savedSource?.secondTuner = channelSettings[1]
                if displayedChannel == 1 {
                    kept = channelSettings[1]
                    kept.sampleRate = first.sampleRate
                    kept.fftSize = first.fftSize
                }
            }
            kept.modeName = singleMode.name
            if (try? profile.validate([kept])) == nil {
                kept = first
                kept.modeName = singleMode.name
            }
            // Back to the rate from before both tuners ran.
            if channelSettings.count > 1, let rate = savedSource?.singleTunerRate {
                var back = kept
                back.sampleRate = rate
                if (try? profile.validate([back])) != nil { kept = back }
            }
            channelSettings = [kept]
            displayedChannel = 0
        }
        restartReceiver()
    }

    /// Stops and restarts streaming with `channelSettings`, for changes that
    /// need it.
    public func restartReceiver() {
        guard let receiver else { return }
        clampLNAStates()
        selfTest.receiverWillChange()
        signalCheck.receiverWillChange()
        noteChange("Receiver restarted: \(Self.describe(channelSettings))")
        stopProcessing()
        capture.resetDropCount()
        droppedSamples = 0
        // A gain send still running then has nothing older to send.
        gainSettingsBox.value = channelSettings
        do {
            try receiver.apply(channelSettings)
            errorMessage = nil
            if recordingProblem?.endedRecording == false { recordingProblem = nil }
        } catch {
            errorMessage = error.localizedDescription
            channelSettings = receiver.channelSettings
        }
        start(receiver)
    }

    // MARK: Recordings as a source

    /// Plays a SigMF recording through the same waterfall (D-04): the Phase 1
    /// gate compares a replayed WWV recording with the live spectrum.
    /// A raw IQ file (.cu8, .cs16, .cf32, WAV and so on) opens directly when
    /// a description was saved beside it earlier; otherwise the app asks for
    /// what the file cannot say (see `RawIQImport`).
    public func openRecording(url: URL) {
        close()
        #if canImport(Darwin)
        if url.startAccessingSecurityScopedResource() { securityScopedURL = url }
        #endif
        do {
            if RawIQImport.canImport(url) {
                if let recording = RawIQImport.existingRecording(for: url) {
                    try play(FileSource(recording: recording))
                } else {
                    pendingRawImport = RawImportDraft(url: url, description: try RawIQImport.describe(url))
                }
                return
            }
            try play(FileSource(url: url))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The user confirmed a raw file's description.
    public func finishRawImport(_ draft: RawImportDraft) {
        pendingRawImport = nil
        do {
            let opened = try RawIQImport.open(draft.url, description: draft.description, saveSidecar: draft.saveDescription)
            try play(FileSource(recording: opened.recording))
            if let saved = opened.savedSidecar {
                log("Saved the description of \(draft.url.lastPathComponent) as \(saved.lastPathComponent)")
            } else if let reason = opened.saveError {
                log("Could not save the description of \(draft.url.lastPathComponent): \(reason) It applies until the file is closed.")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func cancelRawImport() {
        pendingRawImport = nil
        close()
    }

    private func play(_ source: FileSource) throws {
        // A recording has one channel: with Tuner 2 still shown, nothing of it
        // would reach the screen, the sound or the decoders.
        if displayedChannel != 0 { displayedChannel = 0 }
        fileSource = source
        recordingAnchor = FileSource.recordingAnchor(startDate: source.recording.metadata.startDate, sampleRate: source.recording.sampleRate)
        sourceName = source.recording.name
        // The buffer keeps the receiver's resolution when the recording
        // names it (our cf32 recordings of 14-bit receivers fit int16),
        // otherwise the file's own format.
        let bits = ProfileMetadata.read(from: source.recording.metadata).receiver?.adcBits
        capture.setStorage(bits.map { SampleStorage.fitting(adcBits: $0) } ?? .fitting(datatype: source.recording.datatype))
        recordingAnnotations = RecordingAnnotations(metadata: source.recording.metadata, sampleCount: source.recording.sampleCount)
        savedBand = SavedBand.limits(of: source.recording.metadata)
        annotationBoxCache = nil
        joinedAnnotations = nil
        errorMessage = nil
        noteChange("Opened recording \(source.recording.name)")
        start(source)
        recordingSession = streamSession
        makeOverview(of: source.recording)
        source.play()
        updateSpeaker()
    }

    public func toggleFilePlayback() {
        guard let fileSource else { return }
        if let browse {
            // Held by the slider: what it does when let go.
            browse.playsOn.toggle()
            isPlayingFile = browse.playsOn
            return
        }
        if fileSource.status.isPlaying { fileSource.pause() } else { fileSource.play() }
    }

    /// Audio samples demodulated since launch, and how many were not silence.
    var audioTotals: (received: Int, audible: Int) { audioSink.totals() }
    /// Capture samples Listen passed over because it fell too far behind.
    var skippedSoundSamples: Int { soundPath.skippedSamples }
    /// How often the sound to the speakers broke since launch.
    var audioBreaks: Int { audioSink.input.breaks }

    /// Moves the open recording to a fraction (0 to 1) of its length. The
    /// waterfall marks where its lines carry on from there.
    public func seekFile(toFraction fraction: Double) {
        guard let fileSource else { return }
        abandonBrowsing()
        playsOnFrom = nil
        notePlaybackJump(fileSource.seek(toFraction: fraction), in: fileSource.recording)
        fileProgress = min(max(fraction, 0), 1)
    }

    /// Stop pressed: closes the source, and the app will not reopen it at
    /// the next launch.
    public func stop() {
        selfTest.stop(reason: "Stop was pressed.")
        signalCheck.cancel()
        saveSession()
        close()
        savedSource?.autoOpen = false
        saveSession()
    }

    /// Stops the source and releases the receiver.
    public func close() {
        abandonBrowsing()
        selfTest.receiverWillClose()
        signalCheck.receiverWillClose()
        // A retune still waiting to be logged goes in before the stop.
        if retuneSettleTask != nil {
            retuneSettleTask?.cancel()
            retuneSettleTask = nil
            log("Receiver: \(Self.describe(channelSettings))")
        }
        if let name = sourceName { log("Stopped \(name)") }
        if scanStatus.isRunning { scanning.stop(reason: "Stopped: the source closed.", returnToStart: false) }
        if isRecording { stopRecording() }
        stopProcessing()
        endCarriers()
        pendingCarrierSaves.removeAll()
        receiver?.close()
        receiver = nil
        openDevice = nil
        fileSource?.stop()
        fileSource = nil
        pendingPlaybackJump = nil
        recordingAnchor = nil
        recordingSession = nil
        overviewTask?.cancel()
        overview = nil
        recordingAnnotations = nil
        savedBand = nil
        annotationBoxCache = nil
        joinedAnnotations = nil
        sourceName = nil
        channelSettings = []
        captureCenter = nil
        captureRate = 0
        overloaded = false
        overloadChannels = []
        overloadSeen = [:]
        droppedSamples = 0
        streamStart = nil
        stallMessage = nil
        needsManualRestart = false
        restartAttempts = 0
        streamGeneration += 1
        updateSleepBlocker()
        capture.reset()
        sourceNumber += 1
        hasRawSignal = false
        if isRecordingAudio { stopAudioRecording() }
        audioSink.clearSpeakers()
        updateSpeaker()
        #if canImport(Darwin)
        securityScopedURL?.stopAccessingSecurityScopedResource()
        #endif
        securityScopedURL = nil
    }

    // MARK: Antennas

    public func refreshAntennas() {
        antennas = (try? profileStore.antennas()) ?? []
        guard let profile = receiver?.profile, let input = displayedSettings?.inputName else {
            activeAntenna = nil
            refreshCalibration()
            return
        }
        activeAntenna = try? profileStore.activeAntenna(receiverID: profile.id, inputName: input)
        refreshCalibration()
    }

    /// Puts an antenna on the displayed channel's input in one action (AN-03).
    public func switchAntenna(to antennaID: String) {
        guard let profile = receiver?.profile, let input = displayedSettings?.inputName else { return }
        do {
            try profileStore.switchAntenna(to: antennaID, receiverID: profile.id, inputName: input)
            refreshAntennas()
            capture.settingsChanged(channelSettings, antenna: activeAntenna)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveAntenna(_ antenna: AntennaProfile) {
        do {
            try profileStore.save(antenna)
            refreshAntennas()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Warnings about the analysis band against the antenna and the capture.
    public var analysisBandNotes: [String] {
        var notes: [String] = []
        let low: Double
        let high: Double
        switch analysisBand.mode {
        case .auto:
            guard let center = captureCenter, captureRate > 0 else { return [] }
            low = center - captureRate / 2
            high = center + captureRate / 2
        case .manual(let lower, let upper):
            low = lower
            high = upper
            let usable = activeProfile?.usableBandwidth(sampleRate: captureRate, modeName: displayedSettings?.modeName) ?? captureRate
            if case .failure(let problem) = analysisBand.resolve(sampleRate: captureRate, sampleCount: 1, centerFrequency: captureCenter,
                                                                  usableBandwidth: usable) {
                notes.append(problem.description)
            } else if case .success(let resolved) = analysisBand.resolve(sampleRate: captureRate, sampleCount: 1,
                                                                          centerFrequency: captureCenter, usableBandwidth: usable) {
                notes += resolved.notes
            }
        }
        if high > low, let warning = activeAntenna?.warning(for: FrequencyRange(lowerHz: low, upperHz: high)) {
            notes.append(warning.description)
        }
        return notes
    }

    // MARK: Recording

    /// Starts recording the displayed channel now.
    public func startRecording() {
        selfTest.stop(reason: "a recording was started.")
        signalCheck.cancel()
        guard let context = recordingContext() else { return }
        do {
            let url = try newRecordingURL()
            guard hasRoomToRecord(at: url) else { return }
            try capture.startRecording(baseURL: url, context: context, channel: displayedChannel, fromBufferSeconds: nil)
            log("IQ recording started: \(url.lastPathComponent)")
            isRecording = true
            recordingProblem = nil
            lastRecording = url
            savedRecording = nil
        } catch {
            recordingFailed(error.localizedDescription)
        }
    }

    /// The span an I/Q recording covers, such as "868.368 to 870.368 MHz":
    /// everything the displayed channel captures. Nil with no receiver open.
    public var recordedSpan: String? {
        guard receiver != nil, let settings = displayedSettings else { return nil }
        let half = settings.sampleRate / 2
        let mhz = { (hertz: Double) -> String in String(format: "%.3f", hertz / 1e6) }
        return mhz(settings.centerFrequencyHz - half) + " to " + mhz(settings.centerFrequencyHz + half) + " MHz"
    }

    /// Saves the last `seconds` from the rolling buffer and keeps recording.
    /// The buffered part is written off the main thread (a long buffer is
    /// gigabytes); the recording counts as started straight away.
    public func recordFromBuffer(seconds: Double) {
        selfTest.stop(reason: "a recording was started.")
        signalCheck.cancel()
        guard let context = recordingContext() else { return }
        let url: URL
        do {
            url = try newRecordingURL()
        } catch {
            recordingFailed(error.localizedDescription)
            return
        }
        guard hasRoomToRecord(at: url, bufferedSeconds: seconds) else { return }
        log("IQ recording started with the last \(Int(seconds)) s: \(url.lastPathComponent)")
        isRecording = true
        recordingProblem = nil
        let previous = lastRecording
        lastRecording = url
        savedRecording = nil
        let capture = self.capture, channel = displayedChannel
        // Noted here, so that a stop counts however late the writing begins.
        let start = capture.announceRecording(channel: channel)
        recordingStart = Task { [weak self] in
            let error = await Task.detached(priority: .userInitiated) { () -> Error? in
                do {
                    try capture.startRecording(baseURL: url, context: context, channel: channel, fromBufferSeconds: seconds,
                                               announced: start)
                    return nil
                } catch {
                    return error
                }
            }.value
            guard let self else { return }
            self.recordingStart = nil
            guard let error else { return }
            // Refused outright, or stopped by a retune while the buffer was
            // written: then what came before is kept.
            let kept = Self.recordingFiles(url).contains { FileManager.default.fileExists(atPath: $0.path) }
            let reason = error.localizedDescription
            self.recordingFailed(kept ? "Recording stopped: \(reason)" : reason, ended: kept)
            guard self.lastRecording == url else { return }
            self.isRecording = false
            if kept { self.savedRecording = url } else { self.lastRecording = previous }
        }
    }

    public func stopRecording() {
        let waiting = capture.recordingBacklog()
        let finish = capture.endRecording()
        var pending = recordingStart
        if waiting > 0.25 {
            // A slow disk still has some to write: not on the main thread.
            let start = pending
            pending = Task { [weak self] in
                await start?.value
                let failure = await onDiskThread { () -> Error? in
                    do { try finish(); return nil } catch { return error }
                }
                if let failure { self?.errorMessage = failure.localizedDescription }
            }
        } else {
            do {
                try finish()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if isRecording {
            log(String(format: "IQ recording stopped after %.1f s", recordingSeconds))
            let saved = lastRecording
            if let pending {
                // Still writing: note the file once it is whole.
                Task { [weak self] in
                    await pending.value
                    guard let self, !self.isRecording else { return }
                    // Nothing to note when it was refused after all.
                    guard let saved, FileManager.default.fileExists(atPath: Self.recordingFiles(saved)[0].path) else { return }
                    self.savedRecording = saved
                }
            } else {
                savedRecording = saved
            }
        }
        isRecording = false
        recordingSeconds = 0
    }

    /// Notes a recording that could not start, or that ended by itself.
    func recordingFailed(_ message: String, ended: Bool = false) {
        errorMessage = message
        recordingProblem = RecordingProblem(message: message, endedRecording: ended)
        log(ended ? message : "Recording not started: \(message)")
    }

    func recordingContext() -> RecordingContext? {
        guard let receiver, let settings = displayedSettings else {
            recordingFailed("Recording needs a receiver. To keep part of a recording, use the recording itself.")
            return nil
        }
        var context = RecordingContext(receiver: calibratedProfile(receiver.profile), settings: settings, antenna: activeAntenna,
                                       chain: activeChain, levelCalibration: activeLevelCalibration)
        context.policy = privacyPolicy
        return context
    }

    /// `centerFrequency` names the signal when it isn't the displayed
    /// receiver's, such as one from a recording, and `date` is when it was
    /// received when that isn't now.
    func newRecordingURL(prefix: String = "rec", centerFrequency: Double? = nil, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: checkedRecordingsDirectory(), withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let frequency = (centerFrequency ?? displayedSettings?.centerFrequencyHz ?? captureCenter).map { String(format: "%.0fkHz", $0 / 1e3) } ?? "unknown"
        let base = "\(prefix)_\(formatter.string(from: date))_\(frequency)"
        // Names go by the second: a second recording in the same second
        // gets its own name rather than writing over the first.
        var url = recordingsDirectory.appendingPathComponent(base)
        var number = 2
        while Self.recordingFiles(url).contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            url = recordingsDirectory.appendingPathComponent("\(base)-\(number)")
            number += 1
        }
        return url
    }

    // MARK: Display

    public var displayedSettings: ReceiverSettings? {
        channelSettings.indices.contains(displayedChannel) ? channelSettings[displayedChannel] : channelSettings.first
    }

    /// The shown tuner's settings as the receiver has them: a gain change
    /// counts once the receiver has taken it, not when it was asked for, so
    /// the waterfall's mark lands where the levels change.
    var appliedDisplayedSettings: ReceiverSettings? {
        guard let applied = receiver?.channelSettings, applied.count == channelSettings.count,
              applied.indices.contains(displayedChannel) else { return displayedSettings }
        return applied[displayedChannel]
    }

    /// The settings of `channel`, or nil when there is no such channel (as
    /// after Stop). Views read through this so a stale index cannot crash.
    public func settings(forChannel channel: Int) -> ReceiverSettings? {
        channelSettings.indices.contains(channel) ? channelSettings[channel] : nil
    }

    /// Changes one channel's settings if it still exists, then applies them
    /// (or restarts the stream when `restart` is set).
    public func updateSettings(forChannel channel: Int, restart: Bool = false, _ change: (inout ReceiverSettings) -> Void) {
        guard channelSettings.indices.contains(channel) else { return }
        change(&channelSettings[channel])
        if restart { restartReceiver() } else { applyReceiverSettings() }
    }

    /// Clears the waterfall, for example after a retune.
    public func resetDisplay() {
        history.removeAll()
        spectrum = []
        spectrumDetail = nil
        peakHold.reset()
        detailPeakHold.reset()
        displayGeneration += 1
        linesSinceReset = 0
        clearMarkerReadings()
    }

    // MARK: Bands and stepping

    /// Clean spectrum across the displayed channel: the receiver profile's
    /// usable bandwidth at the current sample rate.
    public var usableWidth: Double {
        guard let settings = displayedSettings else { return captureRate }
        return activeProfile?.usableBandwidth(sampleRate: settings.sampleRate, modeName: settings.modeName) ?? settings.sampleRate
    }

    /// The band the displayed center frequency is in, if any.
    public var currentBand: BandPreset? {
        guard let center = displayedSettings?.centerFrequencyHz else { return nil }
        return BandPlan.band(containing: center, userBands: userBands)
    }

    /// Tunes to a band; when listening, moves the VFO there too and picks the
    /// band's usual mode.
    public func tune(toBand band: BandPreset) {
        noteRecentBand(band)
        let center = BandPlan.tuningCenter(for: band, usableWidth: usableWidth,
                                           captureWidth: displayedSettings?.sampleRate ?? captureRate)
        tune(to: center)
        // Not when the retune was refused, or only ended a self-test, which
        // puts the user's own tuning back: the VFO belongs to that.
        if audio.enabled, displayedSettings?.centerFrequencyHz == center {
            if let mode = band.mode { setDemodMode(mode) }
            setVFO(band.widthHz <= usableWidth ? band.centerHz : center)
        }
    }

    /// The bands last picked, newest first, that still exist (a removed
    /// user band drops out).
    public var recentBands: [BandPreset] {
        recentBandIDs.compactMap { BandPlan.band(withID: $0, userBands: userBands) }
    }

    /// Whether the open receiver can tune any part of `band`. True when no
    /// receiver is open, so the menu is not all grey before one starts.
    public func canTune(_ band: BandPreset) -> Bool {
        BandPlan.isTunable(band, ranges: activeProfile?.frequencyRanges ?? [])
    }

    func noteRecentBand(_ band: BandPreset) {
        recentBandIDs.removeAll { $0 == band.id }
        recentBandIDs.insert(band.id, at: 0)
        if recentBandIDs.count > Self.recentBandLimit { recentBandIDs.removeLast(recentBandIDs.count - Self.recentBandLimit) }
        scheduleSave()
    }

    /// Steps the receiver up (+1) or down (-1) by one usable bandwidth, so
    /// consecutive steps tile the spectrum without gaps.
    public func stepBand(_ direction: Int) {
        slideTuner(by: Double(direction) * usableWidth)
    }

    /// Moves the receiver's center frequency; the VFO keeps its frequency
    /// while it stays inside the clean span, otherwise it moves along
    /// (`vfoAfterSlide`).
    public func slideTuner(by hertz: Double) {
        guard let center = displayedSettings?.centerFrequencyHz, hertz != 0 else { return }
        var target = center + hertz
        if let profile = activeProfile, let low = profile.frequencyRanges.map(\.lowerHz).min(),
           let high = profile.frequencyRanges.map(\.upperHz).max() {
            target = min(max(target, low), high)
        }
        // Read before the retune, which may move a VFO it leaves behind.
        let vfo = audio.demod.vfoFrequency
        tune(to: target)
        // Only when the retune was accepted (a refused one leaves the VFO).
        // With Receiver follows Listen on, the retune already carried it.
        if audio.enabled && displayedSettings?.centerFrequencyHz == target && !followsListenNow {
            let moved = vfoAfterSlide(vfo, shift: target - center)
            if moved != vfo { setVFO(moved) }
        }
    }

    /// Saves the displayed span as a band in the user's list.
    public func saveCurrentAsBand(named name: String) {
        guard let center = displayedSettings?.centerFrequencyHz else { return }
        let width = usableWidth
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        var band = BandPreset(trimmed.isEmpty ? FrequencyFormatting.string(hertz: center) : trimmed, group: "Mine",
                              lowerMHz: (center - width / 2) / 1e6, upperMHz: (center + width / 2) / 1e6)
        band.mode = audio.enabled && audio.digital == nil ? audio.demod.mode : nil
        userBands.removeAll { $0.name == band.name }
        userBands.append(band)
        scheduleSave()
    }

    public func removeUserBand(_ band: BandPreset) {
        userBands.removeAll { $0.id == band.id }
        scheduleSave()
    }

    // MARK: Session

    /// Saves the session half a second after the last change, so a crash
    /// loses at most that much.
    func scheduleSave() {
        guard !restoring, sessionURL != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveSession()
        }
    }

    public func saveSession() {
        // The self-test's own settings are not the user's: the file keeps
        // the settings from before it until they are back.
        guard !selfTest.isRunning else { return }
        saveCarrierMemory()
        guard let sessionURL else { return }
        if receiver != nil {
            savedSource?.channelSettings = channelSettings
            savedSource?.displayedChannel = displayedChannel
            if channelSettings.count > 1 {
                savedSource?.firstTuner = channelSettings[0]
                savedSource?.secondTuner = channelSettings[1]
            }
        }
        var audio = audio
        audio.demod.squelchDB = effectiveSquelchDB
        // The analysis band, background zones and markers belong to analyses
        // (File > Save Analysis), not to every launch.
        var state = SessionState(source: savedSource, waterfall: waterfall, analysisBand: nil, audio: audio,
                                 userBands: userBands, visibleTimers: Array(visibleTimers),
                                 spectrumFraction: spectrumFraction, keepAwake: keepAwakeWhileStreaming,
                                 collapsedSections: collapsedSections.map(\.rawValue).sorted())
        var history = historySettings
        history.backgroundZones = []
        state.history = history
        state.askToSaveAnalysisOnQuit = askToSaveAnalysisOnQuit
        state.lastAnalysis = lastAnalysisFile
        state.declinedAnalysis = declinedAnalysis
        state.recentBands = recentBandIDs
        state.sidebarTab = sidebarTab.rawValue
        do {
            try FileManager.default.createDirectory(at: sessionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: sessionURL, options: .atomic)
        } catch {
            // Not worth interrupting the user for; the next change tries again.
        }
    }

    /// Remembers `settings` as the last ones used with the receiver, open or
    /// not (the self-test puts back what was there before it).
    func rememberReceiverSettings(_ settings: [ReceiverSettings], channel: Int) {
        savedSource?.channelSettings = settings
        savedSource?.displayedChannel = channel
    }

    private func restoreSession() {
        guard let sessionURL, let data = try? Data(contentsOf: sessionURL),
              let state = try? JSONDecoder().decode(SessionState.self, from: data) else { return }
        restoring = true
        defer { restoring = false }
        if let saved = state.waterfall { waterfall = saved }
        // Session files written before analyses existed held the analysis
        // band and background zones: they are read once (and land in the
        // quit snapshot), and not written to the session file again.
        if let saved = state.analysisBand { analysisBand = saved }
        if let saved = state.history { historySettings = saved }
        if var saved = state.audio {
            // Start quiet: audio comes on when the user turns it on.
            saved.enabled = false
            audio = saved
        }
        savedSource = state.source
        if let saved = state.userBands { userBands = saved }
        if let saved = state.recentBands { recentBandIDs = Array(saved.prefix(Self.recentBandLimit)) }
        if let saved = state.visibleTimers { visibleTimers = Set(saved) }
        if let saved = state.spectrumFraction { spectrumFraction = saved }
        if let saved = state.keepAwake { keepAwakeWhileStreaming = saved }
        if let saved = state.collapsedSections { collapsedSections = Set(saved.compactMap(SidebarSection.init(rawValue:))) }
        if let saved = state.sidebarTab.flatMap(SidebarTab.init(rawValue:)) { sidebarTab = saved }
        if let saved = state.askToSaveAnalysisOnQuit { askToSaveAnalysisOnQuit = saved }
        lastAnalysisFile = state.lastAnalysis
        declinedAnalysis = state.declinedAnalysis
    }

    // MARK: Audio

    /// Moves the VFO (what is heard), without retuning the receiver.
    public func setVFO(_ frequency: Double) {
        audio.demod.vfoFrequency = frequency
        followListen()
    }

    /// Changes the mode and restores the filter width last used with it.
    public func setDemodMode(_ mode: DemodMode) { setListenMode(.analog(mode)) }

    /// Changes the mode, analog or digital. Picking either kind ends the other.
    public func setListenMode(_ mode: ListenMode) {
        guard mode != audio.mode else { return }
        var settings = audio
        settings.setMode(mode)
        audio = settings
        // A silent digital mode leaves nothing more to record.
        if let digital = audio.digital, digital.isSilent, isRecordingAudio { stopAudioRecording() }
    }

    public func setFilterWidth(_ hertz: Double) {
        guard audio.digital == nil else { return }
        let range = audio.demod.mode.bandwidthRange
        audio.demod.bandwidth = min(max(hertz, range.lowerBound), range.upperBound)
    }

    /// Turns listening on, putting the VFO in the middle of the capture if it
    /// is outside it.
    public func setAudioEnabled(_ enabled: Bool) {
        if enabled, let center = captureCenter ?? displayedSettings?.centerFrequencyHz {
            let rate = captureRate > 0 ? captureRate : (displayedSettings?.sampleRate ?? 0)
            if abs(audio.demod.vfoFrequency - center) >= rate / 2 { audio.demod.vfoFrequency = center }
        }
        audio.enabled = enabled
        if !enabled && isRecordingAudio { stopAudioRecording() }
    }

    /// Why nothing is heard at the VFO because of the privacy policy, or
    /// nil. A recording with no known frequency is not held back.
    public var listeningBlock: PrivacyBlock? {
        guard captureRate == 0 || captureCenter != nil else { return nil }
        return audio.demod.privacyBlock(privacyPolicy)
    }

    /// Starts writing the audio to a WAV file in Recordings/Audio.
    public func startAudioRecording() {
        // Before the check: it puts the user's own listening frequency back.
        selfTest.stop(reason: "an audio recording was started.")
        signalCheck.cancel()
        if let block = listeningBlock {
            errorMessage = block.localizedDescription
            return
        }
        if let digital = audio.digital, digital.isSilent {
            errorMessage = "\(digital.name) makes no sound to record. Pick another mode first."
            return
        }
        do {
            checkSaveFolder()
            let directory = recordingsDirectory.appendingPathComponent("Audio", isDirectory: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            let name = String(format: "audio_%@_%.3fkHz_%@.wav", formatter.string(from: Date()),
                              audio.demod.vfoFrequency / 1e3, audio.mode.name)
            var url = directory.appendingPathComponent(name)
            var number = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent(name.replacingOccurrences(of: ".wav", with: "-\(number).wav"))
                number += 1
            }
            try audioSink.startFile(url: url, sampleRate: 48_000)
            if !audio.enabled { setAudioEnabled(true) }
            isRecordingAudio = true
            lastAudioRecording = url
            log("Audio recording started: \(url.lastPathComponent)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func stopAudioRecording() {
        do {
            try audioSink.stopFile()
        } catch {
            errorMessage = error.localizedDescription
        }
        if isRecordingAudio {
            log(String(format: "Audio recording stopped after %.1f s", audioRecordingSeconds))
            if let lastAudioRecording { offerSaveFolder(for: lastAudioRecording) }
        }
        isRecordingAudio = false
        audioRecordingSeconds = 0
    }

    private func updateSpeaker() {
        #if canImport(AVFoundation)
        let wanted = audio.enabled && audio.output == .speakers && sourceName != nil
        if wanted {
            audioSink.input.gain = StereoGain(left: audio.speakerGain, right: audio.speakerGain)
            if speaker == nil {
                let output = SpeakerOutput(mixer: soundMixer)
                do {
                    try output.start()
                    speaker = output
                } catch {
                    errorMessage = "Audio output: \(error.localizedDescription)"
                }
            }
        } else if let speaker {
            speaker.stop()
            audioSink.clearSpeakers()
            self.speaker = nil
        }
        #endif
    }

    /// Gives the sound thread what to listen to, or stops it.
    func updateSound() {
        var demod = demodForSound()
        // A digital mode's carrier has no access tone.
        if audio.digital != nil { demod.toneSquelchHz = nil }
        soundPath.update(audio.enabled ? SoundSettings(tuner: displayedChannel, demod: demod, toSpeakers: audio.output == .speakers,
                                                       muted: audio.digital?.isSilent ?? false, policy: privacyPolicy,
                                                       blankerDB: audio.blankerInUse, automaticNotch: audio.notchInUse,
                                                       notches: notches.bands) : nil)
    }

    // MARK: Stall watchdog

    /// Called from the status timer: restarts a receiver whose samples have
    /// stopped coming, a few times, then asks for a manual restart.
    private func checkStall() {
        guard let receiver, processingTask != nil, !isRecovering else { return }
        // The receiver said what went wrong (the SDRplay service stopped
        // answering, or it was unplugged): its message stands, and restarting
        // only adds tries and log lines that can't succeed.
        if case .failed = receiver.state {
            if !needsManualRestart {
                needsManualRestart = true
                stallMessage = nil
                log("Stall: the receiver failed; no automatic restart")
            }
            return
        }
        let silent = capture.secondsSinceLastBlock()
        if silent < Self.stallTimeout {
            if stallMessage != nil && silent < 1 {
                stallMessage = nil
                log("Samples flowing again")
            }
            // After 30 s of steady samples the restart budget is renewed.
            if restartAttempts > 0 {
                let now = ContinuousClock.now
                if let since = healthySince {
                    if now - since > .seconds(30) {
                        restartAttempts = 0
                        healthySince = nil
                    }
                } else {
                    healthySince = now
                }
            }
            return
        }
        healthySince = nil
        guard !needsManualRestart, ContinuousClock.now >= nextRecoveryAt else { return }
        if restartAttempts < Self.automaticRestarts {
            restartAttempts += 1
            // Waits of 3, 6, 12 s between tries, so a sick service is not hammered.
            nextRecoveryAt = ContinuousClock.now + .seconds(Self.stallTimeout * Double(1 << (restartAttempts - 1)))
            stallMessage = "Receiver stalled, restarting (try \(restartAttempts) of \(Self.automaticRestarts))…"
            if restartAttempts == 1 {
                log(String(format: "Stall: no samples for %.1f s; restarting the stream (try 1 of %d)", silent, Self.automaticRestarts))
                recoverReceiver()
            } else {
                // The stream restart did not help: release the receiver, reset
                // the driver's service connection and open it again.
                log(String(format: "Stall: no samples for %.1f s; reopening the receiver (try %d of %d)",
                           silent, restartAttempts, Self.automaticRestarts))
                reopenReceiver()
            }
        } else {
            stallMessage = "The receiver stopped sending samples."
            needsManualRestart = true
            log("Stall: automatic restarts used up; waiting for Restart")
        }
    }

    /// The Restart button: tries again after the automatic restarts gave up.
    public func restartAfterStall() {
        needsManualRestart = false
        restartAttempts = 0
        stallMessage = "Restarting the receiver…"
        log("Restart pressed")
        reopenReceiver()
    }

    /// Closes the receiver off the main thread, resets its driver's
    /// connection, and opens it again with the same settings.
    private func reopenReceiver() {
        guard let device = openDevice, let receiver else { return }
        let settings = channelSettings
        let channel = displayedChannel
        let attempts = restartAttempts
        isRecovering = true
        processingTask?.cancel()
        processingTask = nil
        self.receiver = nil
        let box = SourceBox(receiver)
        let driver = drivers.first { $0.name == device.driverName }
        let generation = streamGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            box.receiver.close()
            let problem = Self.resetDriver(driver)
            try? await Task.sleep(for: .seconds(1))
            await self?.finishReopen(device: device, settings: settings, channel: channel,
                                     attempts: attempts, problem: problem, generation: generation)
        }
    }

    private nonisolated static func resetDriver(_ driver: (any ReceiverDriver)?) -> String? {
        do {
            try driver?.resetConnection()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func finishReopen(device: ReceiverDeviceInfo, settings: [ReceiverSettings], channel: Int,
                              attempts: Int, problem: String?, generation: Int) {
        isRecovering = false
        // Stop was pressed, or another source opened, in the meantime.
        guard generation == streamGeneration else { return }
        if let problem { log("Driver reset failed: \(problem)") }
        scanReceivers()
        let devices = catalog.flatMap(\.devices)
        let match = devices.first { $0 == device }
            ?? devices.first { $0.driverName == device.driverName && $0.name == device.name && $0.profileID == device.profileID }
        guard let match else {
            close()
            if let problem {
                // The driver said why (for SDRplay, a service that stopped
                // answering, with how to restart it): that, not "unplugged".
                log("Reopen: \(device.name) could not be reopened")
                errorMessage = problem
            } else {
                log("Reopen: \(device.name) is not attached")
                errorMessage = "\(device.name) is not responding or not attached. Plug it back in, then choose it from the Source menu."
            }
            return
        }
        open(match, settings: settings)
        guard receiver != nil else {
            log("Reopen failed: \(errorMessage ?? "unknown error")")
            return
        }
        restartAttempts = attempts
        if channelSettings.indices.contains(channel) { displayedChannel = channel }
        stallMessage = nil
        log("Reopened \(match.name)")
    }

    // MARK: Sleep and wake

    /// The Mac is about to sleep: release the receiver cleanly, since USB
    /// devices and the SDRplay service do not survive sleep with a stream
    /// running. It is reopened on wake.
    public func systemWillSleep() {
        selfTest.macWillSleep()
        signalCheck.cancel()
        guard let device = openDevice, receiver != nil else {
            log("System going to sleep")
            return
        }
        resumeAfterWake = (device, channelSettings, displayedChannel)
        log("System going to sleep: releasing \(device.name)")
        close()
    }

    /// The Mac woke: reset the driver's connection and reopen the receiver
    /// that was streaming before the sleep.
    public func systemDidWake() {
        selfTest.macDidWake()
        guard let resume = resumeAfterWake else {
            log("System woke")
            return
        }
        resumeAfterWake = nil
        log("System woke: reopening \(resume.device.name)")
        let driver = drivers.first { $0.name == resume.device.driverName }
        isRecovering = true
        let generation = streamGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            // USB devices take a moment to come back after wake.
            try? await Task.sleep(for: .seconds(2))
            let problem = Self.resetDriver(driver)
            await self?.finishReopen(device: resume.device, settings: resume.settings, channel: resume.channel,
                                     attempts: 0, problem: problem, generation: generation)
        }
    }

    /// The screens slept or locked. Streaming carries on; just note it.
    public func screensDidSleep() {
        log("Screens slept or locked")
    }

    /// The screens woke: if the receiver gave up while they were off, try
    /// again once without waiting for Restart.
    public func screensDidWake() {
        log("Screens woke")
        // Redraw every waterfall row: the GPU may have dropped what it held.
        displayGeneration += 1
        if needsManualRestart { restartAfterStall() }
    }

    func updateSleepBlocker() {
        let streaming = keepAwakeWhileStreaming && receiver != nil
        sleepBlocker.set(streaming || monitoring.wantsAwake || selfTest.isRunning, reason: "open-SIGINT-station is streaming or monitoring")
    }

    /// Stops and restarts the receiver's stream off the main thread, since a
    /// hung driver can take a while to let go.
    private func recoverReceiver() {
        guard let receiver else { return }
        isRecovering = true
        processingTask?.cancel()
        processingTask = nil
        let generation = streamGeneration
        let box = SourceBox(receiver)
        Task.detached(priority: .userInitiated) { [weak self] in
            box.receiver.stop()
            let queue = BlockQueue()
            box.receiver.deliver(to: queue)
            await self?.finishRecovery(box, queue: queue, generation: generation)
        }
    }

    private func finishRecovery(_ box: SourceBox, queue: BlockQueue, generation: Int) {
        isRecovering = false
        guard generation == streamGeneration, let receiver, receiver === box.receiver else {
            box.receiver.stop()
            return
        }
        capture.resetDropCount()
        droppedSamples = 0
        start(receiver, queue: queue)
    }

    // MARK: Processing

    private func start(_ source: any SignalSource, queue existing: BlockQueue? = nil) {
        // A stream started (by hand, after a stall, or again after the Mac
        // woke) shows live lines: a view left scrolled back looked like a
        // waterfall that had stopped.
        goLive()
        resetDisplay()
        beginHistorySession()
        let queue = existing ?? BlockQueue()
        if existing == nil { source.deliver(to: queue) }
        let settingsBox = self.settingsBox
        let detailBox = self.detailBox
        let capture = self.capture
        let streamNumber = capture.beginStream()
        let channelBox = self.channelBox
        let audioBox = self.audioBox
        let zoomFeed = listenZoom.feed
        let zoomTiming = listenZoom.timing
        let blockTimes = displayProbe.blocks
        settingsBox.value = waterfall
        audioBox.value = audio
        capture.markAlive()
        streamStart = Date()
        updateSleepBlocker()
        statusTask?.cancel()
        let mailbox = RowMailbox()
        rowMailbox = mailbox
        let beforeDisplayBlock = self.beforeDisplayBlock

        processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Every tuner's samples go into its ring as they arrive, on a
            // thread that does nothing else (SampleIntake), so the ring, recordings and
            // decoders never lose samples because the screen work below fell
            // behind. The screen work takes blocks from its own short queue:
            // when it lags, it skips blocks instead.
            let (display, feed) = AsyncStream.makeStream(of: IQBlock.self,
                                                         bufferingPolicy: .bufferingNewest(Self.displayBacklog))
            let intake = SampleIntake(queue: queue, engine: capture, stream: streamNumber, taken: { block in
                blockTimes.arrived()
                feed.yield(block)
            }, ended: { feed.finish() })
            // Stopping the screen work (cancelling this task) ends the
            // display queue, which stops the intake at once.
            feed.onTermination = { _ in intake.stop() }
            defer { intake.stop() }
            // Only a recording played faster than real time is held to the
            // clock; live lines go by samples alone.
            let file = source as? FileSource
            func lineConfig() -> SpectrumLineMaker.Config {
                var config = settingsBox.value.lineConfig
                config.paceToClock = (file?.speed ?? 1) > 1
                return config
            }
            let lines = SpectrumLineMaker(config: lineConfig())
            let detail = ZoomDetailMaker()
            var lastChannel = channelBox.value
            // Listen Zoom draws a channel of its own around the VFO. The
            // sound doesn't pass through here (SoundPath), so it doesn't
            // skip when this loop does.
            var zoomAnalyzer: VFOZoomAnalyzer?
            var zoomChannel: ChannelTap?
            // Where the next block of the shown tuner should start, to count
            // blocks the screen work skipped (timing readout).
            var expectedStart: Int?

            for await block in display {
                beforeDisplayBlock?()
                let channel = channelBox.value
                if channel != lastChannel {
                    lastChannel = channel
                    lines.reset()
                    detail.reset()
                }
                guard block.channel == channel else { continue }

                let listening = audioBox.value
                let skipped = expectedStart.map { block.startIndex != $0 } ?? false
                expectedStart = block.startIndex + block.count
                if listening.enabled, zoomFeed.wanted {
                    let workStart = DispatchTime.now().uptimeNanoseconds
                    var zoomLines = 0
                    let vfo = listening.demod.vfoFrequency
                    let span = zoomFeed.span(for: listening.demod, sampleRate: block.sampleRate)
                    let shape = ListenChannelShape(mode: listening.demod.mode, zoomSpan: span, captureRate: block.sampleRate)
                    if let chunk = ChannelTap.follow(&zoomChannel, block: block, frequency: vfo, shape: shape) {
                        let zoom = zoomAnalyzer ?? VFOZoomAnalyzer()
                        zoomAnalyzer = zoom
                        // The zoom works on a channel already narrowed around
                        // the VFO: give it the real capture's edges so what
                        // lies beyond them is blanked, not shown wrapped
                        // around from the far edge.
                        let capture = block.centerFrequency.map { ($0 - block.sampleRate / 2) ... ($0 + block.sampleRate / 2) }
                        for row in zoom.process(chunk.block, vfo: vfo, span: span, capture: capture) {
                            // A recording comes evenly already, or faster
                            // than real time.
                            if file == nil {
                                let end = Double(block.startIndex + block.count) / block.sampleRate
                                zoomFeed.append(row, time: end - zoom.secondsSinceLine)
                            } else {
                                zoomFeed.append(row)
                            }
                            zoomLines += 1
                        }
                    }
                    let seconds = Double(DispatchTime.now().uptimeNanoseconds - workStart) / 1e9
                    zoomTiming.block(dropped: skipped, work: seconds, lines: zoomLines)
                } else if zoomAnalyzer != nil {
                    zoomAnalyzer = nil
                    zoomChannel = nil
                }

                let config = lineConfig()
                lines.update(config)
                for row in detail.addDetail(to: lines.process(block), block: block, visible: detailBox.value, config: config) {
                    // Never wait for the main actor here: while it is busy the
                    // stream would back up and the receiver drop samples.
                    if mailbox.post(row) {
                        Task { @MainActor [weak self] in self?.drainRows(from: mailbox) }
                    }
                }
            }
            await self?.streamEnded()
        }

        statusTask = Task { [weak self] in
            // The S meter every time, the rest every other time.
            var full = true
            while !Task.isCancelled {
                if full { self?.refreshStatus() }
                full.toggle()
                self?.refreshSMeter()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Blocks the screen work may fall behind by before it skips some
    /// (the ring has every block regardless).
    nonisolated static let displayBacklog = 16

    private func stopProcessing() {
        streamGeneration += 1
        isRecovering = false
        processingTask?.cancel()
        stopSMeter()
        processingTask = nil
        rowMailbox = RowMailbox()
        linePacer.reset()
        releaseTask?.cancel()
        releaseTask = nil
        statusTask?.cancel()
        statusTask = nil
        receiver?.stop()
        fileSource?.stop()
        // Nothing the old stream still holds gets into the buffer.
        capture.beginStream()
    }

    /// Takes the lines the processing task has left since the last drain.
    private func drainRows(from mailbox: RowMailbox) {
        var rows = mailbox.take()
        // Lines from a stream that has since been stopped are not wanted.
        guard mailbox === rowMailbox else { return }
        // Fallen behind (a large FFT on a busy main thread): show the newest
        // lines and skip older display lines, rather than spend longer
        // catching up and fall further behind. The raw IQ is all kept.
        if rows.count > Self.drainLimit {
            skippedDisplayLines += rows.count - Self.drainLimit
            rows.removeFirst(rows.count - Self.drainLimit)
        }
        for row in rows { pace(row) }
        releaseLines()
    }

    private static func lineClock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// Puts a live line in line to be shown when its turn comes.
    private func pace(_ row: WaterfallRow) {
        // A recording comes evenly already, or faster than real time, and a
        // scan should not wait on its way from step to step.
        let evenly = fileSource == nil && !scanStatus.isRunning && row.sampleRate > 0
        // After a retune the first line shows at once, after the old ones.
        guard evenly, row.centerFrequency == captureCenter, row.sampleRate == captureRate else {
            show(linePacer.takeAll())
            if row.sampleRate != captureRate { linePacer.reset() }
            show([row])
            return
        }
        linePacer.add(row, time: Double(row.sampleIndex) / row.sampleRate, now: Self.lineClock())
    }

    /// Shows the lines whose time has come, and comes back for the next.
    private func releaseLines() {
        releaseTask?.cancel()
        releaseTask = nil
        show(linePacer.take(now: Self.lineClock()))
        guard let due = linePacer.nextDue else { return }
        let wait = max(due - Self.lineClock(), 0)
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: .milliseconds(1))
            guard !Task.isCancelled else { return }
            self?.releaseLines()
        }
    }

    private func show(_ rows: [WaterfallRow]) {
        guard !rows.isEmpty else { return }
        displayProbe.lines.arrived()
        for row in rows { receive(row) }
    }

    /// Takes a new waterfall line (from the processing task, via the mailbox).
    func receive(_ row: WaterfallRow) {
        guard isWanted(row) else { return }
        if row.centerFrequency != captureCenter || row.sampleRate != captureRate {
            // A retune or rate change: the old lines are on another axis.
            let first = captureRate == 0
            captureCenter = row.centerFrequency
            captureRate = row.sampleRate
            if first {
                viewport = FrequencyViewport(centerFrequency: row.centerFrequency ?? 0, sampleRate: row.sampleRate)
                zoomHistory = []
            } else {
                followRetune(centerFrequency: row.centerFrequency ?? 0, sampleRate: row.sampleRate)
            }
            applyPendingAnalysisView()
            resetDisplay()
            // The receiver's own lines move with the tuning.
            updateSound()
            // Another part of the spectrum: fit its levels soon, without a jump.
            lineRange.restart(jump: false)
            detailRange.restart(jump: false)
        }
        linesShown &+= 1
        history.append(row)
        updateDetail(row)
        appendHistoryLine(row)
        monitorLine(row)
        scanning.receive(row)
        spectrum = row.powerDB
        updateMarkerReadings()
        if waterfall.showPeakHold { peakHold.update(with: row.powerDB) }
        if waterfall.autoScale, let fitted = Self.fittedScale(row.powerDB, span: viewport.span, savedBand: savedBand) {
            // Straight there after a change that moves every level, closely
            // after a retune, else steady (AutoRange).
            if autoRangeSnap {
                lineRange.restart(jump: true)
                if let detail = row.detail, let fine = Self.fittedScale(detail.powerDB, span: detail.span, savedBand: savedBand) {
                    detailRange.restart(jump: true)
                    _ = detailRange.follow(fine, seconds: secondsPerLine)
                }
                autoRangeSnap = false
            }
            let line = lineRange.follow(fitted, seconds: secondsPerLine)
            let eased = row.detail == nil ? line : detailScale ?? line
            // Skip tiny changes so the view does not redraw for nothing.
            if abs(eased.floorDB - waterfall.scale.floorDB) > 0.05 || abs(eased.ceilingDB - waterfall.scale.ceilingDB) > 0.05 {
                waterfall.scale = eased
            }
        }
    }

    /// Shows other lines than the ones that came: `displayHistory` has been
    /// changed. `top` is the newest with every bin, for the spectrum.
    func showChangedHistory(top: WaterfallRow?) {
        // The full-resolution rows belong to the lines before.
        history.removeAll()
        if let top, top.centerFrequency == captureCenter, top.sampleRate == captureRate {
            spectrum = top.powerDB
            spectrumDetail = top.detail
            updateMarkerReadings()
        }
        historyRevision &+= 1
        annotationBoxCache = nil
        traceRing = TraceRing()
        linesShown &+= 1
    }

    /// Redraws lines already in the history (`displayHistory` has other
    /// levels for them); the newest rows stay.
    func linesRedrawn() {
        historyRevision &+= 1
        traceRing = TraceRing()
        linesShown &+= 1
    }

    /// Starts the peak traces again (another part of a recording).
    func resetPeaks() {
        peakHold.reset()
        detailPeakHold.reset()
    }

    /// The part the lines are made finer for, nil when not zoomed in.
    var detailRangeWanted: ClosedRange<Double>? { detailBox.value }

    /// The dB scale for the lines' own levels (not the fine zoomed part).
    var coarseScale: DisplayScale { lineScale ?? waterfall.scale }

    /// Asks the processing task for finer bins across the view, or none.
    private func requestDetail() {
        detailBox.value = waterfall.zoomDetail && isZoomed ? viewport.visible : nil
    }

    /// Takes a line's fine part, before the line goes into the history.
    private func updateDetail(_ row: WaterfallRow) {
        let previous = spectrumDetail
        spectrumDetail = row.detail
        guard let detail = row.detail else {
            detailRange = AutoRange()
            if previous != nil { detailPeakHold.reset() }
            return
        }
        let sameBins = previous?.span == detail.span && previous?.powerDB.count == detail.powerDB.count
        if waterfall.showPeakHold {
            if !sameBins { detailPeakHold.reset() }
            detailPeakHold.update(with: detail.powerDB)
        }
        guard waterfall.autoScale, let fitted = Self.fittedScale(detail.powerDB, span: detail.span, savedBand: savedBand) else {
            detailRange = AutoRange()
            return
        }
        // Other bins read another noise level: go straight there.
        if let old = previous?.binWidth, abs(old / detail.binWidth - 1) >= 0.01 { detailRange.restart(jump: true) }
        _ = detailRange.follow(fitted, seconds: secondsPerLine)
    }

    /// The finest live spectrum that covers `range`, and its frequencies:
    /// the zoomed-in part when it reaches that far, else the whole capture's.
    public func finestSpectrum(covering range: ClosedRange<Double>) -> (levels: [Float], span: ClosedRange<Double>) {
        if let detail = spectrumDetail, detail.span.lowerBound <= range.lowerBound, detail.span.upperBound >= range.upperBound {
            return (detail.powerDB, detail.span)
        }
        return (spectrum, viewport.span)
    }

    /// Hertz per bin of what is on screen.
    public var shownBinWidth: Double {
        if let detail = spectrumDetail { return detail.binWidth }
        return captureRate / Double(max(waterfall.fftSize, 1))
    }

    private func streamEnded() {
        show(linePacer.takeAll())
        if let receiver, case .failed(let message) = receiver.state {
            log("Receiver failed: \(message)")
            errorMessage = message
        }
    }

    private func refreshStatus() {
        checkDriveSpace()
        checkStall()
        refreshHistory()
        let audioStatus = audioSink.status()
        if audio.enabled {
            if abs(audioLevelDB - audioStatus.levelDB) > 0.5 { audioLevelDB = audioStatus.levelDB }
            if squelchOpen != audioStatus.squelchOpen { squelchOpen = audioStatus.squelchOpen }
        }
        if isRecordingAudio {
            audioRecordingSeconds = audioStatus.recordedSeconds
            if let problem = audioStatus.problem {
                errorMessage = problem
                isRecordingAudio = false
            }
        }
        if let reporting = receiver as? any OverloadReporting {
            // Each overload keeps the warning on for a few seconds, so a
            // flash isn't missed: near the limit, turn the gain down.
            let date = Date()
            for channel in reporting.overloadedChannels { overloadSeen[channel] = date }
            let newReports = reporting.overloadReports
            if newReports > overloadReportsSeen, reporting.overloadedChannels.isEmpty {
                // One that came and went between two reads: on the shown tuner.
                overloadSeen[displayedChannel] = date
            }
            overloadReportsSeen = newReports
            overloadSeen = overloadSeen.filter { date.timeIntervalSince($0.value) < Self.overloadHold }
            let channels = Set(overloadSeen.keys)
            if overloadChannels != channels { overloadChannels = channels }
            let now = !channels.isEmpty
            if overloaded != now { overloaded = now }
            // In the event log, at most once a second: whether the receiver
            // was overloading when something went wrong (each report is also
            // acknowledged to the SDRplay service).
            let reports = reporting.overloadReports
            if reports < overloadReportsLogged { overloadReportsLogged = 0 }
            if reports > overloadReportsLogged, Date().timeIntervalSince(overloadLoggedAt) >= 1 {
                log("ADC overload reported \(reports - overloadReportsLogged) time\(reports - overloadReportsLogged == 1 ? "" : "s")")
                overloadReportsLogged = reports
                overloadLoggedAt = Date()
            }
        }
        // The SDRplay driver's own trace (every Update, gain-changed flags,
        // overload events), to find what stops the service.
        if let tracing = receiver as? any DriverTracing {
            for line in tracing.drainDriverTrace() { log("SDRplay " + line) }
        }
        refreshAGCGain()
        let sound = audio.enabled ? soundPath.report : SoundReport()
        if listenTone != sound.accessTone { listenTone = sound.accessTone }
        let blanked = sound.blankedShare.map { (share: Double) -> Double in (share * 1_000).rounded() / 10 }
        if blankedPercent != blanked { blankedPercent = blanked }
        let notched = sound.notches.map { (tone: Double) -> Double in tone.rounded() }
        if notchedTones != notched { notchedTones = notched }
        if let receiver, case .failed(let message) = receiver.state, errorMessage != message, dismissedMessage != message {
            errorMessage = message
        }
        let status = capture.status()
        if droppedSamples != status.dropped { droppedSamples = status.dropped }
        if isRecording {
            recordingSeconds = status.recordedSeconds
            let skipped = Double(status.recorderSkipped) / max(displayedSettings?.sampleRate ?? 1, 1)
            if recordingSkippedSeconds != skipped {
                if recordingSkippedSeconds == 0 { noteRecordingGaps() }
                recordingSkippedSeconds = skipped
            }
            // While the buffer is being written, the task doing it reports.
            if recordingStart == nil, let problem = status.recorderProblem {
                recordingFailed(problem, ended: true)
                isRecording = false
                // What was written before the stop is kept.
                savedRecording = lastRecording
                resumeSessionRecording()
            }
        }
        if let fileSource {
            let fileStatus = fileSource.status
            // The slider holds it only while it is dragged.
            let playing = browse?.playsOn ?? fileStatus.isPlaying
            if isPlayingFile != playing { isPlayingFile = playing }
            let progress = Double(fileStatus.position) / Double(max(fileSource.recording.sampleCount, 1))
            if browse == nil, abs(progress - fileProgress) > 1e-4 { fileProgress = progress }
        }
    }
}

/// What is kept between launches, in Application Support (never in the
/// repository). Devices are matched by driver and model name, not serial.
struct SessionState: Codable {
    struct Source: Codable {
        var driverName: String
        var deviceName: String
        var profileID: String
        var channelSettings: [ReceiverSettings]?
        var displayedChannel: Int?
        /// False after Stop: remember the settings but do not reopen at launch.
        var autoOpen: Bool?
        /// Tuner 2's settings when dual-tuner mode was last used, so turning
        /// it on again does not start Tuner 2 on Tuner 1's frequency and gain.
        var secondTuner: ReceiverSettings?
        /// Tuner 1's settings then, for turning dual-tuner mode on again
        /// while running on tuner 2 alone.
        var firstTuner: ReceiverSettings?
        /// The sample rate from before dual-tuner mode was turned on, for
        /// turning it off again: both tuners share a rate of their own.
        var singleTunerRate: Double?

        func matches(_ device: ReceiverDeviceInfo) -> Bool {
            device.driverName == driverName && (device.name == deviceName || device.profileID == profileID)
        }
    }

    var source: Source?
    var waterfall: WaterfallSettings?
    var analysisBand: AnalysisBand?
    var audio: AudioSettings?
    var userBands: [BandPreset]?
    var visibleTimers: [StationTimer]?
    var spectrumFraction: Double?
    var keepAwake: Bool?
    var history: HistorySettings?
    var collapsedSections: [String]?
    /// Show the save panel at quit.
    var askToSaveAnalysisOnQuit: Bool?
    /// File name of the analysis saved or opened last, in the Analyses folder.
    var lastAnalysis: String?
    /// The analysis the user declined to continue at launch.
    var declinedAnalysis: DeclinedAnalysis?
    /// Band ids for the Band menu's Recent list, newest first.
    var recentBands: [String]?
    var sidebarTab: String?

    init(source: Source?, waterfall: WaterfallSettings?, analysisBand: AnalysisBand?, audio: AudioSettings?,
         userBands: [BandPreset]?, visibleTimers: [StationTimer]?, spectrumFraction: Double?,
         keepAwake: Bool? = nil, collapsedSections: [String]? = nil) {
        self.source = source
        self.waterfall = waterfall
        self.analysisBand = analysisBand
        self.audio = audio
        self.userBands = userBands
        self.visibleTimers = visibleTimers
        self.spectrumFraction = spectrumFraction
        self.keepAwake = keepAwake
        self.collapsedSections = collapsedSections
    }

    /// Each part is read on its own, so a part an older or newer version
    /// wrote differently is skipped instead of losing the whole session.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try? c.decodeIfPresent(Source.self, forKey: .source)
        waterfall = try? c.decodeIfPresent(WaterfallSettings.self, forKey: .waterfall)
        analysisBand = try? c.decodeIfPresent(AnalysisBand.self, forKey: .analysisBand)
        audio = try? c.decodeIfPresent(AudioSettings.self, forKey: .audio)
        userBands = try? c.decodeIfPresent([BandPreset].self, forKey: .userBands)
        visibleTimers = try? c.decodeIfPresent([StationTimer].self, forKey: .visibleTimers)
        spectrumFraction = try? c.decodeIfPresent(Double.self, forKey: .spectrumFraction)
        keepAwake = try? c.decodeIfPresent(Bool.self, forKey: .keepAwake)
        history = try? c.decodeIfPresent(HistorySettings.self, forKey: .history)
        collapsedSections = try? c.decodeIfPresent([String].self, forKey: .collapsedSections)
        askToSaveAnalysisOnQuit = try? c.decodeIfPresent(Bool.self, forKey: .askToSaveAnalysisOnQuit)
        lastAnalysis = try? c.decodeIfPresent(String.self, forKey: .lastAnalysis)
        declinedAnalysis = try? c.decodeIfPresent(DeclinedAnalysis.self, forKey: .declinedAnalysis)
        recentBands = try? c.decodeIfPresent([String].self, forKey: .recentBands)
        sidebarTab = try? c.decodeIfPresent(String.self, forKey: .sidebarTab)
    }
}

/// Carries the receiver to the restart task.
final class SourceBox: @unchecked Sendable {
    let receiver: any ReceiverSource
    init(_ receiver: any ReceiverSource) { self.receiver = receiver }
}

/// A raw IQ file the user is describing: what was guessed, as edited.
public struct RawImportDraft: Identifiable, Sendable {
    public var url: URL
    public var description: RawIQImport.Description
    /// Save the description beside the file, so it opens without questions
    /// next time.
    public var saveDescription = true

    public var id: URL { url }

    public init(url: URL, description: RawIQImport.Description) {
        self.url = url
        self.description = description
    }
}

#endif
