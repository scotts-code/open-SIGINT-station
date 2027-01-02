// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// The logic of the Decode panel and of a box's result, apart from their
// views (DecodePanelViews.swift), so it builds and is tested on Linux.
#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDecode
import SIGINTMesh

// MARK: State

/// How the user has the Decode panel under the waterfall.
@MainActor
@Observable
public final class DecodePanelState {
    @ObservationIgnored private let defaults: UserDefaults

    /// The panel is part of the main window (View > Decode Panel).
    public var isShown: Bool { didSet { defaults.set(!isShown, forKey: Keys.hidden) } }
    /// Folded to its header.
    public var folded: Bool { didSet { defaults.set(folded, forKey: Keys.folded) } }
    /// Height of the text, points.
    public private(set) var height: Double { didSet { defaults.set(height, forKey: Keys.height) } }
    /// The decoder picked by the user; while it does not run, the first one is shown.
    public var tab: String?

    public static let defaultHeight = 140.0, minimumHeight = 60.0, maximumHeight = 480.0

    private enum Keys {
        static let hidden = "decodePanel.hidden", folded = "decodePanel.folded", height = "decodePanel.height"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isShown = !defaults.bool(forKey: Keys.hidden)
        folded = defaults.bool(forKey: Keys.folded)
        let saved = defaults.double(forKey: Keys.height)
        height = saved > 0 ? min(max(saved, Self.minimumHeight), Self.maximumHeight) : Self.defaultHeight
    }

    public func setHeight(_ points: Double) { height = min(max(points, Self.minimumHeight), Self.maximumHeight) }

    /// Shows the panel open, at one decoder's text.
    func reveal(_ id: String?) {
        tab = id
        if folded { folded = false }
        if !isShown { isShown = true }
    }
}

// MARK: The decoders

/// A live decoder with its switch: those whose place can be chosen, and the
/// ones with their own frequencies.
struct PanelDecoder: Identifiable {
    var id: String
    var name: String
    var isLive: WritableKeyPath<DecoderSettings, Bool>

    static var all: [PanelDecoder] {
        PlacedDecoder.all.map { PanelDecoder(id: $0.id, name: $0.name, isLive: $0.isLive) }
            + [PanelDecoder(id: "mesh", name: "Meshtastic", isLive: \.meshLive), PanelDecoder(id: "adsb", name: "ADS-B", isLive: \.adsbLive),
               PanelDecoder(id: "radiosonde", name: "Weather balloons", isLive: \.sondeLive)]
    }

    /// The decoder a message came from: "rtty-live" and "rtty" are both "rtty".
    static func key(ofDecoder id: String) -> String {
        if id.hasPrefix(MeshtasticSignalDecoder.id) { return "mesh" }
        return id.hasSuffix("-live") ? String(id.dropLast(5)) : id
    }

    /// These read running text, not messages.
    static let flowing: Set<String> = ["cw", "rtty", "psk31", "mfsk16"]
    /// These go by the clock, and wait while a recording plays.
    static let needClock: Set<String> = ["ft8", "ft4", "wspr"]
}

/// One running decoder in the panel.
struct DecodePanelTab: Identifiable, Equatable {
    var id: String
    var name: String
    var jobs: [DecodeJobStatus] = []
    /// Where it reads and what it is doing, in a line.
    var status: String
    /// Something keeps it from reading.
    var hasProblem = false
    /// D-STAR runs because it is the Listen mode, and stops with it.
    var canStop = true

    var isReading: Bool { jobs.contains(where: \.isReading) }

    /// The Decoders window's tab with more than the panel can show.
    var windowTab: String? {
        switch id {
        case "adsb": return "aircraft"
        case "radiosonde": return "balloons"
        case "sstv": return "pictures"
        case "hdradio": return "hdradio"
        case "mesh": return "mesh"
        default: return nil
        }
    }

    /// Where Listen Here goes: the frequency to tune for the band it reads,
    /// nil where that says nothing (several bands, or it is there already).
    var listenHz: Double? {
        guard jobs.count == 1, let job = jobs.first, !job.followsListen, !["adsb", "mesh", "radiosonde"].contains(id) else { return nil }
        // Sideband modes are tuned at the dial frequency, below the signals.
        switch id {
        case "ft8", "ft4": return job.lowerHz - DecoderFrequencies.ft8Audio.lowerBound
        case "wspr": return job.lowerHz - DecoderFrequencies.wsprAudio.lowerBound
        // A whole route band has no one frequency to listen to.
        case "selcal": return job.upperHz - job.lowerHz > 3_600 ? nil : job.lowerHz - DecoderFrequencies.selcalReach.lowerBound
        default: return (job.lowerHz + job.upperHz) / 2
        }
    }

    /// What the empty text says.
    var emptyText: String {
        switch id {
        case "sstv": return "No picture yet. Each one is listed here, and shown in the Decoders window."
        case "selcal": return hasProblem ? "Nothing can be read here now." : "No call yet. Each aircraft code that is called is listed here."
        case "fsk": return hasProblem ? "Nothing can be read here now." : "No two-tone signal found yet. Its shift, speed and bits are listed here."
        case "adsb": return "No aircraft heard in the last 5 minutes."
        case "radiosonde": return "No balloon heard in the last 4 hours."
        case "hdradio": return "The station's programs are in the Decoders window."
        default: return hasProblem ? "Nothing can be read here now." : "Nothing read yet. Text appears when a \(name) signal is heard."
        }
    }
}

/// A decoder that Add Decoder offers.
struct PanelOffer: Identifiable, Equatable {
    var id: String
    var name: String
    /// Where it would read, "at 7.074 MHz"; nil when it can read nothing now.
    var place: String?

    var title: String { place.map { name + ", " + $0 } ?? name }
}

extension DecoderController {
    /// The running decoders, in the order of the Decode menu.
    var panelTabs: [DecodePanelTab] {
        var tabs: [DecodePanelTab] = []
        for decoder in PanelDecoder.all {
            let isMode = isListenModeDecoder(decoder.id)
            let mine = jobs.filter { $0.key == decoder.id }
            guard settings[keyPath: decoder.isLive] || isMode else { continue }
            let (status, problem) = panelStatus(of: decoder, mine)
            tabs.append(DecodePanelTab(id: decoder.id, name: decoder.name, jobs: mine, status: status, hasProblem: problem, canStop: !isMode))
        }
        #if os(macOS) || os(Linux)
        if hdRadio.isOn {
            var tab = DecodePanelTab(id: "hdradio", name: "HD Radio", status: "")
            switch hdRadio.state {
            case .off: tab.status = "Starting."
            case let .paused(why), let .waiting(why): (tab.status, tab.hasProblem) = (why, true)
            case let .decoding(hz): tab.status = FrequencyLabel.mhz(hz) + ", " + (hdRadio.info.synchronized ? "reading a signal" : "waiting for a signal")
            }
            tabs.append(tab)
        }
        #endif
        return tabs
    }

    /// The tab shown: the one picked, or the first.
    var panelTab: DecodePanelTab? {
        let tabs = panelTabs
        return tabs.first { $0.id == panel.tab } ?? tabs.first
    }

    private func panelStatus(of decoder: PanelDecoder, _ jobs: [DecodeJobStatus]) -> (text: String, isProblem: Bool) {
        guard let first = jobs.first else {
            if let note = planNotes.first(where: { $0.hasPrefix(decoder.name) }) { return (note, true) }
            guard let station, station.receiver != nil || station.sourceName != nil else { return ("Waiting for a receiver or a recording.", true) }
            if station.receiver == nil, PanelDecoder.needClock.contains(decoder.id) {
                return ("\(decoder.name) goes by the clock, so it waits for a receiver. Draw a box on the recording to decode part of it.", true)
            }
            return ("Starting.", false)
        }
        if jobs.count > 1 {
            let places = jobs.map { FrequencyLabel.mhz(($0.lowerHz + $0.upperHz) / 2) }.joined(separator: ", ")
            let reading = jobs.filter(\.isReading).count
            return ("\(jobs.count) bands: \(places). " + (reading == 0 ? "Waiting for a signal." : "Reading on \(reading) now."), jobs.contains { $0.problem != nil })
        }
        var text = LiveDecoderRow.band(of: first) + ", " + first.text { DecodeClock.shared.both($0) } + "."
        if first.followsListen { text += isListenOn ? " Follows Listen." : " Follows the Listen frequency; Listen is off, decoding goes on." }
        return (text, first.problem != nil)
    }

    // MARK: Adding and stopping

    /// The decoders that are off, with where each would read now: what the
    /// plan would do with that one alone.
    var offers: [PanelOffer] {
        var list: [PanelOffer] = []
        for decoder in PanelDecoder.all where !settings[keyPath: decoder.isLive] && !isListenModeDecoder(decoder.id) {
            list.append(PanelOffer(id: decoder.id, name: decoder.name, place: placeNow(of: decoder)))
        }
        return list
    }

    private func placeNow(of decoder: PanelDecoder) -> String? {
        guard let station, let center = station.captureCenter, station.receiver != nil || station.sourceName != nil else { return nil }
        let isRecording = station.receiver == nil
        if isRecording, PanelDecoder.needClock.contains(decoder.id) { return nil }
        var alone = settings
        for other in PanelDecoder.all { alone[keyPath: other.isLive] = other.id == decoder.id }
        let demod = station.audio.demod, filter = demod.mode.passband(bandwidth: demod.bandwidth)
        let plan = DecoderPlan.make(settings: alone, centerHz: center, sampleRate: station.captureRate,
                                    usableHalfWidth: (isRecording ? 0.9 * station.captureRate : station.usableWidth) / 2,
                                    listenHz: demod.vfoFrequency, listenFilter: filter.low ... filter.high,
                                    analysisBand: station.manualBand, registry: registry)
        return Self.place(of: plan.jobs)
    }

    nonisolated static func place(of jobs: [DecodeJob]) -> String? {
        guard let first = jobs.first else { return nil }
        if jobs.count > 1 { return "on \(jobs.count) bands" }
        if first.followsListen { return "at the Listen frequency" }
        // The label ends in the frequency people know the band by.
        return "at " + first.label.split(separator: " ").suffix(2).joined(separator: " ")
    }

    /// Switches a live decoder on, and shows its text in the panel, or off.
    func setLive(_ id: String, _ on: Bool) {
        #if os(macOS) || os(Linux)
        if id == "hdradio" { hdRadio.setOn(on) }
        #endif
        if let decoder = PanelDecoder.all.first(where: { $0.id == id }) { settings[keyPath: decoder.isLive] = on }
        if on { panel.reveal(id) }
    }

    // MARK: Text

    /// What a tab has read, oldest first.
    func panelLines(_ tab: DecodePanelTab) -> [DecodePanelLine] {
        if tab.id == "adsb" {
            return aircraft.map { DecodePanelLine(id: $0.id, time: $0.lastHeard, snrDB: $0.snrDB, text: $0.summary) }
        }
        if tab.id == RadiosondeDecoder.id {
            return balloons.map { DecodePanelLine(id: $0.id, time: $0.lastHeard, frequencyHz: $0.frequencyHz, snrDB: $0.snrDB, text: $0.summary) }
        }
        return DecodePanelLine.lines(entries, key: tab.id)
    }
}

/// A line of the panel: a message with its time, or a line of running text.
struct DecodePanelLine: Identifiable, Equatable {
    var id: String
    /// Over a stretch of running text, where it starts: when and on what frequency.
    var heading: String?
    /// Nil for running text.
    var time: Date?
    var frequencyHz: Double?
    var snrDB: Double?
    var text: String
    /// What `DecodedText` needs to set the app's own words apart.
    var fields: [String: String] = [:]

    /// The most lines kept in view; older ones are in the Decoders window.
    static let most = 300
    /// Running text gets a new heading after a longer pause or a bigger move.
    static let pause = 60.0, move = 100.0

    /// What one live decoder read, oldest first. Boxes and recordings that
    /// were decoded once show their results elsewhere.
    static func lines(_ entries: [DecodeLogEntry], key: String) -> [DecodePanelLine] {
        var mine: [DecodeLogEntry] = []
        for entry in entries.reversed() where entry.isLive && PanelDecoder.key(ofDecoder: entry.decoderID) == key {
            mine.append(entry)
            if mine.count == most { break }
        }
        mine.reverse()
        guard PanelDecoder.flowing.contains(key) else { return mine.map(message) }
        var lines: [DecodePanelLine] = []
        var last: (end: Date, hertz: Double)?
        for entry in mine {
            let goesOn = last.map { entry.time.timeIntervalSince($0.end) < pause && abs(entry.frequencyHz - $0.hertz) < move } ?? false
            let heading = goesOn ? nil : DecodeClock.shared.both(entry.time) + ", " + FrequencyLabel.mhz(entry.frequencyHz)
            lines.append(DecodePanelLine(id: String(entry.id), heading: heading, text: entry.text))
            last = (entry.end, entry.frequencyHz)
        }
        return lines
    }

    /// The lines in the order the app shows them. The heading of a stretch of
    /// running text goes over its newest line, and says when it started.
    static func newestFirst(_ lines: [DecodePanelLine]) -> [DecodePanelLine] {
        var out = lines, heading: String?
        for i in lines.indices {
            if let starts = lines[i].heading { heading = "From " + starts }
            let isLast = i + 1 == lines.count || lines[i + 1].heading != nil
            out[i].heading = isLast ? heading : nil
        }
        return out.reversed()
    }

    static func message(_ entry: DecodeLogEntry) -> DecodePanelLine {
        DecodePanelLine(id: String(entry.id), time: entry.time, frequencyHz: entry.frequencyHz, snrDB: entry.snrDB, text: entry.text, fields: entry.fields)
    }

    /// "03:15:45  7.0752 MHz  12 dB", before a message; empty for running text.
    var prefix: String {
        guard let time else { return "" }
        return [DecodeClock.shared.utcText(time), frequencyHz.map(FrequencyLabel.column), snrDB.map { String(format: "%.0f dB", $0) }]
            .compactMap { $0 }.joined(separator: "  ")
    }

    /// The lines as text to paste elsewhere, to be read from the top: oldest first.
    static func text(_ lines: [DecodePanelLine]) -> String {
        lines.flatMap { line -> [String] in
            [line.heading, line.time == nil ? line.text : line.prefix + "  " + line.text].compactMap { $0 }
        }.joined(separator: "\n")
    }
}

extension DecodeLogEntry {
    /// When its last character was sent, as far as it is known.
    var end: Date {
        fields["until"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            ?? time.addingTimeInterval(fields["end"].flatMap(Double.init) ?? 0)
    }
}

// MARK: A box

/// What a decoder found in a box, shown beside the box.
struct BoxDecode: Equatable {
    var decoderID: String
    var name: String
    /// Tells a later decode of the same box from an earlier one.
    var run: Int
    var isRunning = true
    /// "Looking for CW in the box…", then how it went.
    var summary: String
    var lines: [DecodePanelLine] = []

    /// It found pictures, which the Decoders window shows.
    var hasPictures: Bool { PanelDecoder.key(ofDecoder: decoderID) == "sstv" && !lines.isEmpty }

    static let rowHeight = 16.0, mostTextHeight = 128.0

    /// Height of the text, which scrolls when there is more.
    /// - Parameter width: what the card has for a line.
    func textHeight(width: Double) -> Double {
        // Counted, not measured, like the tags: 7 points a character.
        let across = max(Int(width / 7), 20)
        let rows = lines.reduce(0) { sum, line in
            sum + line.text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + across - 1) / across) } + 1
        }
        return rows == 0 ? 0 : min(Double(rows) * Self.rowHeight + 8, Self.mostTextHeight)
    }

    /// Height the whole card adds to the box's tool bar.
    func height(width: Double) -> Double {
        if isRunning { return 32 }
        let text = textHeight(width: width)
        return 84 + (text > 0 ? text + 6 : 0)
    }
}

extension DecoderController {
    /// Starts a box's result. The number it returns goes with `finishBox`.
    func startBox(_ selection: Int?, decoderID: String, name: String) -> Int {
        boxRuns += 1
        if let selection {
            boxResults[selection] = BoxDecode(decoderID: decoderID, name: name, run: boxRuns, summary: "Looking for \(name) in the box…")
        }
        return boxRuns
    }

    /// Ends it, unless it was closed or another decoder was tried since.
    func finishBox(_ selection: Int?, run: Int, summary: String, found: [DecodeLogEntry] = []) {
        guard let selection, var result = boxResults[selection], result.run == run else { return }
        result.isRunning = false
        result.summary = summary
        result.lines = found.enumerated().map { i, entry in
            var line = DecodePanelLine.message(entry)
            line.id = String(i)
            return line
        }
        boxResults[selection] = result
    }
}
#endif
