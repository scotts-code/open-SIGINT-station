// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTIdentify

/// A Listen mode and filter for a signal, and where they came from.
public struct ListenSuggestion: Equatable, Sendable {
    public var mode: DemodMode
    /// Nil: the mode's own filter width.
    public var bandwidth: Double?
    /// Why, for the note under the mode, such as "measured as AM" or
    /// "usual for 20 m CW".
    public var reason: String
    /// The signal could also be a digital radio's, such as D-STAR: to the
    /// measurement those look like narrow FM or data.
    public var maybeDigital: Bool

    public init(mode: DemodMode, bandwidth: Double? = nil, reason: String, maybeDigital: Bool = false) {
        self.mode = mode
        self.bandwidth = bandwidth
        self.reason = reason
        self.maybeDigital = maybeDigital
    }
}

extension StationController {
    /// Wider than this, FM is broadcast (WFM).
    static let wideFMWidthHz = 100_000.0

    /// The one place that picks a Listen mode for a signal: from what the
    /// app measured, then the band plan. Nil leaves the mode as it is.
    ///
    /// The classifier can't tell USB from LSB or voice from data, so the
    /// sideband comes from the band plan; "fm" is told apart by its width.
    static func suggestListening(estimate: ModulationEstimate?, width: Double?, at frequency: Double,
                                 usual: BandPlan.UsualListening?, identified: SignalMatches? = nil) -> ListenSuggestion? {
        // A signal matched to one known type (Measure in an inspector)
        // says most: its usual mode and filter.
        if let identified, let known = listening(for: identified) { return known }
        let fromPlan = usual.map {
            ListenSuggestion(mode: $0.mode, bandwidth: $0.filterWidth ?? $0.mode.defaultBandwidth, reason: "usual for \($0.entry)",
                             maybeDigital: $0.mode == .nfm)
        }
        switch estimate?.modulation {
        case .am:
            return ListenSuggestion(mode: .am, reason: "measured as AM")
        case .fm:
            if let width, width >= wideFMWidthHz { return ListenSuggestion(mode: .wfm, reason: "measured as wide FM") }
            if width == nil, let usual, usual.mode == .wfm { return fromPlan }
            let bandwidth = usual?.mode == .nfm ? usual?.filterWidth : nil
            return ListenSuggestion(mode: .nfm, bandwidth: bandwidth, reason: "measured as FM", maybeDigital: true)
        case .carrier, .onOff:
            return ListenSuggestion(mode: .cw, reason: "measured as a carrier or on-off keying")
        case .psk, .fsk, .other:
            if let usual, usual.mode == .usb || usual.mode == .lsb {
                return ListenSuggestion(mode: usual.mode, bandwidth: usual.filterWidth,
                                        reason: "measured as data or voice; \(usual.mode.name) is usual for \(usual.entry)")
            }
            return ListenSuggestion(mode: .usb, reason: "measured as data or voice", maybeDigital: true)
        case .unknown, nil:
            return fromPlan
        }
    }

    /// How the known signal types that can be listened to are usually heard,
    /// by signature id. Types not here (radars, data links, satellites)
    /// leave the choice to the measurement and the band plan.
    static let knownListening: [String: (mode: DemodMode, bandwidth: Double?)] = [
        "am-broadcast": (.am, 10_000),
        "fm-broadcast": (.wfm, nil),
        "aircraft-voice": (.am, 6_000),
        "noaa-weather-radio": (.nfm, 12_500),
        "wwv-wwvh": (.am, 8_000),
        "aprs": (.nfm, 12_500),
        "ft8": (.usb, 3_000),
        "ft4": (.usb, 3_000),
        "wspr": (.usb, 3_000),
        "hfdl": (.usb, 3_000),
        "ale-2g": (.usb, 3_000),
        "mil-188-110a": (.usb, 3_000),
    ]

    /// The listening for a signal identified as one known type (or whose
    /// waveform confirmed it); nil when it is only possible or ambiguous,
    /// or the type is not one that is listened to.
    static func listening(for matches: SignalMatches) -> ListenSuggestion? {
        let match: (id: String, name: String)
        if let confirmed = matches.confirmed {
            // The bundled recognizers are named as their signatures are.
            match = (confirmed.id, confirmed.fullName)
        } else if matches.identification.status == .identified, let first = matches.identification.candidates.first {
            match = (first.signatureID, first.name)
        } else {
            return nil
        }
        guard let known = knownListening[match.id] else { return nil }
        return ListenSuggestion(mode: known.mode, bandwidth: known.bandwidth, reason: "identified as \(match.name)",
                                maybeDigital: false)
    }

    /// Sets the Listen mode and filter for a signal and says why, or keeps
    /// the mode (and says so) when nothing is known there.
    func applyListenSuggestion(_ suggestion: ListenSuggestion?, at frequency: Double) {
        guard let suggestion else {
            listenModeNote = "Not set automatically: nothing known about this signal"
            return
        }
        // Whoever picked D-STAR and then a signal that could be D-STAR
        // wants it read, not played as FM.
        if let digital = audio.digital, digital == .dstar, suggestion.maybeDigital, decoders.canRead(digital, at: frequency) {
            listenModeNote = "Kept \(digital.name): this signal could be \(digital.name)"
            return
        }
        // To the measurement FreeDV is data or voice on sideband.
        if audio.digital == .freedv, suggestion.mode == .usb || suggestion.mode == .lsb, decoders.canRead(.freedv, at: frequency) {
            listenModeNote = "Kept FreeDV: this signal could be FreeDV"
            return
        }
        setDemodMode(suggestion.mode)
        if let bandwidth = suggestion.bandwidth { setFilterWidth(bandwidth) }
        listenModeNote = Self.automaticNote(suggestion)
        log("Listen mode \(suggestion.mode.name), \(suggestion.reason)")
    }

    /// The note under Mode after an automatic change, saying that it was
    /// one (Scott: so a mode he didn't pick doesn't look like his):
    /// "Set to NFM, 12.5 kHz automatically: measured as FM".
    static func automaticNote(_ suggestion: ListenSuggestion) -> String {
        var setting = suggestion.mode.name
        if let bandwidth = suggestion.bandwidth { setting += ", " + FrequencyFormatting.compact(hertz: bandwidth) }
        return "Set to \(setting) automatically: \(suggestion.reason)"
    }

    /// Listens at `frequency` with the mode that suits what is there: a
    /// tracked carrier's measurement, else the band plan.
    public func listenSuggested(at frequency: Double) {
        let carrier = carriers.first { $0.frequency.contains(frequency) }
        let usual = usualListening(at: frequency)
        let estimate = carrier.flatMap { carrierInfo[$0.id]?.estimate }
        let width = carrier.map { $0.frequency.upperBound - $0.frequency.lowerBound }
        applyListenSuggestion(Self.suggestListening(estimate: estimate, width: width, at: frequency, usual: usual), at: frequency)
        listen(at: frequency)
    }

    /// The person picked a mode: the note about a suggested one goes.
    public func pickListenMode(_ mode: ListenMode) {
        listenModeNote = nil
        setListenMode(mode)
    }
}
