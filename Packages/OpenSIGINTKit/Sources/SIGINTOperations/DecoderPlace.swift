// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode
import SIGINTCore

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
    package var listensByDefault: Bool
    /// The Listen filter matters to it, not only the frequency.
    package var searchesFilter: Bool
    package nonisolated(unsafe) var isLive: WritableKeyPath<DecoderSettings, Bool>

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

    package func usesListen(at place: DecoderPlace) -> Bool { place == .listen || place == .usual && listensByDefault }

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
package struct ListenPlace: Equatable {
    package var hertz: Double
    package var filter: ClosedRange<Double>

    package var width: Double { filter.upperBound - filter.lowerBound }
    package var band: ClosedRange<Double> { (hertz + filter.lowerBound) ... (hertz + filter.upperBound) }
}
