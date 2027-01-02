// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDecode
import SIGINTMesh
import SIGINTStation

/// Runs decoders and lists what they find: live on a station's signal, or
/// over a recording. It needs no window: what it wants, it asks of a
/// `DecoderStation`. Every decode goes through `DecoderRegistry`, so the
/// privacy policy is checked before anything is demodulated (N-12).
@MainActor
@Observable
public final class DecoderRunner {
    /// Changed through `change(to:)`.
    public private(set) var settings: DecoderSettings
    /// Decoded messages, oldest first (the newest `maximumEntries`).
    public internal(set) var entries: [DecodeLogEntry] = []
    /// Bands being decoded live.
    public package(set) var jobs: [DecodeJobStatus] = []
    /// Bands left out of the live plan and why (privacy policy, coverage, sample rate).
    public private(set) var planNotes: [String] = []
    public internal(set) var meshNodes: [MeshNodeSummary] = []
    /// Aircraft heard in the last 5 minutes, in the order they were first heard.
    public internal(set) var aircraft: [Aircraft] = []
    /// Weather balloons heard in the last 4 hours, in the order they were first heard.
    public internal(set) var balloons: [Radiosonde] = []
    /// Pictures received, oldest first (the newest `maximumPictures`), in memory only.
    public internal(set) var pictures: [ReceivedPicture] = []
    public private(set) var isDecodingRecording = false
    public private(set) var recordingProgress: Double = 0

    public static let maximumEntries = 5_000
    public static let maximumPictures = 100

    /// Which bands may be decoded.
    public private(set) var policy: PrivacyPolicy
    /// The Meshtastic channels the user is a member of.
    @ObservationIgnored private var keyring: MeshtasticKeyring
    @ObservationIgnored package private(set) var registry: DecoderRegistry

    @ObservationIgnored package private(set) weak var station: (any DecoderStation)?
    @ObservationIgnored private let engine = DecoderEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored package var tick: Duration = .milliseconds(500)
    /// The time. Tests set their own.
    @ObservationIgnored package var now: () -> Date = { Date() }

    // What the log is put together with (DecodeLog.swift).
    @ObservationIgnored var heardCalls = HashedCalls()
    @ObservationIgnored var nextID = 1
    @ObservationIgnored var tracker = AircraftTracker()
    @ObservationIgnored var sondes = SondeTracker()

    public init(settings: DecoderSettings = DecoderSettings(), keyring: MeshtasticKeyring = MeshtasticKeyring(), policy: PrivacyPolicy = .usDefault) {
        self.settings = settings
        self.keyring = keyring
        self.policy = policy
        registry = .station(policy: policy, keyring: keyring, marsAndCAP: settings.marsAndCAP, rtty: settings.rtty)
    }

    /// Gives it a station, and starts what is switched on.
    package func attach(_ station: any DecoderStation, policy: PrivacyPolicy) {
        self.station = station
        self.policy = policy
        rebuildRegistry()
        updateLoop()
    }

    // MARK: Settings

    package func change(keyring: MeshtasticKeyring) {
        self.keyring = keyring
        rebuildRegistry()
        restartLive()
    }

    /// Changes what is decoded. What the change does not touch goes on.
    package func change(to new: DecoderSettings) {
        let old = settings
        guard new != old else { return }
        settings = new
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

    private func rebuildRegistry() {
        registry = .station(policy: policy, keyring: keyring, marsAndCAP: settings.marsAndCAP, rtty: settings.rtty)
    }

    /// The settings with D-STAR added while it is the Listen mode.
    package var liveSettings: DecoderSettings {
        var live = settings
        if station?.listensToDStar == true {
            live.dstarLive = true
            // What is listened to, wherever its own switch looks.
            live.places["dstar"] = nil
        }
        return live
    }

    /// D-STAR became the Listen mode, or stopped being it.
    package func listenModeChanged() {
        guard !settings.dstarLive else { return }
        restartLive()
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
    package func step(waits: Bool = true) async { await step(waits: waits, isSecond: false) }

    private func step(waits: Bool, isSecond: Bool) async {
        if let pause = station?.decodingPause { return await standStill(pause) }
        guard liveSettings.anyLive, let stream = station?.decoderStream else {
            if !jobs.isEmpty { jobs = [] }
            endPictures()
            await engine.reset()
            return
        }
        var settings = liveSettings
        if stream.isRecording {
            settings.ft8Live = false
            settings.ft4Live = false
            settings.wsprLive = false
        }
        let deliver: DecoderEngine.Delivery = { [weak self] events in await self?.receive(events) }
        let result = await engine.step(capture: stream.capture, channel: stream.tuner, settings: settings,
                                       registry: registry, usableHalfWidth: stream.usableHalfWidth,
                                       analysisBand: settings.usesAnalysisBand ? stream.analysisBand : nil,
                                       listenHz: settings.onListenFrequency ? stream.listenHz : nil,
                                       listenFilter: stream.listenFilter, now: now().timeIntervalSince1970,
                                       isRecording: stream.isRecording, notches: stream.notches, deliver: waits ? nil : deliver)
        // The self-test took the receiver while this ran.
        if let pause = station?.decodingPause { return await standStill(pause) }
        // All decoders were turned off while this ran.
        guard liveSettings.anyLive else { return }
        if let plan = result.newPlan { applyPlan(plan, goingOn: result.goingOn) }
        apply(result.events)
        // New decoders start once the plan is known here.
        if !waits, !isSecond, result.newPlan != nil, !Task.isCancelled { await step(waits: false, isSecond: true) }
    }

    /// Takes what one decoder found. It may have been replaced meanwhile:
    /// its messages count, but its status and its part of a picture do not.
    package func receive(_ events: [DecoderPipelineEvent]) {
        guard station?.decodingPause == nil else { return }
        apply(events.filter { event in
            switch event {
            case let .decoded(jobID, list): return list.first?.picture == nil || jobs.contains { $0.id == jobID }
            case let .window(jobID, _, _, _), let .failed(jobID, _): return jobs.contains { $0.id == jobID }
            }
        })
    }

    /// The settings stay as they are, so the next step after the pause makes
    /// a new plan.
    private func standStill(_ reason: String) async {
        if !jobs.isEmpty { jobs = [] }
        if planNotes != [reason] { planNotes = [reason] }
        await engine.reset()
    }

    /// - Parameter goingOn: jobs that go on with the text of an earlier one, by its ID.
    package func applyPlan(_ plan: DecoderPlan, goingOn: [String: String] = [:]) {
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

    package func removePicture(_ id: ReceivedPicture.ID) {
        pictures.removeAll { $0.id == id }
    }

    package func clearPictures() {
        pictures = []
    }

    package func clearAircraft() {
        tracker.clear()
        aircraft = []
        for i in jobs.indices { jobs[i].aircraft = 0 }
    }

    package func clearBalloons() {
        sondes.clear()
        balloons = []
        for i in jobs.indices { jobs[i].balloons = 0 }
    }

    package func clearLog() {
        entries = []
        meshNodes = []
        for i in jobs.indices { jobs[i].total = 0 }
    }

    // MARK: A recording

    /// Decodes a whole SigMF recording with every decoder whose band it
    /// covers: FT8, FT4 and WSPR on their standard frequencies (in UTC slots
    /// from the recording's start time), Meshtastic on the chosen presets,
    /// APRS on its channels, SSTV on its usual frequencies, SELCAL in the HF air route bands,
    /// ADS-B on 1090 MHz, weather balloons on 400-406 MHz.
    /// A narrow recording, such as a saved box, is also searched for two-tone (FSK) signals.
    /// Only the first capture segment is used if the recording was retuned.
    /// Does nothing while another one is being decoded.
    /// - Parameter done: told how it went, in words.
    package func decodeRecording(url: URL, done: @escaping @MainActor (String) -> Void) {
        guard !isDecodingRecording else { return }
        isDecodingRecording = true
        recordingProgress = 0
        let all = DecodeOnce.recordingSettings(settings), registry = registry
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.recordingProgress = fraction }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DecodeOnce.decodeRecording(url: url, settings: all, registry: registry, progress: report)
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
                station?.log("Decoded recording \(url.lastPathComponent): \(count) messages")
                done(text)
            case let .failure(error):
                done("Could not decode \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
#endif
