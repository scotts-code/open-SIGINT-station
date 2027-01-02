// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode

/// Where a live decoder looks for its signal.
public enum DecoderPlace: String, Codable, CaseIterable, Sendable {
    /// Its standard frequencies or bands inside the capture; APRS and SSTV also look where Listen is.
    case usual
    /// For APRS and SSTV: their standard frequencies alone, wherever Listen is.
    case standard
    /// The Listen frequency or filter only, whether Listen is on or off.
    case listen
    /// The analysis band only.
    case analysis
}

/// A live decoder whose place can be chosen. The others, such as ADS-B, work
/// on one frequency only.
public struct PlacedDecoder: Sendable, Identifiable {
    /// The start of its jobs' IDs, before the "@".
    public var id: String
    public var name: String
    /// The places it can look, its usual one first.
    public var places: [DecoderPlace]
    /// Its usual place takes in the Listen frequency.
    var listensByDefault: Bool
    /// The Listen filter matters to it, not only the frequency.
    var searchesFilter: Bool
    nonisolated(unsafe) var isLive: WritableKeyPath<DecoderSettings, Bool>

    /// In the order of the Decode menu.
    public static let all: [PlacedDecoder] = [
        standard("ft8", "FT8", \.ft8Live), standard("ft4", "FT4", \.ft4Live), standard("wspr", "WSPR", \.wsprLive),
        onListen("dstar", "D-STAR", \.dstarLive, filter: false), onListen(P25Decoder.id, "P25", \.p25Live, filter: false),
        onListen(FusionDecoder.id, "System Fusion", \.fusionLive, filter: false),
        onListen("cw", "CW", \.cwLive, filter: false),
        onListen("rtty", "RTTY", \.rttyLive, filter: true), onListen("fsk", "FSK", \.fskLive, filter: true),
        onListen("psk31", "PSK31", \.psk31Live, filter: true),
        onListen("mfsk16", "MFSK16", \.mfsk16Live, filter: true),
        PlacedDecoder(id: "aprs", name: "APRS", places: [.usual, .standard, .listen, .analysis], listensByDefault: true, searchesFilter: false, isLive: \.aprsLive),
        PlacedDecoder(id: "sstv", name: "SSTV", places: [.usual, .standard, .listen, .analysis], listensByDefault: true, searchesFilter: true, isLive: \.sstvLive),
        PlacedDecoder(id: "selcal", name: "SELCAL", places: [.usual, .listen, .analysis], listensByDefault: false, searchesFilter: false, isLive: \.selcalLive),
    ]

    private static func standard(_ id: String, _ name: String, _ path: WritableKeyPath<DecoderSettings, Bool>) -> PlacedDecoder {
        PlacedDecoder(id: id, name: name, places: [.usual, .listen, .analysis], listensByDefault: false, searchesFilter: true, isLive: path)
    }

    private static func onListen(_ id: String, _ name: String, _ path: WritableKeyPath<DecoderSettings, Bool>, filter: Bool) -> PlacedDecoder {
        PlacedDecoder(id: id, name: name, places: [.listen, .analysis], listensByDefault: true, searchesFilter: filter, isLive: path)
    }

    func usesListen(at place: DecoderPlace) -> Bool { place == .listen || place == .usual && listensByDefault }

    /// What the pop-up button calls a place.
    public func title(of place: DecoderPlace) -> String {
        switch place {
        case .usual: return listensByDefault ? "Standard frequencies and Listen" : "Standard frequencies"
        case .standard: return "Standard frequencies"
        case .listen: return searchesFilter ? "Listen filter" : "Listen frequency"
        case .analysis: return "Analysis band"
        }
    }
}

/// A frequency and a filter's edges from it.
struct ListenPlace: Equatable {
    var hertz: Double
    var filter: ClosedRange<Double>

    var width: Double { filter.upperBound - filter.lowerBound }
    var band: ClosedRange<Double> { (hertz + filter.lowerBound) ... (hertz + filter.upperBound) }
}

/// One live decoder in the Decoders window: where it looks, and what each of
/// its bands is doing.
struct LiveDecoderRow: Equatable, Identifiable {
    var id: String
    var name: String
    /// Nil for a decoder that works on one frequency only.
    var place: DecoderPlace?
    var jobs: [DecodeJobStatus]
    /// It reads where Listen is set, and Listen is off.
    var listenIsOff: Bool

    /// The exact band a job reads, "3.5731 to 3.5761 MHz".
    static func band(of job: DecodeJobStatus) -> String {
        String(format: "%.4f to %.4f MHz", job.lowerHz / 1e6, job.upperHz / 1e6)
    }

    /// The closed list in one line: "FT8: standard frequencies, RTTY: Listen
    /// filter". Where no choice was made for it, the decoder's name alone.
    static func summary(_ rows: [LiveDecoderRow]) -> String {
        rows.map { row in
            guard let place = row.place, let decoder = PlacedDecoder.all.first(where: { $0.id == row.id }) else { return row.name }
            let title = decoder.title(of: place)
            // "Listen" is a name and keeps its capital.
            return row.name + ": " + (title.hasPrefix("Listen") ? title : title.prefix(1).lowercased() + title.dropFirst())
        }.joined(separator: ", ")
    }

    /// Something in the list wants a look: a decoder with nothing to read, or one that failed.
    var needsAttention: Bool { jobs.isEmpty || jobs.contains { $0.problem != nil } }

    /// What a job is doing, and that it goes on without Listen.
    func status(of job: DecodeJobStatus, clock: (Date) -> String) -> String {
        job.text(clock: clock) + (listenIsOff && job.followsListen ? " (Listen is off, decoding goes on)" : "")
    }
}

#if canImport(Observation)
extension DecoderController {
    /// The live decoders that are switched on, each with its bands.
    /// - Parameter only: this decoder alone, by the start of its name; nil for all.
    func liveRows(only: String? = nil) -> [LiveDecoderRow] {
        let listenIsOff = !isListenOn
        var rest = jobs
        var rows: [LiveDecoderRow] = []
        for decoder in PlacedDecoder.all {
            let mine = rest.filter { $0.key == decoder.id }
            rest.removeAll { $0.key == decoder.id }
            guard settings[keyPath: decoder.isLive] || !mine.isEmpty else { continue }
            // D-STAR as the Listen mode is not the switch's doing.
            let place: DecoderPlace? = settings[keyPath: decoder.isLive] && !isListenModeDecoder(decoder.id) ? settings.place(of: decoder) : nil
            rows.append(LiveDecoderRow(id: decoder.id, name: decoder.name, place: place, jobs: mine, listenIsOff: listenIsOff))
        }
        // One row for each of the others, which have one frequency.
        rows += rest.map { LiveDecoderRow(id: $0.id, name: $0.name, place: nil, jobs: [$0], listenIsOff: false) }
        return rows.filter { $0.name.hasPrefix(only ?? "") }
    }

    /// Chooses where a live decoder looks.
    func setPlace(_ place: DecoderPlace, of decoder: PlacedDecoder) {
        settings.places[decoder.id] = place == decoder.places[0] ? nil : place
    }
}
#endif
