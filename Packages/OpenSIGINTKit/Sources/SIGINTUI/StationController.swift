// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

// Like PlaybackController, this needs only Observation, so it builds and is
// tested on Linux; the SwiftUI and Metal views are Apple-only.
#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources

/// How the waterfall and spectrum are computed and shown (F-03).
public struct WaterfallSettings: Equatable, Sendable {
    public var fftSize = 4_096
    public var window: SpectrumWindow = .blackmanHarris
    /// Exponential averaging factor in (0, 1]; 1 is off.
    public var averaging: Float = 0.5
    /// Waterfall lines per second.
    public var rowsPerSecond = 30.0
    public var colorMap: ColorMap = .classic
    /// Fit the dB range to the noise and the strongest signal continuously.
    public var autoScale = true
    public var scale = DisplayScale.default
    public var showPeakHold = false

    public init() {}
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
    public private(set) var sourceName: String?
    public private(set) var errorMessage: String?

    /// Settings being edited; `applyReceiverSettings()` sends them to the
    /// receiver. One entry per channel.
    public var channelSettings: [ReceiverSettings] = []
    /// Which channel the waterfall shows in dual-tuner mode.
    public var displayedChannel = 0 {
        didSet {
            channelBox.value = displayedChannel
            if displayedChannel != oldValue {
                resetDisplay()
                refreshAntennas()
            }
        }
    }

    // MARK: Display

    public var waterfall = WaterfallSettings() {
        didSet { settingsBox.value = waterfall }
    }
    public private(set) var history: WaterfallHistory
    /// The latest averaged spectrum in dBFS, lowest frequency first.
    public private(set) var spectrum: [Float] = []
    public private(set) var peakHold = PeakHold()
    public var viewport = FrequencyViewport(centerFrequency: 0, sampleRate: 1)
    /// The capture the display is showing: centre (nil if unknown) and rate.
    public private(set) var captureCenter: Double?
    public private(set) var captureRate: Double = 0
    /// Bumped whenever the history is cleared, so renderers start over.
    public private(set) var displayGeneration = 0

    // MARK: Analysis band (A-01, A-02)

    public var analysisBand = AnalysisBand.auto

    // MARK: Antennas (AN-01 to AN-03)

    public private(set) var antennas: [AntennaProfile] = []
    public private(set) var activeAntenna: AntennaProfile?

    // MARK: Recording (F-14)

    public private(set) var isRecording = false
    public private(set) var recordingSeconds: Double = 0
    public private(set) var lastRecording: URL?
    public var rollingBufferSeconds: Double = 30 {
        didSet { capture.setRollingDuration(rollingBufferSeconds) }
    }

    // MARK: Status

    public private(set) var overloaded = false
    public private(set) var droppedSamples = 0
    public private(set) var isPlayingFile = false
    public private(set) var fileProgress: Double = 0

    @ObservationIgnored public let drivers: [any ReceiverDriver]
    @ObservationIgnored public let profileStore: ProfileStore
    @ObservationIgnored public let recordingsDirectory: URL
    @ObservationIgnored private let settingsBox = LockedBox(WaterfallSettings())
    @ObservationIgnored private let channelBox = LockedBox(0)
    @ObservationIgnored private let capture: CaptureSink
    @ObservationIgnored private var processingTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var securityScopedURL: URL?

    /// - Parameters:
    ///   - drivers: receiver drivers to offer, the SDRplay driver and the
    ///     simulated receiver by default.
    ///   - profileDirectory: where receiver and antenna profiles are kept.
    ///   - recordingsDirectory: where recordings go.
    public init(drivers: [any ReceiverDriver] = [SDRplayDriver(), SimulatedReceiverDriver()],
                profileDirectory: URL = StationController.defaultDirectory("Profiles"),
                recordingsDirectory: URL = StationController.defaultDirectory("Recordings"),
                historyRows: Int = 1_024) {
        self.drivers = drivers
        profileStore = ProfileStore(directory: profileDirectory)
        self.recordingsDirectory = recordingsDirectory
        history = WaterfallHistory(capacity: historyRows)
        capture = CaptureSink(rollingSeconds: 30)
        settingsBox.value = waterfall
        refreshAntennas()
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
        if let receiver { return receiver.profile }
        if let fileSource { return ProfileMetadata.read(from: fileSource.recording.metadata).receiver }
        return nil
    }

    public var isRunning: Bool { processingTask != nil }

    // MARK: Receivers

    /// Looks for receivers.
    public func scanReceivers() {
        catalog = ReceiverCatalog(drivers: drivers).scan()
    }

    /// Settings to start a receiver with: the RSPduo's Hi-Z input at 10 MHz
    /// (WWV, the Phase 1 test signal), 2 MS/s, fixed gain.
    public nonisolated static func startingSettings(for profile: ReceiverProfile) -> [ReceiverSettings] {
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
        close()
        guard let driver = drivers.first(where: { $0.name == device.driverName }) else {
            errorMessage = "No driver for \(device.name)."
            return
        }
        let saved = try? profileStore.receiver(id: device.profileID)
        let profile = saved ?? (device.profileID == ReceiverProfile.rspduo.id ? ReceiverProfile.rspduo : nil)
        let starting = settings ?? Self.startingSettings(for: profile ?? .rspduo)
        do {
            let receiver = try driver.open(device, settings: starting, profile: saved)
            self.receiver = receiver
            channelSettings = receiver.channelSettings
            sourceName = device.name
            errorMessage = nil
            refreshAntennas()
            start(receiver)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Sends `channelSettings` to the receiver. Retunes and gain changes take
    /// effect at once; the display and any recording follow.
    public func applyReceiverSettings() {
        guard let receiver else { return }
        do {
            try receiver.apply(channelSettings)
            errorMessage = nil
            capture.settingsChanged(channelSettings, antenna: activeAntenna)
            refreshAntennas()
        } catch {
            errorMessage = error.localizedDescription
            channelSettings = receiver.channelSettings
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
            first.modeName = dualMode.name
            first.sampleRate = dualMode.sampleRates.maximum
            if first.inputName == profile.inputs.last?.name { first.inputName = profile.inputs.first?.name }
            var second = first
            second.inputName = profile.inputs.last?.name
            second.centerFrequencyHz = first.centerFrequencyHz
            channelSettings = [first, second]
        } else if let singleMode {
            first.modeName = singleMode.name
            channelSettings = [first]
            displayedChannel = 0
        }
        restartReceiver()
    }

    /// Stops and restarts streaming with `channelSettings`, for changes that
    /// need it.
    public func restartReceiver() {
        guard let receiver else { return }
        stopProcessing()
        do {
            try receiver.apply(channelSettings)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            channelSettings = receiver.channelSettings
        }
        start(receiver)
    }

    // MARK: Recordings as a source

    /// Plays a SigMF recording through the same waterfall (D-04): the Phase 1
    /// gate compares a replayed WWV recording with the live spectrum.
    public func openRecording(url: URL) {
        close()
        #if canImport(Darwin)
        if url.startAccessingSecurityScopedResource() { securityScopedURL = url }
        #endif
        do {
            let source = try FileSource(url: url)
            fileSource = source
            sourceName = source.recording.name
            errorMessage = nil
            start(source)
            source.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func toggleFilePlayback() {
        guard let fileSource else { return }
        if fileSource.status.isPlaying { fileSource.pause() } else { fileSource.play() }
    }

    public func seekFile(toFraction fraction: Double) {
        fileSource?.seek(toFraction: fraction)
    }

    /// Stops the source and releases the receiver.
    public func close() {
        if isRecording { stopRecording() }
        stopProcessing()
        receiver?.close()
        receiver = nil
        fileSource?.stop()
        fileSource = nil
        sourceName = nil
        channelSettings = []
        captureCenter = nil
        captureRate = 0
        overloaded = false
        droppedSamples = 0
        capture.reset()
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
            return
        }
        activeAntenna = try? profileStore.activeAntenna(receiverID: profile.id, inputName: input)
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
        guard let context = recordingContext() else { return }
        do {
            let url = try newRecordingURL()
            try capture.startRecording(baseURL: url, context: context, channel: displayedChannel, fromBufferSeconds: nil)
            isRecording = true
            lastRecording = url
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves the last `seconds` from the rolling buffer and keeps recording.
    public func recordFromBuffer(seconds: Double) {
        guard let context = recordingContext() else { return }
        do {
            let url = try newRecordingURL()
            try capture.startRecording(baseURL: url, context: context, channel: displayedChannel, fromBufferSeconds: seconds)
            isRecording = true
            lastRecording = url
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func stopRecording() {
        do {
            try capture.stopRecording()
        } catch {
            errorMessage = error.localizedDescription
        }
        isRecording = false
        recordingSeconds = 0
    }

    private func recordingContext() -> RecordingContext? {
        guard let receiver, let settings = displayedSettings else {
            errorMessage = "Recording needs a receiver. To keep part of a recording, use the recording itself."
            return nil
        }
        return RecordingContext(receiver: receiver.profile, settings: settings, antenna: activeAntenna)
    }

    private func newRecordingURL() throws -> URL {
        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let frequency = displayedSettings.map { String(format: "%.0fkHz", $0.centerFrequencyHz / 1e3) } ?? "unknown"
        return recordingsDirectory.appendingPathComponent("rec_\(formatter.string(from: Date()))_\(frequency)")
    }

    // MARK: Display

    public var displayedSettings: ReceiverSettings? {
        channelSettings.indices.contains(displayedChannel) ? channelSettings[displayedChannel] : channelSettings.first
    }

    /// Clears the waterfall, for example after a retune.
    public func resetDisplay() {
        history.removeAll()
        spectrum = []
        peakHold.reset()
        displayGeneration += 1
    }

    // MARK: Processing

    private func start(_ source: any SignalSource) {
        resetDisplay()
        let stream = source.makeBlockStream()
        let settingsBox = self.settingsBox
        let capture = self.capture
        let channelBox = self.channelBox
        settingsBox.value = waterfall

        processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            var current = settingsBox.value
            var analyzer = SpectrumAnalyzer(size: current.fftSize, window: current.window)
            analyzer?.averaging = current.averaging
            var lastRow = ContinuousClock.now
            var lastAxis: (Double?, Double) = (nil, 0)
            var lastChannel = channelBox.value

            for await block in stream {
                capture.receive(block)
                let channel = channelBox.value
                if channel != lastChannel {
                    lastChannel = channel
                    analyzer?.reset()
                }
                guard block.channel == channel else { continue }

                let latest = settingsBox.value
                if latest != current {
                    if latest.fftSize != current.fftSize || latest.window != current.window {
                        analyzer = SpectrumAnalyzer(size: latest.fftSize, window: latest.window)
                    }
                    analyzer?.averaging = latest.averaging
                    current = latest
                }
                if block.centerFrequency != lastAxis.0 || block.sampleRate != lastAxis.1 {
                    lastAxis = (block.centerFrequency, block.sampleRate)
                    analyzer?.reset()
                }
                guard let result = analyzer?.process(block.samples) else { continue }
                let now = ContinuousClock.now
                guard now - lastRow >= .seconds(1 / max(current.rowsPerSecond, 1)) else { continue }
                lastRow = now
                let row = WaterfallRow(powerDB: result, centerFrequency: block.centerFrequency, sampleRate: block.sampleRate,
                                       sampleIndex: block.startIndex + block.count)
                await self?.receive(row)
            }
            await self?.streamEnded()
        }

        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshStatus()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func stopProcessing() {
        processingTask?.cancel()
        processingTask = nil
        statusTask?.cancel()
        statusTask = nil
        receiver?.stop()
        fileSource?.stop()
    }

    /// Takes a new waterfall line (called from the processing task).
    func receive(_ row: WaterfallRow) {
        if row.centerFrequency != captureCenter || row.sampleRate != captureRate {
            // A retune or rate change: the old lines are on another axis.
            let first = captureRate == 0
            captureCenter = row.centerFrequency
            captureRate = row.sampleRate
            if first {
                viewport = FrequencyViewport(centerFrequency: row.centerFrequency ?? 0, sampleRate: row.sampleRate)
            } else {
                viewport.setCapture(centerFrequency: row.centerFrequency ?? 0, sampleRate: row.sampleRate)
            }
            resetDisplay()
        }
        history.append(row)
        spectrum = row.powerDB
        if waterfall.showPeakHold { peakHold.update(with: row.powerDB) }
        if waterfall.autoScale, let fitted = DisplayScale.fitted(to: row.powerDB) {
            let eased = waterfall.scale.easing(towards: fitted, fraction: 0.1)
            // Skip tiny changes so the view does not redraw for nothing.
            if abs(eased.floorDB - waterfall.scale.floorDB) > 0.05 || abs(eased.ceilingDB - waterfall.scale.ceilingDB) > 0.05 {
                waterfall.scale = eased
            }
        }
    }

    private func streamEnded() {
        if let receiver, case .failed(let message) = receiver.state {
            errorMessage = message
        }
    }

    private func refreshStatus() {
        if let sdrplay = receiver as? SDRplayReceiver {
            let now = !sdrplay.overloadedChannels.isEmpty
            if overloaded != now { overloaded = now }
        }
        if let receiver, case .failed(let message) = receiver.state, errorMessage != message {
            errorMessage = message
        }
        let status = capture.status()
        if droppedSamples != status.dropped { droppedSamples = status.dropped }
        if isRecording {
            recordingSeconds = status.recordedSeconds
            if let problem = status.recorderProblem {
                errorMessage = problem
                isRecording = false
            }
        }
        if let fileSource {
            let fileStatus = fileSource.status
            if isPlayingFile != fileStatus.isPlaying { isPlayingFile = fileStatus.isPlaying }
            let progress = Double(fileStatus.position) / Double(max(fileSource.recording.sampleCount, 1))
            if abs(progress - fileProgress) > 1e-4 { fileProgress = progress }
        }
    }
}

/// The rolling buffer and the active recorder, fed from the processing task
/// and controlled from the main actor.
final class CaptureSink: @unchecked Sendable {
    struct Status {
        var dropped: Int
        var recordedSeconds: Double
        var recorderProblem: String?
    }

    private let lock = NSLock()
    private var buffer: RollingIQBuffer
    private var recorder: IQRecorder?
    private var recorderProblem: String?
    private var expected: [Int: Int] = [:]
    private var dropped = 0

    init(rollingSeconds: Double) {
        buffer = RollingIQBuffer(duration: rollingSeconds)
    }

    func setRollingDuration(_ seconds: Double) {
        lock.withLock { buffer.duration = seconds }
    }

    func receive(_ block: IQBlock) {
        lock.withLock {
            if let next = expected[block.channel], block.startIndex > next { dropped += block.startIndex - next }
            expected[block.channel] = block.startIndex + block.count
            buffer.append(block)
            guard let recorder else { return }
            do {
                if try recorder.append(block) == .needsNewFile {
                    try recorder.finish()
                    self.recorder = nil
                    recorderProblem = "Recording stopped: the sample rate changed."
                }
            } catch {
                self.recorder = nil
                recorderProblem = "Recording stopped: \(error.localizedDescription)"
            }
        }
    }

    func startRecording(baseURL: URL, context: RecordingContext, channel: Int, fromBufferSeconds seconds: Double?) throws {
        try lock.withLock {
            if let recorder { try recorder.finish() }
            recorderProblem = nil
            if let seconds {
                recorder = try buffer.startRecording(baseURL: baseURL, context: context, channel: channel, seconds: seconds)
            } else {
                recorder = try IQRecorder(baseURL: baseURL, context: context, channel: channel)
            }
        }
    }

    func stopRecording() throws {
        try lock.withLock {
            defer { recorder = nil }
            try recorder?.finish()
        }
    }

    func settingsChanged(_ settings: [ReceiverSettings], antenna: AntennaProfile?) {
        lock.withLock {
            guard let recorder, settings.indices.contains(recorder.channel) else { return }
            do {
                if try !recorder.settingsChanged(settings[recorder.channel], antenna: .some(antenna)) {
                    try recorder.finish()
                    self.recorder = nil
                    recorderProblem = "Recording stopped: the sample rate changed."
                }
            } catch {
                self.recorder = nil
                recorderProblem = "Recording stopped: \(error.localizedDescription)"
            }
        }
    }

    func status() -> Status {
        lock.withLock { Status(dropped: dropped, recordedSeconds: recorder?.duration ?? 0, recorderProblem: recorderProblem) }
    }

    func reset() {
        lock.withLock {
            _ = try? recorder?.finish()
            recorder = nil
            buffer.removeAll()
            expected.removeAll()
            dropped = 0
        }
    }
}
#endif
