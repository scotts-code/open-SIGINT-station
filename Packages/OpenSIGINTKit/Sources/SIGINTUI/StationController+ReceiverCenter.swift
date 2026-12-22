// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTHackRF
import SIGINTProfiles
import SIGINTSDRplay

/// The receiver's center spike (`ReceiverCenter`): marked on the display,
/// left out of detections, carriers and peak searches, and avoided when
/// listening.
extension StationController {
    /// Whether a receiver makes a center spike: zero-IF hardware. The
    /// RSPduo in dual-tuner mode runs a low IF, which the API mixes away
    /// from the center, so it has none there.
    public nonisolated static func hasCenterSpike(profileID: String, modeName: String?, isHardware: Bool) -> Bool {
        guard isHardware else { return false }
        if profileID == ReceiverProfile.rspduo.id { return modeName != SDRplayConfiguration.dualTunerMode }
        return profileID == ReceiverProfile.hackrfOne.id
    }

    /// Whether the open receiver makes a center spike. The simulated
    /// receiver and recordings have none.
    public var receiverHasCenterSpike: Bool {
        guard let receiver else { return false }
        let hardware = receiver is SDRplayReceiver || receiver is HackRFReceiver
        return Self.hasCenterSpike(profileID: receiver.profile.id, modeName: displayedSettings?.modeName, isHardware: hardware)
    }

    /// The frequencies around the receiver's center at `center` treated as
    /// the receiver's own, or nil when it has no center spike.
    public func receiverCenterZone(at center: Double?) -> ClosedRange<Double>? {
        guard receiverHasCenterSpike, let center else { return nil }
        return ReceiverCenter.zone(center: center)
    }

    /// The zone at the center of the capture on screen.
    public var receiverCenterZone: ClosedRange<Double>? {
        receiverCenterZone(at: captureCenter ?? displayedSettings?.centerFrequencyHz)
    }

    /// The spectrum on screen with the center spike read as noise, for peak
    /// searches and snapping.
    public var peakSearchSpectrum: [Float] {
        guard let zone = receiverCenterZone else { return spectrum }
        return ReceiverCenter.masked(spectrum, span: viewport.span, zone: zone)
    }

    /// `powerDB` over `span` with the center spike read as noise.
    func withoutReceiverCenter(_ powerDB: [Float], span: ClosedRange<Double>) -> [Float] {
        guard let zone = receiverCenterZone else { return powerDB }
        return ReceiverCenter.masked(powerDB, span: span, zone: zone)
    }

    /// Whether the listening filter overlaps the center spike.
    public var listeningOnReceiverCenter: Bool {
        guard audio.enabled, let zone = receiverCenterZone else { return false }
        let demod = audio.demod
        let passband = demod.mode.passband(bandwidth: demod.bandwidth)
        let low = demod.vfoFrequency + passband.low, high = demod.vfoFrequency + passband.high
        return low <= zone.upperBound && high >= zone.lowerBound
    }

    /// How far Move Receiver Away puts the center from the VFO: 50 kHz,
    /// or less at low sample rates so the VFO stays well inside the capture.
    public nonisolated static func receiverCenterOffset(sampleRate: Double) -> Double {
        min(50e3, sampleRate / 8)
    }

    /// Retunes the receiver so its center sits below the listening
    /// frequency, which stays where it is.
    public func moveReceiverAwayFromVFO() {
        guard audio.enabled, let settings = displayedSettings else { return }
        let vfo = audio.demod.vfoFrequency
        let offset = Self.receiverCenterOffset(sampleRate: settings.sampleRate)
        tune(to: vfo - offset)
        setVFO(vfo)
        log("Receiver moved \(FrequencyFormatting.compact(hertz: offset)) below the listening frequency, off its center spike")
    }
}
#endif
