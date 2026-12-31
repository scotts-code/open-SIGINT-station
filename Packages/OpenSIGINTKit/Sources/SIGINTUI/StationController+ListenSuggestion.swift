// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay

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
                                 usual: BandPlan.UsualListening?) -> ListenSuggestion? {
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
