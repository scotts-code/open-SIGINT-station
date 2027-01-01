// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTSources

/// What the toolbar's Start button and Listen frequency field do. The views
/// are in StationToolbar.swift.
extension StationController {
    /// Takes a frequency typed for the receiver, in MHz. False when the
    /// text is no frequency.
    @discardableResult
    func enterReceiverFrequency(_ text: String) -> Bool {
        guard receiver != nil, let hertz = Self.hertz(megahertz: text) else { return false }
        tune(to: hertz)
        return true
    }

    /// Takes a frequency typed for Listen, in MHz.
    @discardableResult
    func enterListenFrequency(_ text: String) -> Bool {
        guard let hertz = Self.hertz(megahertz: text) else { return false }
        requestListening(at: hertz)
        return true
    }

    /// Listens at `hertz` if the receiver's span holds it. Otherwise the
    /// listening frequency stays, and a bar above the spectrum asks what to do.
    func requestListening(at hertz: Double) {
        if canListen(at: hertz) || (followsListenNow && receiverCanReach(hertz)) {
            listenEntryOutside = nil
            listen(at: hertz)
        } else {
            listenEntryOutside = hertz
        }
    }

    /// The frequency typed outside the receiver's span that still waits for
    /// an answer; nil once the receiver has moved to where it can be heard.
    var waitingListenEntry: Double? {
        listenEntryOutside.flatMap { canListen(at: $0) ? nil : $0 }
    }

    /// The bar's Move Receiver There.
    func moveReceiverToWaitingEntry() {
        guard let wanted = waitingListenEntry else { return }
        listenEntryOutside = nil
        moveReceiver(toListenAt: wanted)
    }

    /// Megahertz as typed, in hertz: above zero and finite.
    nonisolated static func hertz(megahertz text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite, value > 0 else { return nil }
        return value * 1e6
    }

    /// The same number of decimals always, so the field's text keeps its width.
    nonisolated static func megahertzText(_ hertz: Double) -> String {
        String(format: "%.6f", hertz / 1e6)
    }

    /// The tuning step of the receiver's Up and Down arrows.
    var receiverStep: Double { TuningStep.size(sampleRate: displayedSettings?.sampleRate ?? 0) }

    /// Tunes one step up (+1) or down (-1), onto round frequencies.
    func stepReceiver(_ direction: Int) {
        guard receiver != nil, let current = displayedSettings?.centerFrequencyHz, receiverStep != 0 else { return }
        tune(to: TuningStep.stepped(current, by: receiverStep * Double(direction)))
    }
}
#endif
