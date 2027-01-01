// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Needs only Observation, so it builds and is tested on Linux; the views
// are Apple-only (ChirpViews.swift).
#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
import SIGINTSources
import SIGINTStation

/// The Chirp Finder's saved choices.
public struct ChirpSettings: Codable, Equatable, Sendable {
    /// Listen while a receiver runs.
    public var live = false
    public var finder = ChirpFinderSettings()

    public init() {}
}

/// What was heard and when the finder was listening (saved between runs).
public struct ChirpLog: Codable, Equatable, Sendable {
    /// Oldest first.
    public var sightings: [ChirpSighting] = []
    public var listening: [ChirpListening] = []

    public init() {}

    public static let maximumSightings = 5_000
    public static let maximumStretches = 2_000

    mutating func add(_ new: [ChirpSighting]) {
        guard !new.isEmpty else { return }
        sightings = (sightings + new).sorted { $0.zeroTime < $1.zeroTime }
        if sightings.count > Self.maximumSightings { sightings.removeFirst(sightings.count - Self.maximumSightings) }
    }

    /// Extends the last stretch when `stretch` carries it on.
    mutating func listened(_ stretch: ChirpListening) {
        if let last = listening.last, last.lowHz == stretch.lowHz, last.highHz == stretch.highHz,
           stretch.start <= last.end + 2, stretch.end >= last.end {
            listening[listening.count - 1].end = stretch.end
        } else {
            listening.append(stretch)
            if listening.count > Self.maximumStretches { listening.removeFirst(listening.count - Self.maximumStretches) }
        }
    }
}

/// Finds chirp sounders in the receiver's stream or a recording, keeps a log
/// of the sweeps heard, and works out each sounder's schedule.
@MainActor
@Observable
public final class ChirpController {
    public var settings: ChirpSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    public private(set) var log = ChirpLog()
    /// Sounders in the live log, last heard first.
    public private(set) var sounders: [ChirpSounder] = []
    /// The last recording searched: its sweeps, not part of the log.
    public private(set) var recording: (name: String, log: ChirpLog, sounders: [ChirpSounder], hasTime: Bool)?
    /// Show the recording's results rather than the log.
    public var showingRecording = false
    public private(set) var isSearchingRecording = false
    public private(set) var recordingProgress = 0.0
    /// The part of the spectrum being searched now, nil when idle.
    public private(set) var band: ClosedRange<Double>?
    /// Why nothing is being searched, or the result of a one-off action.
    public private(set) var problem: String?
    public var lastResult: String?

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private let settingsURL: URL?
    @ObservationIgnored private let logURL: URL?
    @ObservationIgnored private let engine = ChirpEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored var tick: Duration = .seconds(1)

    /// - Parameter directory: the session folder in Application Support;
    ///   nil keeps everything in memory (tests).
    public init(directory: URL?) {
        settingsURL = directory?.appendingPathComponent("chirp-finder.json")
        logURL = directory?.appendingPathComponent("chirp-log.json")
        func load<T: Decodable>(_ type: T.Type, _ url: URL?) -> T? {
            url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        settings = load(ChirpSettings.self, settingsURL) ?? ChirpSettings()
        log = load(ChirpLog.self, logURL) ?? ChirpLog()
        sounders = ChirpSchedule.sounders(log.sightings, listening: log.listening)
    }

    func attach(_ station: StationController) {
        self.station = station
        updateLoop()
    }

    // MARK: Settings

    private func settingsChanged(from old: ChirpSettings) {
        Self.save(settings, to: settingsURL)
        if old.live != settings.live {
            station?.log("Chirp finder: \(settings.live ? "on" : "off")")
            if !settings.live { saveLog() }
        }
        if old.finder != settings.finder {
            let engine = engine
            Task { await engine.reset() }
        }
        updateLoop()
    }

    /// Adds a sweep rate to listen for, in kHz/s. Returns an error text when
    /// it can't be used.
    @discardableResult
    public func addRate(kHzPerSecond: Double) -> String? {
        let rate = kHzPerSecond * 1_000
        guard rate.isFinite, rate >= 10_000, rate <= 2_000_000 else { return "Enter a rate from 10 to 2,000 kHz/s." }
        guard !settings.finder.rates.contains(where: { abs($0 / rate - 1) < 1e-6 }) else { return nil }
        guard settings.finder.rates.count < 12 else { return "Remove a rate first: 12 is the most the finder follows." }
        settings.finder.rates = (settings.finder.rates + [rate]).sorted()
        return nil
    }

    public func removeRate(_ rate: Double) { settings.finder.rates.removeAll { $0 == rate } }

    public func clearLog() {
        log = ChirpLog()
        sounders = []
        saveLog()
    }

    private nonisolated static func save(_ value: some Encodable, to url: URL?) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func saveLog() {
        lastSave = Date()
        guard let logURL else { return }
        let log = log
        // Each save waits for the one before, so an older log never replaces
        // a newer one.
        let previous = lastWrite
        lastWrite = Task.detached(priority: .utility) {
            await previous?.value
            Self.save(log, to: logURL)
        }
    }

    /// Waits until the log is on disk.
    func finishSaving() async { await lastWrite?.value }

    // MARK: Live

    private func updateLoop() {
        guard settings.live else {
            loop?.cancel()
            loop = nil
            band = nil
            problem = nil
            let engine = engine
            Task { await engine.reset() }
            return
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                guard let tick = self?.tick else { return }
                try? await Task.sleep(for: tick)
            }
        }
    }

    /// One pass of the live loop: search the samples that came in since.
    func step() async {
        guard settings.live else { return }
        let paused = station?.selfTest.isRunning == true
        guard let station, station.receiver != nil, !paused else {
            band = nil
            problem = paused ? SelfTestController.pausedText : "No receiver is running."
            await engine.reset()
            return
        }
        let result = await engine.step(capture: station.capture, channel: station.displayedChannel, settings: settings.finder,
                                       usableHalfWidth: station.usableWidth / 2, now: Date().timeIntervalSince1970)
        guard settings.live, !station.selfTest.isRunning else { return }  // turned off or paused meanwhile
        apply(result)
    }

    func apply(_ result: ChirpEngine.StepResult) {
        if band != result.band { band = result.band }
        if problem != result.problem { problem = result.problem }
        for stretch in result.listened { log.listened(stretch) }
        guard !result.sightings.isEmpty else {
            if Date().timeIntervalSince(lastSave) > 300 { saveLog() }
            return
        }
        log.add(result.sightings)
        sounders = ChirpSchedule.sounders(log.sightings, listening: log.listening)
        for s in result.sightings {
            station?.log("Chirp at \(ChirpFormat.rate(s.rate)), heard \(ChirpFormat.heard(s))")
        }
        saveLog()
    }

    // MARK: Recordings

    /// Searches a whole SigMF recording. Only the first capture segment is
    /// used if it was retuned.
    public func searchRecording(url: URL) {
        guard !isSearchingRecording else { return }
        isSearchingRecording = true
        recordingProgress = 0
        lastResult = nil
        let finder = settings.finder
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.recordingProgress = fraction }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ChirpRecordingSearch.run(url: url, settings: finder, progress: report) }
            }.value
            isSearchingRecording = false
            recordingProgress = 1
            let name = url.deletingPathExtension().lastPathComponent
            switch result {
            case let .success(found):
                recording = (name, found.log, ChirpSchedule.sounders(found.log.sightings, listening: found.log.listening), found.hasTime)
                showingRecording = true
                let count = found.log.sightings.count
                lastResult = "\(name): \(count) \(count == 1 ? "chirp" : "chirps") found."
                station?.log("Searched recording \(url.lastPathComponent) for chirps: \(count) found")
            case let .failure(error):
                lastResult = "Could not search \(name): \(error.localizedDescription)"
            }
        }
    }

    // MARK: What the window shows

    /// Times in the shown results are real (UTC), not from a recording that
    /// doesn't say when it was made.
    public var shownHasTime: Bool { showingRecording ? recording?.hasTime ?? true : true }
    /// Newest first.
    public var shownSightings: [ChirpSighting] {
        Array((showingRecording ? recording?.log.sightings ?? [] : log.sightings).reversed())
    }
    public var shownSounders: [ChirpSounder] { showingRecording ? recording?.sounders ?? [] : sounders }

    /// The shown sightings as CSV, oldest first.
    public func csv() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timed = shownHasTime
        func time(_ t: Double) -> String { timed ? formatter.string(from: Date(timeIntervalSince1970: t)) : String(format: "%.3f", t) }
        var lines = ["\(timed ? "first_heard_utc" : "first_heard_s"),\(timed ? "zero_frequency_utc" : "zero_frequency_s"),rate_hz_per_s,"
            + "lowest_hz,lowest_is_limit,highest_hz,highest_is_limit,snr_db_2500hz,score"]
        for s in shownSightings.reversed() {
            var fields: [String] = [time(s.firstHeard), time(s.zeroTime), String(format: "%.1f", s.rate)]
            fields += [String(format: "%.0f", s.lowestHz), s.lowestIsLimit ? "1" : "0"]
            fields += [String(format: "%.0f", s.highestHz), s.highestIsLimit ? "1" : "0"]
            fields += [String(format: "%.1f", s.snrDB), String(format: "%.1f", s.score)]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Text for chirps, shared by the window and the system log.
public enum ChirpFormat {
    public static func rate(_ rate: Double) -> String {
        let k = rate / 1_000
        return String(format: abs(k - k.rounded()) < 0.02 ? "%.0f kHz/s" : "%.1f kHz/s", k)
    }

    static func megahertz(_ f: Double) -> String { String(format: "%.2f", f / 1e6) }

    /// "≤ 5.05 to 8.10 MHz": a mark where listening, not the sweep, ended.
    public static func heard(_ s: ChirpSighting) -> String {
        (s.lowestIsLimit ? "≤ " : "") + megahertz(s.lowestHz) + " to " + highest(s)
    }

    /// "8.10 MHz", or "≥ 8.10 MHz" when it may reach further.
    public static func highest(_ s: ChirpSighting) -> String { (s.highestIsLimit ? "≥ " : "") + megahertz(s.highestHz) + " MHz" }

    public static func repeats(_ sounder: ChirpSounder) -> String {
        guard let minutes = sounder.repeatMinutes else { return "Heard once" }
        return minutes == 60 ? "Every hour" : minutes == 1 ? "Every minute" : "Every \(minutes) min"
    }

    /// Minutes and seconds into the interval: "2:58.5".
    public static func offset(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

/// Searches a recording off the main actor.
enum ChirpRecordingSearch {
    enum Failure: LocalizedError {
        case tooNarrow
        var errorDescription: String? {
            "it covers less than \(Int(ChirpFinder.minimumBandwidth / 1_000)) kHz, too little to follow a sweep."
        }
    }

    static func run(url: URL, settings: ChirpFinderSettings, progress: (Double) -> Void) throws -> (log: ChirpLog, hasTime: Bool) {
        let recording = try SigMFRecording(url: url)
        guard let center = recording.centerFrequency else { throw SigMFError.missingField("core:frequency") }
        guard let finder = ChirpFinder(sampleRate: recording.sampleRate, centerHz: center, settings: settings) else { throw Failure.tooNarrow }
        let reader = try SigMFSampleReader(recording: recording)
        let start = recording.metadata.startDate?.timeIntervalSince1970
        let rate = recording.sampleRate
        let end = recording.metadata.captureStarts.dropFirst().first { $0 > 0 } ?? recording.sampleCount
        var found: [ChirpDetection] = []
        var index = 0
        while index < end {
            let count = min(1 << 20, end - index)
            let samples = try SampleConverter.complexFloats(from: reader.readRaw(at: index, count: count), datatype: recording.datatype)
            guard !samples.isEmpty else { break }
            found += finder.process(samples)
            index += count
            progress(Double(index) / Double(end))
        }
        found += finder.finish()
        var log = ChirpLog()
        let t0 = start ?? 0
        log.add(found.map { ChirpSighting($0, sampleRate: rate) { t0 + $0 / rate } })
        log.listened(ChirpListening(start: t0, end: t0 + Double(end) / rate, lowHz: finder.band.lowerBound, highHz: finder.band.upperBound))
        return (log, start != nil)
    }
}

/// The live search, off the main actor: the finder for the current capture
/// and its place in the raw IQ buffer.
actor ChirpEngine {
    struct StepResult: Sendable {
        var sightings: [ChirpSighting] = []
        /// One for each tuning searched.
        var listened: [ChirpListening] = []
        var band: ClosedRange<Double>?
        var problem: String?
    }

    private var finder: ChirpFinder?
    private var settings: ChirpFinderSettings?
    private var follower: RingFollower?
    /// Clock readings less stream time, one per step: seconds since 1970 of
    /// sample 0. Samples reach us late by a varying amount, never early, so
    /// the smallest recent one is nearest.
    private var origins: [Double] = []

    func reset() {
        finder = nil
        follower = nil
        origins = []
    }

    static let maximumBacklogSeconds = 20.0

    func step(capture: SourceEngine, channel: Int, settings: ChirpFinderSettings, usableHalfWidth: Double?, now: Double) -> StepResult {
        var result = StepResult()
        guard let newest = Self.newest(capture, channel: channel) else { return result }
        if follower == nil || follower?.engine !== capture || follower?.tuner != channel || self.settings != settings {
            result.sightings += finish()
            // Lost samples are silence to the finder: it counts on every
            // sample having its place in time.
            follower = RingFollower(engine: capture, tuner: channel, maximumLag: Self.maximumBacklogSeconds, gaps: .silence)
            self.settings = settings
            finder = ChirpFinder(sampleRate: newest.rate, centerHz: newest.center, usableHalfWidth: usableHalfWidth, startIndex: newest.end,
                                 settings: settings)
            origins = []
        }
        guard let follower else { return result }
        var timed = false
        var heard: Range<Int>?
        var detections: [ChirpDetection] = []
        // What the finder made of the samples since the last retune.
        func report() {
            result.sightings += sightings(detections)
            detections = []
            if let heard, let finder {
                result.listened.append(ChirpListening(start: time(Double(heard.lowerBound)), end: time(Double(heard.upperBound)),
                                                      lowHz: finder.band.lowerBound, highHz: finder.band.upperBound))
            }
            heard = nil
        }
        while let block = follower.next() {
            guard let center = block.centerFrequency else { continue }
            let changed = finder.map { $0.centerHz != center || $0.sampleRate != block.sampleRate } ?? true
            if changed || !follower.continues {
                // What a sweep left behind before a retune still counts.
                report()
                result.sightings += finish()
                finder = ChirpFinder(sampleRate: block.sampleRate, centerHz: center, usableHalfWidth: usableHalfWidth,
                                     startIndex: block.startIndex, settings: settings)
                origins = []
                timed = false
            }
            guard let finder else { continue }
            if !timed, let newest = Self.newest(capture, channel: channel), newest.rate == block.sampleRate {
                origins.append(now - Double(newest.end) / newest.rate)
                if origins.count > 60 { origins.removeFirst() }
                timed = true
            }
            detections += finder.process(block.samples)
            let end = block.startIndex + block.count
            heard = (heard?.lowerBound ?? block.startIndex) ..< end
            // Samples that came in meanwhile are for the next step.
            if end >= newest.end, center == newest.center { break }
        }
        report()
        if let finder {
            result.band = finder.band
        } else {
            result.problem = "The capture is too narrow: the chirp finder needs at least "
                + "\(Int(ChirpFinder.minimumBandwidth / 1_000)) kHz of usable spectrum."
        }
        return result
    }

    /// The tuning now, and the index after the newest sample.
    private static func newest(_ capture: SourceEngine, channel: Int) -> (end: Int, center: Double, rate: Double)? {
        guard let ring = capture.ring(channel: channel) else { return nil }
        let end = ring.indexRange.upperBound
        guard let segment = ring.segment(at: end - 1), let center = segment.centerFrequency, segment.sampleRate > 0 else { return nil }
        return (end, center, segment.sampleRate)
    }

    private func time(_ sample: Double) -> Double { (origins.min() ?? 0) + sample / (finder?.sampleRate ?? 1) }

    private func sightings(_ list: [ChirpDetection]) -> [ChirpSighting] {
        guard let finder, !origins.isEmpty else { return [] }
        return list.map { ChirpSighting($0, sampleRate: finder.sampleRate) { time($0) } }
    }

    private func finish() -> [ChirpSighting] {
        guard let finder else { return [] }
        let last = sightings(finder.finish())
        self.finder = nil
        return last
    }
}
#endif
