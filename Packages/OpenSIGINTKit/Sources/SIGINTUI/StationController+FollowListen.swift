// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles

/// Receiver follows Listen: the receiver and the listening frequency move
/// together, with the receiver parked to one side of the signal (by Move
/// Receiver Away's offset) so its center spike stays off it. Small Listen
/// moves that stay clear inside the clean span leave the receiver alone,
/// since each retune briefly interrupts the sound and the waterfall.
extension StationController {
    public var receiverFollowsListen: Bool {
        get { listenZoom.receiverFollowsListen }
        set {
            listenZoom.receiverFollowsListen = newValue
            if newValue { followListen() }
        }
    }

    /// Receiver follows Listen is on and can act: listening on a receiver
    /// (a recording can't retune), not in the middle of a scan or of Check
    /// Signal's short retunes, which put the receiver back.
    public var followsListenNow: Bool {
        listenZoom.receiverFollowsListen && audio.enabled && receiver != nil && fileSource == nil && !scanning.isTuning
            && !signalCheck.isRunning
    }

    /// Whether the listening filter sits inside the clean span, clear of
    /// the receiver's center spike.
    var listeningClear: Bool {
        let demod = audio.demod
        let passband = demod.mode.passband(bandwidth: demod.bandwidth)
        return canListen(at: demod.vfoFrequency + passband.low) && canListen(at: demod.vfoFrequency + passband.high)
            && !listeningOnReceiverCenter
    }

    /// After a Listen move: retunes the receiver when the listening filter
    /// has left the clean span or landed on the center spike.
    func followListen() {
        guard followsListenNow, !followingListen, !listeningClear, let settings = displayedSettings else { return }
        let demod = audio.demod
        let vfo = demod.vfoFrequency
        guard receiverCanReach(vfo) else { return }
        let offset = receiverHasCenterSpike
            ? Self.receiverCenterOffset(passband: demod.mode.passband(bandwidth: demod.bandwidth), sampleRate: settings.sampleRate)
            : 0
        // Below the signal, as Move Receiver Away does; above it where that
        // would cross the receiver's tuning limit.
        var target = vfo - offset
        if !receiverCanReach(target) { target = vfo + offset }
        followingListen = true
        defer { followingListen = false }
        tune(to: target)
        setVFO(vfo)
    }

    /// After a receiver retune by hand: carries Listen along by the same
    /// shift, or beside the new center when that would leave it unclear.
    /// Returns false when Receiver follows Listen is off (or not the cause).
    func carryListenAlong(oldCenter: Double?, oldVFO: Double) -> Bool {
        guard followsListenNow, !followingListen, let oldCenter, let center = displayedSettings?.centerFrequencyHz,
              center != oldCenter else { return false }
        followingListen = true
        defer { followingListen = false }
        setVFO(oldVFO + (center - oldCenter))
        if !listeningClear { bringVFOIntoReceiverSpan() }
        return true
    }
}
