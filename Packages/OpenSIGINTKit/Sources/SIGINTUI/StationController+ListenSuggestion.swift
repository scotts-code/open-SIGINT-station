// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTAudio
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

    public init(mode: DemodMode, bandwidth: Double? = nil, reason: String) {
        self.mode = mode
        self.bandwidth = bandwidth
        self.reason = reason
    }
}

/// The band's usual listening at a frequency: mode, filter (nil for the
/// mode's default) and the band plan entry's name.
public typealias UsualListeningLookup = @MainActor (Double) -> (mode: DemodMode, bandwidth: Double?, entry: String)?

extension StationController {
    /// Wider than this, FM is broadcast (WFM).
    static let wideFMWidthHz = 100_000.0

    /// The one place that picks a Listen mode for a signal: from what the
    /// app measured, then the band plan. Nil leaves the mode as it is.
    ///
    /// The classifier can't tell USB from LSB or voice from data, so the
    /// sideband comes from the band plan; "fm" is told apart by its width.
    static func suggestListening(estimate: ModulationEstimate?, width: Double?, at frequency: Double,
                                 usual: (mode: DemodMode, bandwidth: Double?, entry: String)?) -> ListenSuggestion? {
        let fromPlan = usual.map { ListenSuggestion(mode: $0.mode, bandwidth: $0.bandwidth, reason: "usual for \($0.entry)") }
        switch estimate?.modulation {
        case .am:
            return ListenSuggestion(mode: .am, reason: "measured as AM")
        case .fm:
            if let width, width >= wideFMWidthHz { return ListenSuggestion(mode: .wfm, reason: "measured as wide FM") }
            if width == nil, let usual, usual.mode == .wfm { return fromPlan }
            let bandwidth = usual?.mode == .nfm ? usual?.bandwidth : nil
            return ListenSuggestion(mode: .nfm, bandwidth: bandwidth, reason: "measured as FM")
        case .carrier, .onOff:
            return ListenSuggestion(mode: .cw, reason: "measured as a carrier or on-off keying")
        case .psk, .fsk, .other:
            if let usual, usual.mode == .usb || usual.mode == .lsb {
                return ListenSuggestion(mode: usual.mode, bandwidth: usual.bandwidth,
                                        reason: "measured as data or voice; \(usual.mode.name) is usual for \(usual.entry)")
            }
            return ListenSuggestion(mode: .usb, reason: "measured as data or voice")
        case .unknown, nil:
            return fromPlan
        }
    }

    /// Where the band plan's usual listening comes from (the shared band
    /// table, PR 108, once it is in).
    static let usualListeningLookup: UsualListeningLookup = { _ in nil }

    /// The band plan's usual listening at `frequency` (nil where it has none).
    func usualListening(at frequency: Double) -> (mode: DemodMode, bandwidth: Double?, entry: String)? {
        Self.usualListeningLookup(frequency)
    }

    /// Sets the Listen mode and filter for a signal and says why, or keeps
    /// the mode (and says so) when nothing is known there.
    func applyListenSuggestion(_ suggestion: ListenSuggestion?) {
        guard let suggestion else {
            listenModeNote = "Kept \(audio.demod.mode.name): nothing known about this signal"
            return
        }
        setDemodMode(suggestion.mode)
        if let bandwidth = suggestion.bandwidth { setFilterWidth(bandwidth) }
        listenModeNote = "\(suggestion.mode.name): \(suggestion.reason)"
        log("Listen mode \(suggestion.mode.name), \(suggestion.reason)")
    }

    /// Listens at `frequency` with the mode that suits what is there: a
    /// tracked carrier's measurement, else the band plan.
    public func listenSuggested(at frequency: Double) {
        let carrier = carriers.first { $0.frequency.contains(frequency) }
        let usual = usualListening(at: frequency)
        let estimate = carrier.flatMap { carrierInfo[$0.id]?.estimate }
        let width = carrier.map { $0.frequency.upperBound - $0.frequency.lowerBound }
        applyListenSuggestion(Self.suggestListening(estimate: estimate, width: width, at: frequency, usual: usual))
        listen(at: frequency)
    }

    /// The person picked a mode: the note about a suggested one goes.
    public func pickDemodMode(_ mode: DemodMode) {
        listenModeNote = nil
        setDemodMode(mode)
    }
}
