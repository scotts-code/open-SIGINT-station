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
import SIGINTOperations
import SIGINTSources
import SIGINTStation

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

/// The decoders as the windows show them: the settings and where they are
/// kept, the open tab, decoding a waterfall selection, and imported Flipper
/// scans. The decoding itself is done by a `DecoderRunner`. Meshtastic
/// bodies are read only for channels the user added; the list starts empty.
@MainActor
@Observable
public final class DecoderController {
    public var settings: DecoderSettings {
        didSet {
            guard settings != oldValue else { return }
            save(settings, to: settingsURL, privateFile: false)
            runner.change(to: settings)
        }
    }
    /// Meshtastic channels the user is a member of. Empty until they add one.
    public private(set) var meshChannels: [MeshChannelSetting] = []
    /// Runs the decoders and lists what they find.
    public let runner: DecoderRunner
    public var entries: [DecodeLogEntry] { runner.entries }
    public var jobs: [DecodeJobStatus] { runner.jobs }
    public var planNotes: [String] { runner.planNotes }
    public var meshNodes: [MeshNodeSummary] { runner.meshNodes }
    public var aircraft: [Aircraft] { runner.aircraft }
    public var balloons: [Radiosonde] { runner.balloons }
    public var pictures: [ReceivedPicture] { runner.pictures }
    public var isDecodingRecording: Bool { runner.isDecodingRecording }
    public var recordingProgress: Double { runner.recordingProgress }
    /// The station's privacy policy (`StationController.privacyPolicy`), taken when attached.
    public var policy: PrivacyPolicy { runner.policy }
    var registry: DecoderRegistry { runner.registry }

    /// The notes that concern `name`, as its label begins: its own, and that some bands had to be left out.
    nonisolated static func notes(_ notes: [String], about name: String?) -> [String] {
        guard let name else { return notes }
        return notes.filter { $0.hasPrefix(name) || $0.hasPrefix("Only the first") }
    }

    public private(set) var wifi: WiFiImport?
    /// The picture the Pictures tab shows; nil follows the newest.
    public var shownPicture: ReceivedPicture.ID?
    /// The result of the last one-off action (selection or recording decode, import).
    public internal(set) var lastResult: String?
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

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored let settingsURL: URL?
    @ObservationIgnored let channelsURL: URL?

    /// - Parameter directory: the session folder in Application Support;
    ///   nil keeps everything in memory (tests).
    public init(directory: URL?, policy: PrivacyPolicy = .usDefault, panel: DecodePanelState? = nil) {
        self.panel = panel ?? DecodePanelState()
        settingsURL = directory?.appendingPathComponent("decoders.json")
        channelsURL = directory?.appendingPathComponent("mesh-channels.json")
        let saved = settingsURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DecoderSettings.self, from: $0) }
        } ?? DecoderSettings()
        let channels = channelsURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([MeshChannelSetting].self, from: $0) }
        } ?? []
        settings = saved
        meshChannels = channels
        runner = DecoderRunner(settings: saved, keyring: MeshtasticKeyring(channels: channels.compactMap(\.channel)), policy: policy)
    }

    func attach(_ station: StationController) {
        self.station = station
        link.station = station
        freeDV.station = station
        aircraftOutput.station = station
        #if os(macOS) || os(Linux)
        hdRadio.station = station
        #endif
        runner.attach(self, policy: station.privacyPolicy)
    }

    // MARK: Settings and channels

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
        runner.change(keyring: keyring)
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

    /// Listen is on, so what is read there is also heard.
    var isListenOn: Bool { station?.audio.enabled ?? false }

    /// The decoder runs because it is the Listen mode, so it stays there.
    func isListenModeDecoder(_ id: String) -> Bool { id == "dstar" && station?.audio.readsDStar == true }

    /// D-STAR is being decoded, by its switch or as the Listen mode.
    public var isDStarLive: Bool { runner.liveSettings.dstarLive }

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

    /// The FreeDV transmissions heard last around the Listen frequency.
    var freeDVListenEntries: [DecodeLogEntry] {
        guard let vfo = station?.audio.demod.vfoFrequency else { return [] }
        return Array(entries.suffix(200).filter {
            $0.decoderID == FreeDVDecoder.descriptor.id && abs($0.frequencyHz - vfo) <= FreeDVDecoder.halfWidthHz
        }.suffix(3))
    }

    public func removePicture(_ id: ReceivedPicture.ID) {
        runner.removePicture(id)
        if shownPicture == id { shownPicture = nil }
    }

    public func clearPictures() {
        runner.clearPictures()
        shownPicture = nil
    }

    public func clearAircraft() { runner.clearAircraft() }

    public func clearBalloons() { runner.clearBalloons() }

    public func clearLog() { runner.clearLog() }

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
            DecodeOnce.decodeBox(registry: registry, decoderID: decoderID, samples: slice.samples, sampleRate: slice.sampleRate,
                                 captureCenter: fc, lowerHz: lo, upperHz: hi, startTime: start)
        }.value
        var found: [DecodeLogEntry] = []
        var times: [String: [Date]] = [:]
        if case let .decoded(messages) = outcome {
            for m in messages {
                let time = anchor.map {
                    $0.recordedTime(ofSample: slice.startIndex + Int(m.timeOffset * slice.sampleRate), length: length)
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
                text = DecodeOnce.resultText(outcome, decoderID: decoderID, name: name)
                    + " The recording starts again inside the box; what repeats is counted once."
            }
        }
        lastResult = text + (part < 0.95 ? " Only \(Int(100 * part))% of the box was still in memory." : "")
        station.log("Decode Selection on \(source): " + text)
        if decoderID == ADSBDecoder.id { found = FrameLists.perAircraft(found) }
        if decoderID == RadiosondeDecoder.id { found = FrameLists.perBalloon(found) }
        finishBox(box, run: run, summary: lastResult ?? text, found: found)
        if decoderID == SSTVDecoder.id {
            shownPicture = nil
            runner.addPictures(found, jobID: nil)
        } else {
            runner.add(found)
        }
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
        lastResult = nil
        tab = "log"
        runner.decodeRecording(url: url) { [weak self] text in self?.lastResult = text }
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
        DecodedCSV.messages(list ?? entries, timeZone: timeZone)
    }

    /// The aircraft list as CSV (UTC and local times).
    public func aircraftCSV(timeZone: TimeZone = .current) -> String { DecodedCSV.aircraft(aircraft, timeZone: timeZone) }

    /// The balloon list as CSV (UTC and local times).
    public func balloonsCSV(timeZone: TimeZone = .current) -> String { DecodedCSV.balloons(balloons, timeZone: timeZone) }
}

/// What the decoders ask of the station.
extension DecoderController: DecoderStation {
    package var decoderStream: DecoderStream? {
        guard let station, station.receiver != nil || station.sourceName != nil else { return nil }
        let isRecording = station.receiver == nil
        let filter = station.audio.demod.mode.passband(bandwidth: station.audio.demod.bandwidth)
        return DecoderStream(capture: station.capture, tuner: station.displayedChannel, isRecording: isRecording,
                             usableHalfWidth: (isRecording ? 0.9 * station.captureRate : station.usableWidth) / 2,
                             analysisBand: station.manualBand, listenHz: station.audio.demod.vfoFrequency,
                             listenFilter: filter.low ... filter.high, notches: station.notches.decoderBands)
    }

    package var decodingPause: String? { station?.selfTest.isRunning == true ? SelfTestController.pausedText : nil }
    package var listensToDStar: Bool { station?.audio.readsDStar == true }
    // Map programs and feeders take what they get for now, and a recording is old news.
    package func aircraftHeard(_ frames: [HeardFrame]) { if station?.receiver != nil { aircraftOutput.send(frames) } }
    package func log(_ text: String) { station?.log(text) }
}
#endif
