// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay

/// Back and Forward through the receiver frequencies and listening
/// frequencies visited this session. A run of quick moves (a drag, a
/// scroll, several presses) is one step: a frequency goes in once the
/// tuning has rested for `tuningHistorySettle`.
extension StationController {
    static let tuningHistorySettle: Duration = .seconds(1)

    /// Called when the receiver or the VFO moves. The first move of a run
    /// also notes where it started, so Back can return there.
    func noteTuningMoved(oldCenter: Double? = nil, oldVFO: Double? = nil) {
        // A signal check comes back to where it started.
        guard !signalCheck.isRunning else { return }
        if tuningHistoryTask == nil && !steppingThroughHistory {
            if let center = oldCenter ?? displayedSettings?.centerFrequencyHz { receiverHistory.record(center) }
            if audio.enabled, let vfo = oldVFO ?? Optional(audio.demod.vfoFrequency) { listenHistory.record(vfo) }
        }
        tuningHistoryTask?.cancel()
        tuningHistoryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.tuningHistorySettle)
            guard !Task.isCancelled else { return }
            self?.settleTuningHistory()
        }
    }

    /// Records where the receiver and the VFO are now, ending a run.
    func settleTuningHistory() {
        tuningHistoryTask?.cancel()
        tuningHistoryTask = nil
        if let center = displayedSettings?.centerFrequencyHz { receiverHistory.record(center) }
        if audio.enabled { listenHistory.record(audio.demod.vfoFrequency) }
    }

    /// Retunes the receiver to the previous (-1) or next (+1) frequency it
    /// was on, or to entry `position` of `receiverHistory`.
    public func stepReceiverHistory(_ direction: Int) {
        settleTuningHistory()
        guard let target = direction < 0 ? receiverHistory.back() : receiverHistory.forward() else { return }
        whileSteppingThroughHistory { tune(to: target) }
    }

    public func goToReceiverHistory(_ position: Int) {
        settleTuningHistory()
        guard let target = receiverHistory.go(to: position) else { return }
        whileSteppingThroughHistory { tune(to: target) }
    }

    /// Listens at the previous (-1) or next (+1) listening frequency. One
    /// the receiver's span no longer holds retunes the receiver there.
    public func stepListenHistory(_ direction: Int) {
        settleTuningHistory()
        guard let target = direction < 0 ? listenHistory.back() : listenHistory.forward() else { return }
        whileSteppingThroughHistory { listenAgain(at: target) }
    }

    public func goToListenHistory(_ position: Int) {
        settleTuningHistory()
        guard let target = listenHistory.go(to: position) else { return }
        whileSteppingThroughHistory { listenAgain(at: target) }
    }

    private func listenAgain(at frequency: Double) {
        if canListen(at: frequency) || !receiverCanReach(frequency) {
            listen(at: frequency)
        } else {
            moveReceiver(toListenAt: frequency)
        }
    }

    private func whileSteppingThroughHistory(_ body: () -> Void) {
        steppingThroughHistory = true
        defer { steppingThroughHistory = false }
        body()
    }
}
#endif
