// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Needs only Observation, so it builds and is tested on Linux; the views
// are Apple-only (DecoderViews.swift).
#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTFlipper
import SIGINTFreeDV
import SIGINTIdentify
import SIGINTMeasure
import SIGINTMesh
import SIGINTSources
import SIGINTStation

/// How one live band is doing, for the Decoders window.
public struct DecodeJobStatus: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var lastWindow: Date?
    public var lastCount = 0
    public var total = 0
    public var problem: String?
    /// D-STAR, CW and RTTY: whether the last window held that kind of signal, readable or not.
    public var hearsSignal = false
    /// ADS-B: aircraft on the list.
    public var aircraft = 0
    /// Weather balloons on the list.
    public var balloons = 0
    public var decoderID = ""
    /// The band it reads.
    public var lowerHz = 0.0
    public var upperHz = 0.0
    /// Its band comes from the Listen frequency or filter.
    var followsListen = false
    /// The decoder's key in `PlacedDecoder`.
    var key: String { DecodeJob.key(id) }
    /// End of the last window in which it was reading.
    var lastRead: Date?

    /// The label without its frequency: "RTTY".
    var name: String { label.split(separator: " ").dropLast(2).joined(separator: " ") }

    /// Whether it is reading a signal. Holds for 5 s, or until the next
    /// slot has been read, so a pause between words does not count as an end.
    public var isReading: Bool {
        guard problem == nil, let lastWindow, let lastRead else { return false }
        return lastWindow.timeIntervalSince(lastRead) < 5
    }

    /// What the job is doing, in a few words. `clock` writes a time in UTC and in local time.
    func text(clock: (Date) -> String) -> String {
        if let problem { return problem }
        if id.hasPrefix("cw") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            return (hearsSignal ? "Morse signal, reading it" : "listening, no Morse found now") + read
        }
        if id.hasPrefix("adsb") {
            let list = aircraft == 1 ? "1 aircraft on the list" : "\(aircraft) aircraft on the list"
            if lastWindow == nil { return "listening" }
            if lastCount == 0 { return "listening, no aircraft heard now" + (total == 0 ? "" : ", " + list) }
            return "reading aircraft, " + list + ", \(total) messages so far"
        }
        if id.hasPrefix(RadiosondeDecoder.id) {
            let list = balloons == 1 ? "1 balloon on the list" : "\(balloons) balloons on the list"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "reading a balloon" : "listening, no balloon heard now") + (balloons == 0 ? "" : ", " + list)
        }
        if id.hasPrefix("rtty") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            if lastCount > 0 { return "RTTY signal, reading it" + read }
            return (hearsSignal ? "two-tone signal, but no RTTY text in it now" : "listening, no pair of RTTY tones found now") + read
        }
        if id.hasPrefix("fsk") {
            if lastWindow == nil { return "listening" }
            return hearsSignal ? "two-tone signal found" : "listening, no two-tone signal found now"
        }
        for (prefix, name) in [("psk31", "PSK31"), ("mfsk16", "MFSK16")] where id.hasPrefix(prefix) {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "\(name) signal, reading it" : "listening, no \(name) text found now") + read
        }
        if id.hasPrefix("aprs") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "packet" : "packets") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "reading packets" : "listening, no packet heard now") + read
        }
        if id.hasPrefix("sstv") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "picture" : "pictures") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "receiving a picture" : "listening, no SSTV picture found now") + read
        }
        if id.hasPrefix("selcal") {
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "call heard" : "listening, no call heard now") + (total == 0 ? "" : ", \(total) \(total == 1 ? "call" : "calls") so far")
        }
        if let voice = [P25Decoder.id: "P25", FusionDecoder.id: "System Fusion"][key] {
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "\(voice) signal, reading it" : "listening, no \(voice) signal now") + (total == 0 ? "" : ", \(total) listed")
        }
        guard id.hasPrefix("dstar") else {
            guard let lastWindow else { return "listening, first decode at the end of the slot" }
            return "\(lastCount) in the window to \(clock(lastWindow)), \(total) in all"
        }
        let read = total == 0 ? "" : ", \(total) listed"
        if lastWindow == nil { return "listening" }
        if lastCount > 0 { return "D-STAR signal, reading it" + read }
        if hearsSignal { return "D-STAR signal, " + (total == 0 ? "nothing readable in it yet" : "nothing new in it") + read }
        return "listening, no D-STAR signal now" + read
    }
}

/// A picture in the Decoders window, whole or as far as it has come.
public struct ReceivedPicture: Identifiable, Equatable, Sendable {
    public var id: Int
    /// The live job it comes from; nil for a box.
    var jobID: String?
    /// The decoder's own name for it, to find it again when more has come.
    var key: String?
    /// When its first line began.
    public var time: Date
    public var source: String
    public var frequencyHz: Double
    public var snrDB: Double?
    /// "Martin M1".
    public var mode: String
    /// The picture in words, as the log has it.
    public var text: String
    public var picture: DecodedPicture

    /// A file name with the mode and the time (UTC).
    public var fileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return "sstv_\(formatter.string(from: time))_\(mode.replacingOccurrences(of: " ", with: "-")).png"
    }
}

/// A Meshtastic sender heard, built from the decoded packets.
public struct MeshNodeSummary: Equatable, Sendable, Identifiable {
    public var id: String
    public var firstHeard: Date
    public var lastHeard: Date
    public var packets: Int
    public var preset: String?
    public var frequencyHz: Double
    /// Hops the last packet had taken; 0 is heard directly.
    public var hops: Int?
    /// Level and SNR of the last packet heard directly (relays measure the relay).
    public var directPowerDBFS: Double?
    public var directSNRDB: Double?
    public var longName: String?
    public var shortName: String?
}

/// A decoder the Decode Selection menu offers.
public struct SelectionDecoder: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
}

/// Decoders for one modulation.
public struct SelectionDecoderGroup: Identifiable, Equatable, Sendable {
    public var name: String
    public var decoders: [SelectionDecoder]
    public var id: String { name }
}

/// An imported Flipper Zero Marauder scan.
public struct WiFiImport: Sendable {
    public var fileName: String
    public var survey: WiFiSurvey
    public var skipped: Int
    public var truncated: Bool
}

/// Runs the decoders for the app: live on the receiver's stream, on a
/// waterfall selection, or over a recording, and imports Flipper scans.
/// Every decode goes through `DecoderRegistry`, so the privacy policy is
/// checked before anything is demodulated (N-12). Meshtastic bodies are
/// read only for channels the user added; the list starts empty.
@MainActor
@Observable
public final class DecoderController {
    public var settings: DecoderSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    /// Meshtastic channels the user is a member of. Empty until they add one.
    public private(set) var meshChannels: [MeshChannelSetting] = []
    /// Decoded messages, oldest first (the newest `maximumEntries`).
    public private(set) var entries: [DecodeLogEntry] = []
    /// Bands being decoded live.
    public internal(set) var jobs: [DecodeJobStatus] = []
    /// Bands left out of the live plan and why (privacy policy, coverage, sample rate).
    public private(set) var planNotes: [String] = []

    /// The notes that concern `name`, as its label begins: its own, and that some bands had to be left out.
    nonisolated static func notes(_ notes: [String], about name: String?) -> [String] {
        guard let name else { return notes }
        return notes.filter { $0.hasPrefix(name) || $0.hasPrefix("Only the first") }
    }

    public private(set) var meshNodes: [MeshNodeSummary] = []
    /// Aircraft heard in the last 5 minutes, in the order they were first heard.
    public private(set) var aircraft: [Aircraft] = []
    /// Weather balloons heard in the last 4 hours, in the order they were first heard.
    public private(set) var balloons: [Radiosonde] = []
    public private(set) var wifi: WiFiImport?
    /// Pictures received, oldest first (the newest `maximumPictures`), in memory only.
    public private(set) var pictures: [ReceivedPicture] = []
    /// The picture the Pictures tab shows; nil follows the newest.
    public var shownPicture: ReceivedPicture.ID?
    /// The result of the last one-off action (selection or recording decode, import).
    public internal(set) var lastResult: String?
    public private(set) var isDecodingRecording = false
    public private(set) var recordingProgress: Double = 0
    /// The Decoders window's open tab: "log", "aircraft", "balloons", "pictures", "mesh", "wifi", "hdradio" or "outside".
    public var tab = "log"
    /// The log line to select, and how many times the window was asked for
    /// from a decoder's mark on the display.
    var shownEntryID: DecodeLogEntry.ID?
    var openRequests = 0
    /// The Decode panel under the waterfall.
    public let panel: DecodePanelState
    /// What was found in each box, by the selection's number, shown beside it.
    var boxResults: [Int: BoxDecode] = [:]
    @ObservationIgnored var boxRuns = 0
    /// Sends the Listen channel to a decoder the user installed.
    public let link = ChannelLink()
    /// Sends the aircraft heard to map programs on this Mac.
    public let aircraftOutput = AircraftOutput()
    #if os(macOS) || os(Linux)
    /// HD Radio on the Listen frequency, with nrsc5 installed by the user.
    public let hdRadio = HDRadio()
    #endif
    /// FreeDV voice on the Listen frequency.
    public let freeDV = FreeDVListener()
    /// Search text for the log.
    public var filter = ""

    public static let maximumEntries = 5_000
    public static let maximumPictures = 100
    /// The station's privacy policy (`StationController.privacyPolicy`), taken when attached.
    public private(set) var policy: PrivacyPolicy

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored let settingsURL: URL?
    @ObservationIgnored let channelsURL: URL?
    @ObservationIgnored private(set) var registry: DecoderRegistry
    @ObservationIgnored private let engine = DecoderEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var heardCalls = HashedCalls()
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var tracker = AircraftTracker()
    @ObservationIgnored private var sondes = SondeTracker()
    @ObservationIgnored var tick: Duration = .milliseconds(500)

    /// - Parameter directory: the session folder in Application Support;
    ///   nil keeps everything in memory (tests).
    public init(directory: URL?, policy: PrivacyPolicy = .usDefault, panel: DecodePanelState? = nil) {
        self.policy = policy
        self.panel = panel ?? DecodePanelState()
        settingsURL = directory?.appendingPathComponent("decoders.json")
        channelsURL = directory?.appendingPathComponent("mesh-channels.json")
        settings = settingsURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DecoderSettings.self, from: $0) }
        } ?? DecoderSettings()
        meshChannels = channelsURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([MeshChannelSetting].self, from: $0) }
        } ?? []
        registry = .station(policy: policy, keyring: MeshtasticKeyring())
        rebuildRegistry()
    }

    func attach(_ station: StationController) {
        self.station = station
        link.station = station
        freeDV.station = station
        aircraftOutput.station = station
        #if os(macOS) || os(Linux)
        hdRadio.station = station
        #endif
        policy = station.privacyPolicy
        rebuildRegistry()
        updateLoop()
    }

    // MARK: Settings and channels

    private func settingsChanged(from old: DecoderSettings) {
        save(settings, to: settingsURL, privateFile: false)
        let names = [("FT8", old.ft8Live, settings.ft8Live), ("FT4", old.ft4Live, settings.ft4Live), ("WSPR", old.wsprLive, settings.wsprLive),
                     ("Meshtastic", old.meshLive, settings.meshLive), ("D-STAR", old.dstarLive, settings.dstarLive),
                     ("P25", old.p25Live, settings.p25Live), ("System Fusion", old.fusionLive, settings.fusionLive),
                     ("CW", old.cwLive, settings.cwLive), ("RTTY", old.rttyLive, settings.rttyLive),
                     ("FSK", old.fskLive, settings.fskLive),
                     ("PSK31", old.psk31Live, settings.psk31Live), ("MFSK16", old.mfsk16Live, settings.mfsk16Live),
                     ("APRS", old.aprsLive, settings.aprsLive), ("SSTV", old.sstvLive, settings.sstvLive),
                     ("SELCAL", old.selcalLive, settings.selcalLive),
                     ("ADS-B", old.adsbLive, settings.adsbLive), ("weather balloon", old.sondeLive, settings.sondeLive)]
        for (name, was, now) in names where was != now {
            station?.log("Live \(name) decoding: \(now ? "on" : "off")")
        }
        if old.rtty != settings.rtty { rebuildRegistry() }
        if old.marsAndCAP != settings.marsAndCAP {
            station?.log("Decoding in the MARS and CAP bands: \(settings.marsAndCAP ? "on" : "off")")
            rebuildRegistry()
        }
        restartLive()
    }

    /// Adds a channel to the keyring. Returns an error text when the key is
    /// not valid base64.
    @discardableResult
    public func addMeshChannel(name: String, psk: String) -> String? {
        let entry = MeshChannelSetting(name: name.trimmingCharacters(in: .whitespaces), psk: psk.trimmingCharacters(in: .whitespaces))
        guard entry.channel != nil else { return "The key must be base64, as the Meshtastic app shows it (for example AQ==)." }
        guard !meshChannels.contains(entry) else { return nil }
        meshChannels.append(entry)
        channelsChanged()
        station?.log("Meshtastic channel added: \(entry.name)")
        return nil
    }

    /// Adds the preset's default public channel (its name with key "AQ==").
    public func addDefaultMeshChannel(_ preset: MeshtasticPreset) {
        addMeshChannel(name: preset.displayName, psk: "AQ==")
    }

    public func removeMeshChannel(_ entry: MeshChannelSetting) {
        meshChannels.removeAll { $0 == entry }
        channelsChanged()
        station?.log("Meshtastic channel removed: \(entry.name)")
    }

    public var keyring: MeshtasticKeyring { MeshtasticKeyring(channels: meshChannels.compactMap(\.channel)) }

    private func channelsChanged() {
        save(meshChannels, to: channelsURL, privateFile: true)
        rebuildRegistry()
        restartLive()
    }

    private func rebuildRegistry() {
        registry = .station(policy: policy, keyring: keyring, marsAndCAP: settings.marsAndCAP, rtty: settings.rtty)
    }

    private func save(_ value: some Encodable, to url: URL?, privateFile: Bool) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        if privateFile {
            // Channel keys: readable by the owner only.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    // MARK: Live decoding

    /// The settings with D-STAR added while it is the Listen mode.
    private var liveSettings: DecoderSettings {
        var live = settings
        if station?.audio.readsDStar == true {
            live.dstarLive = true
            // What is listened to, wherever its own switch looks.
            live.places["dstar"] = nil
        }
        return live
    }

    /// Listen is on, so what is read there is also heard.
    var isListenOn: Bool { station?.audio.enabled ?? false }

    /// The decoder runs because it is the Listen mode, so it stays there.
    func isListenModeDecoder(_ id: String) -> Bool { id == "dstar" && station?.audio.readsDStar == true }

    /// D-STAR is being decoded, by its switch or as the Listen mode.
    public var isDStarLive: Bool { liveSettings.dstarLive }

    /// The mode's decoder may run at this frequency.
    func canRead(_ mode: DigitalMode, at hertz: Double) -> Bool {
        if mode == .freedv {
            let half = FreeDVDecoder.halfWidthHz
            if case .allowed = policy.check(FreeDVDecoder.descriptor, lowerHz: hertz - half, upperHz: hertz + half) { return true }
            return false
        }
        guard let decoder = registry.descriptors.first(where: { $0.id == mode.rawValue }) else { return false }
        return decoder.allowedBands?.contains { $0.contains(hertz) } ?? true
    }

    /// D-STAR became the Listen mode, or stopped being it.
    func listenModeChanged() {
        guard !settings.dstarLive else { return }
        restartLive()
    }

    /// How D-STAR on the Listen frequency is doing, for the Listen section.
    var dstarListenStatus: String {
        guard let station, station.sourceName != nil else { return "Waiting for a receiver or a recording." }
        if station.selfTest.isRunning { return SelfTestController.pausedText }
        if let job = jobs.first(where: { $0.id.hasPrefix("dstar") }) { return Self.sentence(job.text { _ in "" }) }
        return Self.sentence(planNotes.first { $0.contains("D-STAR") } ?? "starting")
    }

    private static func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst() + (text.hasSuffix(".") ? "" : ".")
    }

    /// The last D-STAR transmission on the Listen frequency: its callsigns,
    /// and the message and data that came with them.
    var dstarListenEntries: [DecodeLogEntry] {
        guard let vfo = station?.audio.demod.vfoFrequency else { return [] }
        let here = entries.suffix(200).filter {
            $0.decoderID == DStarDecoder.id && abs($0.frequencyHz - vfo) <= DecoderFrequencies.dstarChannelHz / 2
        }
        guard let start = here.lastIndex(where: { $0.fields["kind"] == "header" }) else { return Array(here.suffix(3)) }
        return Array(here[start...].prefix(1) + here[(start + 1)...].suffix(2))
    }

    private func restartLive() {
        let engine = engine
        if liveSettings.anyLive {
            // What the change does not touch goes on: a picture takes minutes.
            Task { await engine.planAgain() }
        } else {
            Task { await engine.reset() }
            jobs = []
            planNotes = []
        }
        updateLoop()
    }

    private func updateLoop() {
        guard liveSettings.anyLive else {
            loop?.cancel()
            loop = nil
            jobs = []
            endPictures()
            return
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step(waits: false)
                guard let tick = self?.tick else { return }
                try? await Task.sleep(for: tick)
            }
        }
    }

    /// One pass of the live loop: new samples into the bands, decode what is due.
    /// - Parameter waits: until all decoders are done. The loop does not: each
    ///   one's results come in when it has them.
    func step(waits: Bool = true, isSecond: Bool = false) async {
        if station?.selfTest.isRunning == true { return await pauseForSelfTest() }
        // A recording plays at its own times, so the decoders that go by the
        // clock (FT8, FT4 and WSPR) wait for a receiver.
        guard liveSettings.anyLive, let station, station.receiver != nil || station.sourceName != nil else {
            if !jobs.isEmpty { jobs = [] }
            endPictures()
            await engine.reset()
            return
        }
        let isRecording = station.receiver == nil
        var settings = liveSettings
        if isRecording {
            settings.ft8Live = false
            settings.ft4Live = false
            settings.wsprLive = false
        }
        let filter = station.audio.demod.mode.passband(bandwidth: station.audio.demod.bandwidth)
        let deliver: DecoderEngine.Delivery = { [weak self] events in await self?.receive(events) }
        let result = await engine.step(capture: station.capture, channel: station.displayedChannel, settings: settings,
                                       registry: registry, usableHalfWidth: (isRecording ? 0.9 * station.captureRate : station.usableWidth) / 2,
                                       analysisBand: settings.usesAnalysisBand ? station.manualBand : nil,
                                       listenHz: settings.onListenFrequency ? station.audio.demod.vfoFrequency : nil,
                                       listenFilter: filter.low ... filter.high, now: Date().timeIntervalSince1970,
                                       isRecording: isRecording, notches: station.notches.decoderBands,
                                       deliver: waits ? nil : deliver)
        // The self-test took the receiver while this ran.
        if station.selfTest.isRunning { return await pauseForSelfTest() }
        // All decoders were turned off while this ran.
        guard liveSettings.anyLive else { return }
        if let plan = result.newPlan { applyPlan(plan, goingOn: result.goingOn) }
        apply(result.events)
        // New decoders start once the plan is known here.
        if !waits, !isSecond, result.newPlan != nil, !Task.isCancelled { await step(waits: false, isSecond: true) }
    }

    /// Takes what one decoder found. It may have been replaced meanwhile:
    /// its messages count, but its status and its part of a picture do not.
    func receive(_ events: [DecoderPipelineEvent]) {
        guard station?.selfTest.isRunning != true else { return }
        apply(events.filter { event in
            switch event {
            case let .decoded(jobID, list): return list.first?.picture == nil || jobs.contains { $0.id == jobID }
            case let .window(jobID, _, _, _), let .failed(jobID, _): return jobs.contains { $0.id == jobID }
            }
        })
    }

    /// The settings stay as they are, so the next step after the test makes
    /// a new plan.
    private func pauseForSelfTest() async {
        if !jobs.isEmpty { jobs = [] }
        if planNotes != [SelfTestController.pausedText] { planNotes = [SelfTestController.pausedText] }
        await engine.reset()
    }

    /// - Parameter goingOn: jobs that go on with the text of an earlier one, by its ID.
    func applyPlan(_ plan: DecoderPlan, goingOn: [String: String] = [:]) {
        let before = jobs
        jobs = plan.jobs.map { job in
            var status = before.first { $0.id == goingOn[job.id] } ?? DecodeJobStatus(id: job.id, label: job.label)
            (status.id, status.label, status.problem) = (job.id, job.label, nil)
            (status.decoderID, status.lowerHz, status.upperHz) = (job.decoderID, job.lowerHz, job.upperHz)
            status.followsListen = job.followsListen
            return status
        }
        endPictures(except: Set(goingOn.filter { $0.key == $0.value }.keys))
        planNotes = plan.blocked.map { "\($0.label): not decoded, " + $0.reasons.joined(separator: "; ") } + plan.notes
        let names = plan.jobs.map(\.label).joined(separator: ", ")
        station?.log(names.isEmpty ? "Live decoding: nothing to decode in this capture" : "Live decoding: " + names)
        for b in plan.blocked { station?.log("\(b.label) blocked by the privacy policy") }
    }

    func apply(_ events: [DecoderPipelineEvent]) {
        for event in events {
            switch event {
            case let .decoded(jobID, list) where list.first?.decoderID == ADSBDecoder.id:
                // Thousands of frames a minute: they go in the aircraft list, not the log.
                let heard = Self.track(list, in: &tracker)
                // A recording is old news: map programs and feeders take what they get for now.
                if station?.receiver != nil { aircraftOutput.send(heard) }
                aircraft = tracker.aircraft
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    jobs[i].total += list.count
                    jobs[i].aircraft = aircraft.count
                }
            case let .decoded(jobID, list) where list.first?.decoderID == RadiosondeDecoder.id:
                Self.track(list, in: &sondes)
                balloons = sondes.sondes
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    jobs[i].total += list.count
                    jobs[i].balloons = balloons.count
                }
            case let .decoded(jobID, list) where list.first?.picture != nil:
                let finished = addPictures(Self.live(list), jobID: jobID)
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].total += finished }
            case let .decoded(jobID, list):
                let listed = add(Self.live(list))
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].total += listed }
            case let .window(jobID, end, count, heard):
                if jobID.hasPrefix(ADSBDecoder.id) {
                    tracker.forget(before: end)
                    aircraft = tracker.aircraft
                }
                if jobID.hasPrefix(RadiosondeDecoder.id) {
                    sondes.forget(before: end)
                    balloons = sondes.sondes
                }
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    // A signal that goes on after it was read is still being read,
                    // such as a D-STAR radio repeating its message.
                    if count > 0 || heard && jobs[i].isReading { jobs[i].lastRead = end }
                    jobs[i].lastWindow = end
                    jobs[i].lastCount = count
                    jobs[i].hearsSignal = heard
                    jobs[i].problem = nil
                    if jobID.hasPrefix(ADSBDecoder.id) { jobs[i].aircraft = aircraft.count }
                    if jobID.hasPrefix(RadiosondeDecoder.id) { jobs[i].balloons = balloons.count }
                }
            case let .failed(jobID, text):
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].problem = text }
            }
        }
    }

    nonisolated private static func live(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        list.map { entry in
            var entry = entry
            entry.isLive = true
            return entry
        }
    }

    /// Adds pictures, or what has come of them since. Returns how many are
    /// finished now; those get a line in the log.
    @discardableResult
    func addPictures(_ list: [DecodeLogEntry], jobID: String?) -> Int {
        var finished = 0
        for var entry in list {
            guard let picture = entry.picture else { continue }
            entry.picture = nil
            let key = entry.fields["picture"], mode = entry.fields["mode"] ?? ""
            if let i = pictures.lastIndex(where: { jobID != nil && $0.jobID == jobID && $0.key == key && !$0.picture.isFinished }) {
                (pictures[i].picture, pictures[i].text, pictures[i].snrDB) = (picture, entry.text, entry.snrDB)
            } else if let i = pictures.lastIndex(where: {
                // A recording that plays in a loop, or a box read twice.
                $0.source == entry.source && $0.mode == mode && $0.picture.isFinished && abs($0.time.timeIntervalSince(entry.time)) < 1
            }) {
                if picture.rows > pictures[i].picture.rows { (pictures[i].picture, pictures[i].text) = (picture, entry.text) }
                continue
            } else if jobID != nil, pictures.contains(where: { shown in
                // The bands of a standard frequency and of Listen can overlap, and both then hold the same sender.
                shown.jobID != jobID && jobs.contains { $0.id == shown.jobID } && shown.mode == mode
                    && abs(shown.frequencyHz - entry.frequencyHz) < 100
                    && abs(shown.time.timeIntervalSince(entry.time)) < SSTVModulator.duration(of: mode) ?? 0
            }) {
                continue
            } else {
                pictures.append(ReceivedPicture(id: nextID, jobID: jobID, key: key, time: entry.time, source: entry.source,
                                                frequencyHz: entry.frequencyHz, snrDB: entry.snrDB, mode: mode, text: entry.text, picture: picture))
                nextID += 1
                if pictures.count > Self.maximumPictures { pictures.removeFirst(pictures.count - Self.maximumPictures) }
            }
            if picture.isFinished {
                finished += 1
                add([entry])
            }
        }
        return finished
    }

    /// Ends pictures whose job has stopped, as far as they have come.
    private func endPictures(except going: Set<String> = []) {
        for i in pictures.indices where !pictures[i].picture.isFinished && !going.contains(pictures[i].jobID ?? "") {
            pictures[i].picture.isFinished = true
            pictures[i].text = pictures[i].text.replacingOccurrences(of: "SSTV picture", with: "Part of an SSTV picture")
                .replacingOccurrences(of: " rows so far", with: " rows")
        }
    }

    public func removePicture(_ id: ReceivedPicture.ID) {
        pictures.removeAll { $0.id == id }
        if shownPicture == id { shownPicture = nil }
    }

    public func clearPictures() {
        pictures = []
        shownPicture = nil
    }

    /// Returns how many lines it added: repeats and pieces of a line do not count.
    @discardableResult
    private func add(_ list: [DecodeLogEntry]) -> Int {
        var list = list, added = 0
        if !settings.showUndecodedLoRa { list.removeAll { $0.fields["status"] == "undecoded" } }
        // A recording that plays in a loop brings the same signals again.
        list.removeAll(where: isListed)
        nameHashedCalls(&list)
        guard !list.isEmpty else { return 0 }
        for i in list.indices {
            if joinData(list[i]) || DigitalCallLines.join(list[i], into: &entries) { continue }
            list[i].id = nextID
            nextID += 1
            entries.append(list[i])
            added += 1
        }
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
        for entry in list where entry.decoderID == MeshtasticSignalDecoder.id { recordNode(entry) }
        return added
    }

    /// Puts names to the stations that FT8 and FT4 messages give only as a
    /// hash, from the call signs heard so far and in this list.
    private func nameHashedCalls(_ list: inout [DecodeLogEntry]) {
        let ids = ["ft8", FT4Decoder.id]
        for entry in list where ids.contains(entry.decoderID) { heardCalls.learn(entry.fields, frequencyHz: entry.frequencyHz, time: entry.time) }
        for i in list.indices where ids.contains(list[i].decoderID) {
            var entry = list[i]
            heardCalls.name(text: &entry.text, fields: &entry.fields, frequencyHz: entry.frequencyHz, time: entry.time)
            list[i] = entry
        }
    }

    /// Adds a FreeDV transmission. Its call sign is told as soon as it is read,
    /// and its length at the end, on the same line.
    func addListened(_ new: DecodeLogEntry) {
        let same = entries.lastIndex {
            $0.decoderID == new.decoderID && $0.source == new.source && $0.fields["callsign"] == new.fields["callsign"]
                && abs($0.time.timeIntervalSince(new.time)) < 1
        }
        guard let same else {
            add([new])
            return
        }
        // A recording that plays in a loop brings the same signals again.
        guard new.fields["seconds"] != nil, entries[same].fields["seconds"] == nil else { return }
        let id = entries[same].id
        entries[same] = new
        entries[same].id = id
    }

    /// The FreeDV transmissions heard last around the Listen frequency.
    var freeDVListenEntries: [DecodeLogEntry] {
        guard let vfo = station?.audio.demod.vfoFrequency else { return [] }
        return Array(entries.suffix(200).filter {
            $0.decoderID == FreeDVDecoder.descriptor.id && abs($0.frequencyHz - vfo) <= FreeDVDecoder.halfWidthHz
        }.suffix(3))
    }

    /// Whether an FT8, FT4 or WSPR message, a D-STAR line or a character of live text is in the log already, at the same time.
    private func isListed(_ new: DecodeLogEntry) -> Bool {
        if DecoderPipeline.byCharacter.contains(new.decoderID) {
            return entries.contains {
                $0.decoderID == new.decoderID && ($0.source == new.source || abs($0.frequencyHz - new.frequencyHz) < 30)
                    && $0.time <= new.time && new.time < $0.end
            }
        }
        // Only live bands, whose source is their label: a box decoded twice lists its messages twice.
        if ["ft8", FT4Decoder.id, "wspr"].contains(new.decoderID), new.source.hasPrefix(new.decoderID.uppercased() + " ") {
            // Read again after a decoder was turned on or off or told to look
            // elsewhere (its label changes then), or the receiver was retuned.
            return entries.contains {
                $0.decoderID == new.decoderID && $0.source.hasPrefix(new.decoderID.uppercased() + " ")
                    // A name may have been put to a hash in its text since.
                    && ($0.fields["bits"] ?? $0.text) == (new.fields["bits"] ?? new.text)
                    && abs($0.time.timeIntervalSince(new.time)) < 5 && abs($0.frequencyHz - new.frequencyHz) < 10
            }
        }
        if new.decoderID == APRSDecoder.id {
            return entries.contains {
                $0.decoderID == new.decoderID && $0.source == new.source && $0.fields["raw"] == new.fields["raw"] && abs($0.time.timeIntervalSince(new.time)) < 0.1
            }
        }
        if new.decoderID == FSKDecoder.liveID {
            // Read again after the receiver or the searched band moved.
            let near = entries.suffix(200).filter { $0.decoderID == new.decoderID && abs($0.frequencyHz - new.frequencyHz) < 50 }
            if new.fields["kind"] == "bits" { return near.contains { $0.fields["kind"] == "bits" && $0.time <= new.time.addingTimeInterval(0.01) && new.end <= $0.end.addingTimeInterval(0.01) } }
            guard let last = near.last, near.last(where: { $0.fields["kind"] == "summary" })?.text == new.text else { return false }
            return abs(new.time.timeIntervalSince(last.end)) < 60
        }
        if new.decoderID == SELCALDecoder.id {
            // Read again after the receiver or the searched band moved.
            func isLive(_ source: String) -> Bool { source.hasPrefix("SELCAL ") }
            return entries.contains {
                $0.decoderID == new.decoderID && $0.text == new.text && ($0.source == new.source || isLive($0.source) && isLive(new.source))
                    && abs($0.time.timeIntervalSince(new.time)) < 1.5 && abs($0.frequencyHz - new.frequencyHz) < 50
            }
        }
        guard new.decoderID == DStarDecoder.id, let kind = new.fields["kind"] else { return false }
        let t = new.time.timeIntervalSince1970
        return entries.contains { old in
            guard old.decoderID == new.decoderID, old.source == new.source, old.fields["kind"] == kind else { return false }
            let start = old.time.timeIntervalSince1970
            if kind == "data" { return t >= start - 0.05 && t <= (old.fields["until"].flatMap(Double.init) ?? start) + 0.05 }
            return old.text == new.text && abs(t - start) < 0.05
        }
    }

    /// Live Morse comes a character at a time. Adds one to the line it
    /// continues; false when it starts a new one: after a pause of 3 s (15
    /// dots, if longer), or on another frequency.
    private func joinMorse(_ piece: DecodeLogEntry) -> Bool {
        // The source names the Listen frequency, which may move meanwhile.
        guard let i = entries.lastIndex(where: { $0.decoderID == piece.decoderID }),
              abs(entries[i].frequencyHz - piece.frequencyHz) < 30, entries[i].text.count < 1_000 else { return false }
        let speed = piece.fields["wpm"].flatMap(Double.init) ?? 20
        let gap = piece.time.timeIntervalSince(entries[i].end)
        guard gap >= 0, gap < max(3, 15 * 1.2 / max(speed, 1)) else { return false }
        entries[i].text += (piece.fields["word"] == "true" ? " " : "") + piece.text
        entries[i].fields["wpm"] = piece.fields["wpm"]
        entries[i].fields["until"] = String(piece.end.timeIntervalSince1970)
        entries[i].snrDB = piece.snrDB
        return true
    }

    nonisolated static let backspace: Character = "\u{8}"

    /// Live radioteletype, PSK31 and MFSK16 also come a character at a time.
    /// A line ends where the sender ended it, or after a pause.
    private func joinTeleprint(_ piece: DecodeLogEntry) -> Bool {
        if piece.fields["line"] != "new",
           let i = entries.lastIndex(where: { $0.decoderID == piece.decoderID }),
           abs(entries[i].frequencyHz - piece.frequencyHz) < 40, entries[i].text.count < 1_000 {
            let gap = piece.time.timeIntervalSince(entries[i].end)
            // Characters may overlap a little where the sender runs fast.
            if gap > -0.05, gap < RTTYDecoder.pause {
                if piece.text.first == Self.backspace { _ = entries[i].text.popLast() } else { entries[i].text += piece.text }
                entries[i].fields["until"] = String(piece.end.timeIntervalSince1970)
                entries[i].snrDB = piece.snrDB
                return true
            }
        }
        return piece.text == " " || piece.text.first == Self.backspace
    }

    /// D-STAR slow data comes in pieces of 0.42 s. Adds a piece to the
    /// log line it continues; false when it starts a new one.
    private func joinData(_ piece: DecodeLogEntry) -> Bool {
        if piece.decoderID == CWDecoder.liveID { return joinMorse(piece) }
        if [RTTYDecoder.liveID, PSK31Decoder.liveID, MFSK16Decoder.liveID].contains(piece.decoderID) { return joinTeleprint(piece) }
        guard piece.decoderID == DStarDecoder.id, piece.fields["kind"] == "data",
              let i = entries.lastIndex(where: { $0.source == piece.source && $0.fields["kind"] == "data" }),
              entries[i].text.count < 1_000 else { return false }
        let last = entries[i].fields["until"].flatMap(Double.init) ?? entries[i].time.timeIntervalSince1970
        let gap = piece.time.timeIntervalSince1970 - last
        guard gap > 0, gap < 0.6 else { return false }
        let hex = (entries[i].fields["hex"] ?? "") + (piece.fields["hex"] ?? "")
        entries[i].fields["hex"] = hex
        entries[i].fields["until"] = String(piece.time.timeIntervalSince1970)
        entries[i].text = DStarDecoder.dataText(hex: hex)
        return true
    }

    @discardableResult
    nonisolated static func track(_ list: [DecodeLogEntry], in tracker: inout AircraftTracker) -> [HeardFrame] {
        list.compactMap { entry in
            guard let frame = entry.fields["raw"].flatMap(ModeSFrame.init(hex:)) else { return nil }
            let power = entry.fields["powerDBFS"].flatMap(Double.init)
            let aircraft = tracker.add(frame, at: entry.time, powerDBFS: power, snrDB: entry.snrDB)
            return HeardFrame(frame: frame, aircraft: aircraft, time: entry.time, powerDBFS: power)
        }
    }

    /// One log line per aircraft for the frames of a box.
    nonisolated static func perAircraft(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        var tracker = AircraftTracker()
        track(list, in: &tracker)
        return tracker.all.compactMap { aircraft in
            guard var line = list.first else { return nil }
            line.time = aircraft.firstHeard
            line.snrDB = aircraft.snrDB
            line.text = aircraft.summary
            line.fields = ["address": aircraft.id]
            return line
        }
    }

    public func clearAircraft() {
        tracker.clear()
        aircraft = []
        for i in jobs.indices { jobs[i].aircraft = 0 }
    }

    public func clearBalloons() {
        sondes.clear()
        balloons = []
        for i in jobs.indices { jobs[i].balloons = 0 }
    }

    private func recordNode(_ entry: DecodeLogEntry) {
        guard let sender = entry.fields["sender"] else { return }
        var node = meshNodes.first { $0.id == sender } ?? MeshNodeSummary(
            id: sender, firstHeard: entry.time, lastHeard: entry.time, packets: 0, frequencyHz: entry.frequencyHz)
        node.lastHeard = max(node.lastHeard, entry.time)
        node.packets += 1
        node.preset = entry.fields["preset"]
        node.frequencyHz = entry.frequencyHz
        node.hops = entry.fields["hops"].flatMap(Int.init)
        if node.hops == 0 {
            node.directPowerDBFS = entry.fields["powerDBFS"].flatMap(Double.init)
            node.directSNRDB = entry.snrDB
        }
        if let long = entry.fields["longName"] { node.longName = long }
        if let short = entry.fields["shortName"] { node.shortName = short }
        meshNodes.removeAll { $0.id == sender }
        meshNodes.insert(node, at: 0)
    }

    public func clearLog() {
        entries = []
        meshNodes = []
        for i in jobs.indices { jobs[i].total = 0 }
    }

    /// Entries matching the search text, newest first.
    public var filteredEntries: [DecodeLogEntry] {
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = needle.isEmpty ? entries : entries.filter {
            $0.text.lowercased().contains(needle) || $0.source.lowercased().contains(needle)
        }
        return list.reversed()
    }

    // MARK: One-off decodes

    /// Decoders offered for a waterfall selection.
    public var selectionDecoders: [SelectionDecoder] {
        var list: [SelectionDecoder] = [SelectionDecoder(id: "ft8", name: "FT8"), SelectionDecoder(id: FT4Decoder.id, name: "FT4"),
                                        SelectionDecoder(id: "wspr", name: "WSPR"),
                                        SelectionDecoder(id: ALEDecoder.id, name: "ALE"),
                                        SelectionDecoder(id: CWDecoder.id, name: "CW (Morse)"),
                                        SelectionDecoder(id: RTTYDecoder.id, name: "RTTY"),
                                        SelectionDecoder(id: FSKDecoder.id, name: "FSK (Shift, Speed and Bits)"),
                                        SelectionDecoder(id: PSK31Decoder.id, name: "PSK31"), SelectionDecoder(id: MFSK16Decoder.id, name: "MFSK16"),
                                        SelectionDecoder(id: APRSDecoder.id, name: "APRS (Packet Radio)"),
                                        SelectionDecoder(id: SSTVDecoder.id, name: "SSTV (Pictures)"),
                                        SelectionDecoder(id: SELCALDecoder.id, name: "SELCAL (Aircraft Calls)"),
                                        SelectionDecoder(id: DStarDecoder.id, name: "D-STAR"), SelectionDecoder(id: P25Decoder.id, name: "P25"),
                                        SelectionDecoder(id: FusionDecoder.id, name: "System Fusion"),
                                        SelectionDecoder(id: ADSBDecoder.id, name: "ADS-B"),
                                        SelectionDecoder(id: RadiosondeDecoder.id, name: "Weather Balloon (Radiosonde)")]
        for preset in settings.meshPresets {
            list.append(SelectionDecoder(id: DecoderPlan.meshID(preset), name: "Meshtastic \(preset.displayName)"))
        }
        return list
    }

    /// The same decoders, grouped by modulation as the signal library lists it.
    public var selectionDecoderGroups: [SelectionDecoderGroup] {
        let library = try? EncodingLibrary.bundled.get(), all = selectionDecoders
        let families: [EncodingFamily?] = all.map { library?.family(ofDecoder: $0.id) }
        return (EncodingFamily.allCases.map(Optional.some) + [nil]).compactMap { family in
            let list = zip(all, families).filter { $0.1 == family }.map(\.0)
            return list.isEmpty ? nil : SelectionDecoderGroup(name: family?.name ?? "Other", decoders: list)
        }
    }

    /// Runs one decoder on the ⇧-drag box (its band and time), from the
    /// raw IQ buffer. For Meshtastic the box's center is taken as the
    /// channel frequency.
    public func decodeSelection(decoderID: String) async {
        let registry = registry
        let name = registry.decoders[decoderID]?.descriptor.name ?? decoderID
        tab = decoderID == SSTVDecoder.id ? "pictures" : "log"
        lastResult = "Looking for \(name) in the box…"
        let box = station?.activeSelection?.id
        let run = startBox(box, decoderID: decoderID, name: name)
        guard let station, let region = station.selection else {
            lastResult = "Draw a box on the waterfall first (⇧-drag over the signal)."
            return
        }
        let source = station.activeSelection?.name ?? "Selection"
        guard let signal = await station.rawSignal(of: region), let fc = signal.slice.centerFrequency else {
            lastResult = "\(name): nothing was decoded, because the raw signal of \(source) is no longer in memory. Draw a box on newer signal, "
                + "or raise Raw I/Q buffer (now \(Int(station.historySettings.iqSeconds)) s) under Raw Signal in the sidebar's Signals tab."
                + (station.pausedShortfallText.map { " " + $0 } ?? "")
            finishBox(box, run: run, summary: lastResult ?? "")
            station.log("\(name) on \(source): the raw signal is no longer in memory")
            return
        }
        let slice = signal.slice
        let part = Double(slice.count) / Double(max(region.samples.count, 1))
        let lo = region.frequency.lowerBound, hi = region.frequency.upperBound
        // A recording's own time, or the clock's for a receiver.
        let start = signal.startTime + Date.timeIntervalBetween1970AndReferenceDate
        let anchor = signal.anchor.flatMap { $0.source == .recording ? $0 : nil }
        let length = (signal.reception == nil ? station.fileSource?.recording : signal.reception?.recording)?.sampleCount
        var (outcome, text) = await Task.detached(priority: .userInitiated) {
            Self.decodeBox(registry: registry, decoderID: decoderID, samples: slice.samples, sampleRate: slice.sampleRate,
                           captureCenter: fc, lowerHz: lo, upperHz: hi, startTime: start)
        }.value
        var found: [DecodeLogEntry] = []
        var times: [String: [Date]] = [:]
        if case let .decoded(messages) = outcome {
            for m in messages {
                let time = anchor.map {
                    Self.recordedTime(ofSample: slice.startIndex + Int(m.timeOffset * slice.sampleRate), anchor: $0, length: length)
                } ?? start + m.timeOffset
                let entry = DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: time), decoderID: m.decoderID, source: source,
                                           frequencyHz: m.frequencyHz, snrDB: m.snrDB, text: m.text, fields: m.fields, picture: m.picture)
                // A box over the point where a recording starts again holds the same signal twice.
                // Aircraft may say the same again within milliseconds, so for them it must be the same moment.
                let content = m.fields["raw"] ?? m.text, margin = decoderID == ADSBDecoder.id ? 5e-6 : 0.05
                if anchor != nil, times[content, default: []].contains(where: { abs($0.timeIntervalSince(entry.time)) < margin }) { continue }
                times[content, default: []].append(entry.time)
                found.append(entry)
            }
            if found.count < messages.count {
                outcome = .decoded(Array(messages.prefix(found.count)))
                text = Self.resultText(outcome, decoderID: decoderID, name: name)
                    + " The recording starts again inside the box; what repeats is counted once."
            }
        }
        lastResult = text + (part < 0.95 ? " Only \(Int(100 * part))% of the box was still in memory." : "")
        station.log("Decode Selection on \(source): " + text)
        if decoderID == ADSBDecoder.id { found = Self.perAircraft(found) }
        if decoderID == RadiosondeDecoder.id { found = Self.perBalloon(found) }
        finishBox(box, run: run, summary: lastResult ?? text, found: found)
        if decoderID == SSTVDecoder.id {
            shownPicture = nil
            addPictures(found, jobID: nil)
        } else {
            add(found)
        }
    }

    /// When a sample of a played recording was recorded, seconds since 1970.
    /// Each time round, the stream's samples count on past the recording's `length`.
    nonisolated static func recordedTime(ofSample index: Int, anchor: TimeAnchor, length: Int?) -> Double {
        anchor.recordedTime(ofSample: index, length: length)
    }

    /// Runs one decoder on a box cut from any raw signal (the raw IQ buffer,
    /// or the samples an inspector holds), and says how it went. For
    /// Meshtastic the box's center is taken as the channel frequency.
    nonisolated static func decodeBox(registry: DecoderRegistry, decoderID: String, samples: [Float], sampleRate: Double, captureCenter: Double,
                                      lowerHz: Double, upperHz: Double, startTime: Double?) -> (outcome: DecodeOutcome, text: String) {
        guard let descriptor = registry.decoders[decoderID]?.descriptor else {
            return (.unknownDecoder(decoderID), resultText(.unknownDecoder(decoderID), decoderID: decoderID, name: decoderID))
        }
        let name = descriptor.name
        func failed(_ text: String) -> (DecodeOutcome, String) { (.failed(text), text) }
        var lo = lowerHz, hi = upperHz
        var decimation: Int?
        if let preset = MeshtasticPreset.allCases.first(where: { DecoderPlan.meshID($0) == decoderID }) {
            let center = (lo + hi) / 2
            lo = center - preset.bandwidthHz / 2
            hi = center + preset.bandwidthHz / 2
            decimation = DecoderPlan.meshDecimation(sampleRate: sampleRate, bandwidthHz: preset.bandwidthHz)
            if decimation == nil {
                return failed("\(name) could not look: it needs a sample rate that is a whole multiple of \(FrequencyLabel.khz(preset.bandwidthHz)), "
                    + "at least twice it, and this signal has \(FrequencyLabel.khz(sampleRate)).")
            }
        }
        if decoderID == CWDecoder.id, hi - lo < 400 {
            // A tight box around one signal leaves no noise to compare it with.
            let center = (lo + hi) / 2
            (lo, hi) = (center - 200, center + 200)
        }
        if decoderID == ADSBDecoder.id, lo < ADSBDecoder.band.upperBound, hi > ADSBDecoder.band.lowerBound {
            // One channel, wider than most boxes: the box only says when.
            lo = ADSBDecoder.band.lowerBound
            hi = ADSBDecoder.band.upperBound
            decimation = max(1, Int(sampleRate / 2.9e6))
        }
        if decoderID == RadiosondeDecoder.id, hi - lo < DecoderFrequencies.sondeLeastHz {
            // Room for all of the signal, and for a box drawn on one side of it.
            let center = (lo + hi) / 2, half = DecoderFrequencies.sondeLeastHz / 2
            (lo, hi) = (center - half, center + half)
        }
        if decoderID == RTTYDecoder.id, hi - lo < 3_000 {
            // Room for noise beside the tones, and for a box drawn on one side of them.
            (lo, hi) = (lo - 150, hi + 150)
        }
        var samples = samples, cut = ""
        if decoderID == FSKDecoder.id {
            guard hi - lo <= Self.fskBoxHz else {
                return failed("FSK can search \(FrequencyLabel.khz(Self.fskBoxHz)) at most, and this box is wider. Draw a narrower one around the two tones.")
            }
            // Room for noise beside the tones.
            let room = max(200, 0.15 * (hi - lo))
            (lo, hi) = (lo - room, hi + room)
            // A long box of a wide band holds more than can be searched in reasonable time.
            let most = Int(Self.fskBoxSamples / (2.5 * (hi - lo)) * sampleRate)
            if samples.count / 2 > most {
                samples = Array(samples[..<(2 * most)])
                cut = " Only the first \(Int(Double(most) / sampleRate)) s of the box were searched."
            }
        }
        if decoderID == PSK31Decoder.id || decoderID == MFSK16Decoder.id, hi - lo < 3_000 {
            // Room for noise beside the signal, and for a box drawn a little off it.
            (lo, hi) = (lo - 100, hi + 100)
        }
        if decoderID == APRSDecoder.id, hi - lo < DecoderFrequencies.aprsChannelHz {
            // The whole channel, whatever the box shows of it.
            let center = (lo + hi) / 2, half = DecoderFrequencies.aprsChannelHz / 2
            (lo, hi) = (center - half, center + half)
        }
        if decoderID == SSTVDecoder.id {
            if hi - lo < 3_600 {
                // Sideband, with the sync pulses that show only faintly.
                (lo, hi) = (lo - 600, hi + 600)
            } else if hi - lo < 11_500 {
                // Wide enough for FM; both ways are tried.
                let center = (lo + hi) / 2
                (lo, hi) = (center - 5_750, center + 5_750)
            }
        }
        if decoderID == SELCALDecoder.id {
            let band = DecoderFrequencies.selcalBand(lo ... hi)
            (lo, hi) = (band.lowerBound, band.upperBound)
        }
        if decoderID == FT4Decoder.id, hi - lo < 3_000 {
            // Room for noise beside the tones, and for a box drawn a little off them.
            (lo, hi) = (lo - 50, hi + 50)
        }
        if sampleRate < descriptor.minimumSampleRate {
            return failed("\(name) could not look: it needs a sample rate of at least \(FrequencyLabel.khz(descriptor.minimumSampleRate)), "
                + "and this signal has \(FrequencyLabel.khz(sampleRate)).")
        }
        let outcome = decodeBand(registry: registry, decoderID: decoderID, samples: samples, sampleRate: sampleRate,
                                 captureCenter: captureCenter, lowerHz: lo, upperHz: hi, decimation: decimation, startTime: startTime)
        // Only looked at when it matters, and only where decoding is allowed.
        var hears = false
        if case .decoded([]) = outcome, decoderID == DStarDecoder.id {
            let block = IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: captureCenter, startIndex: 0)
            hears = DStarDecoder.hearsSignal(DecoderInput(block: block, lowerHz: lo, upperHz: hi, startTime: nil))
        }
        if case .decoded([]) = outcome, decoderID == RTTYDecoder.id,
           let channel = Channel(from: samples, sampleRate: sampleRate, offset: (lo + hi) / 2 - captureCenter, bandwidth: hi - lo,
                                 decimation: max(1, Int(sampleRate / max(2.5 * (hi - lo), 1_000)))),
           let shift = RTTYDecoder.twoToneShift(DecoderInput(
               block: IQBlock(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: (lo + hi) / 2, startIndex: 0),
               lowerHz: lo, upperHz: hi)) {
            return (outcome, "There is a two-tone (FSK) signal in this box, its tones about \(Int((shift / 10).rounded()) * 10) Hz apart, but no RTTY text "
                + "was found in it. It may be encrypted, or send another code. Decode the box with FSK to see its speed and bits.")
        }
        return (outcome, resultText(outcome, decoderID: decoderID, name: name, hearsSignal: hears) + cut)
    }

    /// The widest box searched for two-tone signals, and the most samples of one (at 2.5 a hertz).
    nonisolated static let fskBoxHz = 100_000.0, fskBoxSamples = 3e6

    /// One or two sentences on how a one-off decode of a box went, for
    /// wherever it was asked for.
    nonisolated static func resultText(_ outcome: DecodeOutcome, decoderID: String, name: String, hearsSignal: Bool = false) -> String {
        switch outcome {
        case let .decoded(messages) where !messages.isEmpty && decoderID == SSTVDecoder.id:
            return "SSTV: found \(messages.count) \(messages.count == 1 ? "picture" : "pictures") in this box."
        case let .decoded(messages) where !messages.isEmpty && decoderID == FSKDecoder.id:
            let count = messages.filter { $0.fields["kind"] == "summary" }.count
            return "FSK: found \(count) two-tone \(count == 1 ? "signal" : "signals") in this box."
        case let .decoded(messages) where !messages.isEmpty:
            return "\(name): read \(messages.count) \(messages.count == 1 ? "message" : "messages") in this box."
        case .decoded where hearsSignal:
            return "There is a \(name) signal in this box, but nothing in it could be read. It is too weak, or the box leaves out its start."
        case .decoded:
            var text = "No \(name) found in this box."
            switch decoderID {
            case "ft8": text += " The box must take in a whole 15-second transmission."
            case FT4Decoder.id: text += " The box must take in a whole transmission, about 5 seconds long."
            case CWDecoder.id: text += " The box must take in at least 3 characters, with evenly sent dots and dashes."
            case RTTYDecoder.id:
                text += " The box must take in both tones and at least 5 characters. If RTTY Settings are not on Automatic, they must match the signal."
            case FSKDecoder.id: text += " The box must take in both tones and at least 60 bits: about 2 seconds at 50 baud."
            case PSK31Decoder.id: text += " The box must take in at least 5 characters, about 2 seconds of typing."
            case MFSK16Decoder.id: text += " The box must take in all 16 tones (about 250 Hz) and at least 5 seconds."
            case APRSDecoder.id: text += " The box must take in a whole packet, about 1 second, and be centered on the channel."
            case SSTVDecoder.id: text += " The box must take in the start of a picture, or at least 10 seconds of one."
            case SELCALDecoder.id: text += " The box must take in the carrier and both pairs of tones above it, about 3 seconds."
            case ALEDecoder.id: text += " The box must take in a whole burst, with the signal in the middle of its width."
            case "wspr": text += " The box must take in a whole transmission of nearly 2 minutes."
            case ADSBDecoder.id: text += " The signals may be too weak, or the sample rate too low: 5 MS/s or more reads best."
            case P25Decoder.id: text += " The box must take in at least half a second. Phase 1 can be read, not Phase 2 or another digital mode."
            case FusionDecoder.id: text += " The box must take in at least 1 second of the signal."
            case RadiosondeDecoder.id:
                text += " The box must take in at least 1 second of the signal. The Vaisala RS41 and GRAW DFM kinds can be read, which the US weather service uses."
            default: text += " The signal may be another kind, or too weak."
            }
            return text
        case let .blocked(reasons):
            return "\(name) is not allowed here: " + reasons.joined(separator: "; ") + "."
        case let .unknownDecoder(id):
            return "No decoder \(id)."
        case let .failed(text):
            return "\(name) failed: \(text)"
        }
    }

    /// Cuts a band out of wideband IQ and runs a decoder on it.
    nonisolated static func decodeBand(registry: DecoderRegistry, decoderID: String, samples: [Float], sampleRate: Double,
                                       captureCenter: Double, lowerHz: Double, upperHz: Double, decimation: Int?,
                                       startTime: Double?) -> DecodeOutcome {
        guard let descriptor = registry.decoders[decoderID]?.descriptor else { return .unknownDecoder(decoderID) }
        // Check before demodulating anything; the registry checks again.
        if case let .blocked(reasons) = registry.policy.check(descriptor, lowerHz: lowerHz, upperHz: upperHz) {
            return .blocked(reasons: reasons)
        }
        let bandwidth = decoderID == ADSBDecoder.id ? DecoderFrequencies.adsbFilterHz : max(upperHz - lowerHz, 1)
        let center = (lowerHz + upperHz) / 2
        let d = decimation ?? max(1, Int((sampleRate / max(2.5 * bandwidth, 1.25 * descriptor.minimumSampleRate)).rounded(.down)))
        guard let channel = Channel(from: samples, sampleRate: sampleRate, offset: center - captureCenter, bandwidth: bandwidth,
                                    decimation: d) else { return .failed("nothing to decode") }
        let block = IQBlock(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: center, startIndex: 0)
        return registry.run(decoderID, on: DecoderInput(block: block, lowerHz: lowerHz, upperHz: upperHz, startTime: startTime))
    }

    /// Decodes a whole SigMF recording with every decoder whose band it
    /// covers: FT8, FT4 and WSPR on their standard frequencies (in UTC slots
    /// from the recording's start time), Meshtastic on the chosen presets,
    /// APRS on its channels, SSTV on its usual frequencies, SELCAL in the HF air route bands,
    /// ADS-B on 1090 MHz, weather balloons on 400-406 MHz.
    /// A narrow recording, such as a saved box, is also searched for two-tone (FSK) signals.
    /// Only the first capture segment is used if the recording was retuned.
    public func decodeRecording(url: URL) {
        guard !isDecodingRecording else { return }
        isDecodingRecording = true
        recordingProgress = 0
        lastResult = nil
        tab = "log"
        var all = settings
        // The whole recording, wherever the live decoders look.
        all.places = [:]
        all.ft8Live = true
        all.ft4Live = true
        all.wsprLive = true
        all.meshLive = true
        all.adsbLive = true
        all.aprsLive = true
        all.sstvLive = true
        all.sondeLive = true
        all.selcalLive = true
        let registry = registry
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.recordingProgress = fraction }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DecoderController.decodeRecordingFile(url: url, settings: all, registry: registry, progress: report)
            }.value
            isDecodingRecording = false
            recordingProgress = 1
            switch result {
            case let .success((events, plan)):
                apply(events)
                let count = events.reduce(0) { n, e in if case let .decoded(_, list) = e { return n + list.count } else { return n } }
                var text = "\(url.deletingPathExtension().lastPathComponent): \(count) decoded"
                let places = (events.contains { if case .decoded("fsk", _) = $0 { return true } else { return false } } ? ["FSK"] : []) + plan.jobs.map(\.label)
                text += places.isEmpty ? ". No FT8, FT4, WSPR, APRS, SELCAL, Meshtastic, ADS-B or weather balloon frequency is inside this recording. For D-STAR, P25 or System Fusion, open the recording and turn on its live decoder." : " on " + places.joined(separator: ", ") + "."
                let notes = plan.blocked.map { "\($0.label) blocked by the privacy policy" } + plan.notes
                if !notes.isEmpty { text += " " + notes.joined(separator: " ") }
                if plan.jobs.contains(where: { $0.decoderID == ADSBDecoder.id }) { text += " The Aircraft tab lists \(aircraft.count) aircraft." }
                if plan.jobs.contains(where: { $0.decoderID == RadiosondeDecoder.id }) { text += " Balloons on the Balloons tab: \(balloons.count)." }
                lastResult = text
                station?.log("Decoded recording \(url.lastPathComponent): \(count) messages")
            case let .failure(error):
                lastResult = "Could not decode \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    nonisolated static func decodeRecordingFile(url: URL, settings: DecoderSettings, registry: DecoderRegistry,
                                                progress: @escaping @Sendable (Double) -> Void)
        -> Result<([DecoderPipelineEvent], DecoderPlan), Error> {
        do {
            let recording = try SigMFRecording(url: url)
            guard let fc = recording.centerFrequency else {
                return .failure(SigMFError.missingField("core:frequency"))
            }
            let reader = try SigMFSampleReader(recording: recording)
            let plan = DecoderPlan.make(settings: settings, centerHz: fc, sampleRate: recording.sampleRate,
                                        mostJobs: .max, registry: registry)
            let t0 = recording.metadata.startDate?.timeIntervalSince1970 ?? 0
            let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: fc, sampleRate: recording.sampleRate,
                                           timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: t0, sampleRate: recording.sampleRate),
                                           sourceName: recording.name)
            let end = recording.metadata.captureStarts.dropFirst().first { $0 > 0 } ?? recording.sampleCount
            var events: [DecoderPipelineEvent] = []
            if recording.sampleRate <= 1.25 * fskBoxHz {
                let half = 0.4 * recording.sampleRate
                // The sides of a saved box are empty.
                let band = SavedBand.limits(of: recording.metadata) ?? fc - half ... fc + half
                let count = min(end, Int(fskBoxSamples))
                let samples = try SampleConverter.complexFloats(from: reader.readRaw(at: 0, count: count), datatype: recording.datatype)
                if case let .decoded(found) = registry.run(FSKDecoder.id, on: DecoderInput(
                    block: IQBlock(samples: samples, sampleRate: recording.sampleRate, centerFrequency: fc, startIndex: 0),
                    lowerHz: max(band.lowerBound, fc - half), upperHz: min(band.upperBound, fc + half), startTime: t0)), !found.isEmpty {
                    events.append(.decoded(jobID: "fsk", found.enumerated().map { i, m in
                        // Numbers the pipeline does not use.
                        DecodeLogEntry(id: -1 - i, time: Date(timeIntervalSince1970: t0 + m.timeOffset), decoderID: m.decoderID, source: recording.name,
                                       frequencyHz: m.frequencyHz, snrDB: m.snrDB, text: m.text, fields: m.fields)
                    }))
                }
            }
            guard !plan.jobs.isEmpty else { return .success((events, plan)) }
            var index = 0
            let chunk = DecoderPlan.pieceLength(sampleRate: recording.sampleRate, atMost: 1 << 20)
            while index < end {
                let count = min(chunk, end - index)
                let data = try reader.readRaw(at: index, count: count)
                let samples = try SampleConverter.complexFloats(from: data, datatype: recording.datatype)
                events += pipeline.ingest(samples, startIndex: index) ?? []
                index += count
                progress(Double(index) / Double(end))
            }
            events += pipeline.finish()
            return .success((events, plan))
        } catch {
            return .failure(error)
        }
    }

    // MARK: Flipper Zero

    /// Reads a Marauder pcap or serial log. Only access point beacons and
    /// probe responses are listed; probing clients are counted, not shown,
    /// because their addresses identify people's phones.
    public func importFlipper(url: URL) {
        do {
            let summary = try FlipperImport.load(contentsOf: url)
            wifi = WiFiImport(fileName: url.lastPathComponent, survey: summary.survey, skipped: summary.skipped, truncated: summary.truncated)
            let aps = summary.survey.accessPoints.count
            lastResult = "\(url.lastPathComponent): \(aps) access points" + (summary.truncated ? " (the file ends early)" : "") + "."
            station?.log("Imported Flipper Marauder scan \(url.lastPathComponent): \(aps) access points")
            tab = "wifi"
        } catch {
            lastResult = "Could not read \(url.lastPathComponent) as a Marauder pcap or log: \(error.localizedDescription)"
        }
    }

    public func clearWiFi() { wifi = nil }

    // MARK: Export

    /// The log as CSV (UTC and local times), for File > Export in the window.
    public func csv(_ list: [DecodeLogEntry]? = nil, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = DecodeClock.csvFormatter(timeZone)
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["time_utc,time_local,decoder,source,frequency_hz,snr_db,message"]
        for e in list ?? entries {
            let snr = e.snrDB.map { String(format: "%.1f", $0) } ?? ""
            lines.append([formatter.string(from: e.time), local.string(from: e.time), e.decoderID, quote(e.source),
                          String(format: "%.1f", e.frequencyHz), snr, quote(e.text)].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The aircraft list as CSV (UTC and local times).
    public func aircraftCSV(timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = DecodeClock.csvFormatter(timeZone)
        var lines = ["address,flight,registration,type,altitude_ft,altitude_source,on_ground,speed_kn,speed_kind,direction_deg,vertical_rate_ft_min,"
            + "latitude,longitude,position_time_utc,position_time_local,squawk,relayed,snr_db,messages,"
            + "first_heard_utc,first_heard_local,last_heard_utc,last_heard_local"]
        func number(_ x: Double?, _ digits: Int = 0) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "" }
        for a in aircraft {
            var row: [String] = [a.id, a.flight ?? "", a.registration ?? "", a.category.map { "\"\($0)\"" } ?? ""]
            row += [a.altitudeFeet.map(String.init) ?? "", a.altitudeFeet == nil ? "" : a.altitudeIsGPS ? "gps" : "pressure", a.onGround ? "yes" : "no"]
            row += [number(a.velocity?.knots), a.velocity?.knots == nil ? "" : a.velocity?.kind == .ground ? "ground" : "air"]
            row += [number(a.velocity?.direction), number(a.velocity?.verticalRate)]
            row += [number(a.position?.latitude, 5), number(a.position?.longitude, 5)]
            row += [a.positionTime.map(formatter.string) ?? "", a.positionTime.map(local.string) ?? ""]
            row += [a.squawk ?? "", a.origin == .aircraft ? "no" : "yes", number(a.snrDB, 1), String(a.frames)]
            row += [formatter.string(from: a.firstHeard), local.string(from: a.firstHeard)]
            row += [formatter.string(from: a.lastHeard), local.string(from: a.lastHeard)]
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// The live decoding state, off the main actor. Every job of the plan has
/// its own lane: a pipeline with that one job, and its own place in the raw
/// IQ buffer. Lanes run side by side, so a slow decoder holds up no other.
actor DecoderEngine {
    struct StepResult {
        var events: [DecoderPipelineEvent] = []
        var newPlan: DecoderPlan?
        /// Jobs of the new plan that go on with the text of an earlier one, by its ID.
        var goingOn: [String: String] = [:]
    }
    /// Takes what a lane found, as soon as it is found.
    typealias Delivery = @Sendable ([DecoderPipelineEvent]) async -> Void

    /// Used by one task at a time: its own while `task` is set, else the engine.
    private final class Lane: @unchecked Sendable {
        let job: DecodeJob
        let pipeline: DecoderPipeline
        let follower: RingFollower
        init(job: DecodeJob, pipeline: DecoderPipeline, follower: RingFollower) {
            (self.job, self.pipeline, self.follower) = (job, pipeline, follower)
        }
    }

    /// What the engine knows of a lane without looking inside it.
    private struct LaneState {
        var lane: Lane
        var task: Task<Void, Never>?
        /// The turn it last ran in: the one that waited longest goes first.
        var turn = 0
        var isReceivingPicture = false
        /// Retuned under it, or it fell out of the buffer: it starts again.
        var hasFailed = false
    }

    private var lanes: [LaneState] = []
    /// Replaced lanes still at work. They count as busy.
    private var leaving = 0
    private var turn = 0
    /// What was found since the last step that gives its events back.
    private var found: [(job: Int, events: [DecoderPipelineEvent])] = []
    private var timeBase: DecoderTimeBase?
    /// The center and sample rate the plan was made for; nil without a plan.
    private var tuning: (hz: Double, rate: Double)?
    /// The Listen frequency the plan was made for.
    private var planListenHz: Double?
    /// The Listen filter it was made for.
    private var planFilter: ClosedRange<Double>?
    /// The analysis band it was made for.
    private var planBand: ClosedRange<Double>?

    /// The settings changed: make a new plan at the next step.
    private var isStale = false
    /// A picture is received on the band of an earlier Listen frequency,
    /// which is kept until the picture ends.
    private var heldJob: String?
    /// Changes when everything starts over.
    private var generation = 0

    /// At most this many lanes work at once, so that half of the Mac stays
    /// free for the display, the sound and other programs.
    private let maximumBusy: Int

    init(maximumBusy: Int = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) { self.maximumBusy = maximumBusy }

    func planAgain() { isStale = true }

    func reset() {
        generation += 1
        leaving += lanes.filter { $0.task != nil }.count
        lanes = []
        found = []
        tuning = nil
        timeBase = nil
        heldJob = nil
        planListenHz = nil
    }

    /// Most samples read from the buffer per step before starting over
    /// (decoding fell far behind).
    static let maximumBacklogSeconds = 30.0

    /// Plans again if something changed, and sets every lane that has nothing
    /// to do on the new samples.
    /// - Parameter deliver: takes the events of each lane when it has them,
    ///   and the step waits for none. A step with a new plan does not start
    ///   the new lanes then, so that the caller knows the plan before their
    ///   first events: call again. Without it the step waits for all lanes and returns their events.
    func step(capture: SourceEngine, channel: Int, settings: DecoderSettings, registry: DecoderRegistry,
              usableHalfWidth: Double?, analysisBand: ClosedRange<Double>? = nil, listenHz: Double? = nil,
              listenFilter: ClosedRange<Double> = -300 ... 300, now: Double, isRecording: Bool = false,
              notches: [NotchBand] = [], deliver: Delivery? = nil) async -> StepResult {
        var result = StepResult()
        guard let range = capture.sampleRange(channel: channel), !range.isEmpty,
              let probe = capture.slice(channel: channel, range: (range.upperBound - 1) ..< range.upperBound),
              let fc = probe.centerFrequency, probe.sampleRate > 0 else { return result }
        let rate = probe.sampleRate
        // A recording that jumped counts its samples anew, and no wall clock
        // puts its times right: everything starts over, the clock too.
        if isRecording, lanes.contains(where: \.hasFailed) || timeBase.map({ range.upperBound < $0.referenceIndex }) ?? false { reset() }
        let heldEnded = heldJob.map { id in !lanes.contains { $0.lane.job.id == id && $0.isReceivingPicture } } ?? false
        let isSameTuning = tuning.map { $0.hz == fc && $0.rate == rate } ?? false
        if !isSameTuning || isStale || heldEnded || lanes.contains(where: \.hasFailed) || planListenHz != listenHz || planBand != analysisBand
            || (settings.inListenFilter && planFilter != listenFilter) {
            var plan = DecoderPlan.make(settings: settings, centerHz: fc, sampleRate: rate, usableHalfWidth: usableHalfWidth,
                                        listenHz: listenHz, listenFilter: listenFilter, analysisBand: analysisBand, registry: registry)
            planListenHz = listenHz
            planBand = analysisBand
            planFilter = listenFilter
            // What a move of the Listen frequency does not touch goes on as it
            // was. Tuning a little should not break up a text either: then the
            // new lane goes on after its last character. Both keep the old clock.
            let old = isSameTuning ? lanes : []
            isStale = false
            heldJob = nil
            // Tuning a little must not cut off a picture either: its band stays until it ends.
            if let job = old.first(where: { $0.isReceivingPicture && !DecoderFrequencies.isStandardSSTV($0.lane.job.id) })?.lane.job,
               let i = plan.jobs.firstIndex(where: { $0.decoderID == SSTVDecoder.liveID && !DecoderFrequencies.isStandardSSTV($0.id) }),
               plan.jobs[i] != job, plan.jobs[i].lowerHz < job.upperHz, job.lowerHz < plan.jobs[i].upperHz {
                plan.jobs[i] = job
                heldJob = job.id
            }
            // Text goes on from where its lane stops, so that one must be done.
            let replaced = old.filter { state in !plan.jobs.contains(state.lane.job) && DecoderPipeline.byCharacter.contains(state.lane.job.decoderID) }
            let before = generation
            for state in replaced { await state.task?.value }
            guard generation == before else { return result }

            let base = (isSameTuning ? timeBase : nil) ?? DecoderTimeBase(referenceIndex: range.upperBound, referenceTime: now, sampleRate: rate)
            // Not from before the receiver was tuned here: that is another signal.
            let tuned = capture.ring(channel: channel)?.segment(at: range.upperBound - 1)?.startIndex ?? range.lowerBound
            var next: [LaneState] = []
            for job in plan.jobs {
                // As it is now, not as it was before the wait.
                if isSameTuning, let same = lanes.first(where: { $0.lane.job == job && !$0.hasFailed }) {
                    next.append(same)
                    result.goingOn[job.id] = job.id
                    continue
                }
                var one = plan
                one.jobs = [job]
                let pipeline = DecoderPipeline(plan: one, registry: registry, centerHz: fc, sampleRate: rate, timeBase: base)
                let from = replaced.first { $0.lane.job.decoderID == job.decoderID }
                let goingOn = from.map { pipeline.goOn(from: $0.lane.pipeline) } ?? [:]
                result.goingOn.merge(goingOn) { a, _ in a }
                // Far enough back to decode the slot under way, if the buffer
                // still holds it. The one before may have been a few seconds behind.
                let back: Double
                switch job.timing {
                case let .slotted(period, preroll, length): back = min(period, length) + preroll + 1
                case let .continuous(longest, preamble): back = longest + preamble + 1 + (goingOn.isEmpty ? 0 : 3)
                }
                let start = range.upperBound - Int(min(back, Self.maximumBacklogSeconds) * rate)
                // Starting may reach back the whole backlog, so there is room
                // beyond it. Lost samples read as silence, so slots keep their time.
                let follower = RingFollower(engine: capture, tuner: channel, maximumLag: Self.maximumBacklogSeconds + 10,
                                            from: max(range.lowerBound, tuned, start), gaps: .silence)
                next.append(LaneState(lane: Lane(job: job, pipeline: pipeline, follower: follower)))
            }
            leaving += lanes.filter { state in state.task != nil && !next.contains { $0.lane === state.lane } }.count
            lanes = next
            tuning = (fc, rate)
            timeBase = base
            result.newPlan = plan
        }
        // Keep slot timing on the wall clock if the sample clock wanders.
        // A recording can pause, so its count of samples is the only clock.
        if !isRecording, let base = timeBase, abs(base.time(ofSample: range.upperBound) - now) > 0.5 {
            timeBase = DecoderTimeBase(referenceIndex: range.upperBound, referenceTime: now, sampleRate: rate)
        }
        guard let tuning, let timeBase else { return result }
        turn += 1
        let pass = Pass(capture: capture, end: range.upperBound, tuning: tuning, timeBase: timeBase, isRecording: isRecording,
                        notches: notches)
        if let deliver {
            // Listen may move at every step: what does not follow it goes on meanwhile.
            start(pass, newToo: result.newPlan == nil, deliver: deliver)
            return result
        }
        // All of them, a few at a time.
        while true {
            start(pass, newToo: true, deliver: nil)
            guard let busy = lanes.first(where: { $0.task != nil })?.task else { break }
            await busy.value
        }
        result.events += found.sorted { $0.job < $1.job }.flatMap(\.events)
        found = []
        return result
    }

    /// What the lanes of one step have in common.
    private struct Pass: Sendable {
        var capture: SourceEngine
        /// Index past the last sample to read.
        var end: Int
        var tuning: (hz: Double, rate: Double)
        var timeBase: DecoderTimeBase
        var isRecording: Bool
        /// What the decoders leave out, radio frequencies.
        var notches: [NotchBand]
    }

    /// Starts the lanes that have not run in this turn, as many as may work at once.
    /// - Parameter newToo: also the ones that have never run.
    private func start(_ pass: Pass, newToo: Bool, deliver: Delivery?) {
        var free = maximumBusy - leaving - lanes.filter { $0.task != nil }.count
        let waiting = lanes.indices.filter { i in
            let state = lanes[i]
            return state.task == nil && !state.hasFailed && state.turn < turn && (newToo || state.turn > 0)
        }.sorted { lanes[$0].turn < lanes[$1].turn }
        for i in waiting {
            guard free > 0 else { return }
            free -= 1
            lanes[i].turn = turn
            let lane = lanes[i].lane
            lanes[i].task = Task.detached(priority: .medium) { [weak self] in
                let (events, isWhole) = Self.advance(lane, pass)
                let isReceiving = lane.pipeline.isReceivingPicture(lane.job.id)
                // Told before the lane counts as done: whoever waits for it knows all it found.
                if let deliver, !events.isEmpty { await deliver(events) }
                await self?.finished(lane, isReceivingPicture: isReceiving, hasFailed: !isWhole, keep: deliver == nil ? events : [])
            }
        }
    }

    private func finished(_ lane: Lane, isReceivingPicture: Bool, hasFailed: Bool, keep events: [DecoderPipelineEvent]) {
        guard let i = lanes.firstIndex(where: { $0.lane === lane }) else {
            leaving = max(0, leaving - 1)
            return
        }
        lanes[i].task = nil
        lanes[i].isReceivingPicture = isReceivingPicture
        lanes[i].hasFailed = hasFailed
        if !events.isEmpty { found.append((i, events)) }
    }

    /// Reads a lane's new samples. False when it can't go on: retuned
    /// meanwhile, fell out of the buffer, or a stream that started over.
    /// The next step starts it again on the newest samples.
    private static func advance(_ lane: Lane, _ pass: Pass) -> ([DecoderPipelineEvent], Bool) {
        lane.pipeline.retime(pass.timeBase)
        lane.pipeline.setNotches(pass.notches)
        let piece = DecoderPlan.pieceLength(sampleRate: pass.tuning.rate, atMost: 1 << 21)
        var events: [DecoderPipelineEvent] = []
        var position = lane.follower.nextIndex ?? pass.end
        while position < pass.end, let block = lane.follower.next(limit: min(piece, pass.end - position)) {
            guard block.centerFrequency == pass.tuning.hz, block.sampleRate == pass.tuning.rate,
                  let more = lane.pipeline.ingest(block.samples, startIndex: block.startIndex) else { return (events, false) }
            events += pass.isRecording ? more.map { atRecordedTime($0, pass.timeBase, pass.capture, lane.follower.tuner) } : more
            position = block.startIndex + block.count
        }
        return (events, true)
    }

    /// Puts an event at the time it was recorded, if the recording says when.
    private static func atRecordedTime(_ event: DecoderPipelineEvent, _ base: DecoderTimeBase, _ capture: SourceEngine, _ channel: Int) -> DecoderPipelineEvent {
        func recorded(_ date: Date) -> Date {
            let index = base.referenceIndex + Int(((date.timeIntervalSince1970 - base.referenceTime) * base.sampleRate).rounded())
            guard let anchor = capture.timeAnchor(channel: channel, near: index) else { return date }
            return Date(timeIntervalSince1970: anchor.time(ofSample: index))
        }
        switch event {
        case let .decoded(jobID, list):
            return .decoded(jobID: jobID, list.map { entry in
                var entry = entry
                entry.time = recorded(entry.time)
                return entry
            })
        case let .window(jobID, end, count, heard):
            return .window(jobID: jobID, end: recorded(end), count: count, heard: heard)
        case .failed:
            return event
        }
    }
}
#endif
