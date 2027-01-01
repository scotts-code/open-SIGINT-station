// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// The finest spectrum on screen covering `range`, with the center spike
    /// read as noise, for peak searches and snapping.
    public func peakSearchSpectrum(covering range: ClosedRange<Double>) -> (levels: [Float], span: ClosedRange<Double>) {
        Self.searchSpectrum(finest: finestSpectrum(covering: range), whole: (spectrum, viewport.span), zone: receiverCenterZone)
    }

    /// `finest` with `zone` read as noise. Zoomed so far in that `finest`
    /// lies inside the zone, it holds no noise to fill in with, so the
    /// `whole` capture's masked spectrum is used instead.
    nonisolated static func searchSpectrum(finest: (levels: [Float], span: ClosedRange<Double>),
                                           whole: (levels: [Float], span: ClosedRange<Double>),
                                           zone: ClosedRange<Double>?) -> (levels: [Float], span: ClosedRange<Double>) {
        guard let zone else { return finest }
        let inside = zone.lowerBound <= finest.span.lowerBound && zone.upperBound >= finest.span.upperBound
        let used = inside ? whole : finest
        return (ReceiverCenter.masked(used.levels, span: used.span, zone: zone), used.span)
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

    /// How far Move Receiver Away puts the center below the VFO: far enough
    /// that the whole center zone clears the listening filter's lower edge
    /// with 5 kHz to spare, and at least 125 kHz (more than half a 200 kHz
    /// broadcast FM signal, so a station centred on the VFO is cleared too).
    /// Never more than 40% of the sample rate, so the VFO stays inside the
    /// receiver's clean span.
    public nonisolated static func receiverCenterOffset(passband: (low: Double, high: Double), sampleRate: Double) -> Double {
        let clearFilter = max(-passband.low, 0) + ReceiverCenter.halfWidthHz + 5e3
        return min(max(clearFilter, 125e3), 0.4 * sampleRate)
    }

    /// Retunes the receiver so its center sits below the listening
    /// frequency, clear of the listening filter; the VFO stays where it is.
    public func moveReceiverAwayFromVFO() {
        guard audio.enabled, let settings = displayedSettings else { return }
        let demod = audio.demod
        let vfo = demod.vfoFrequency
        let offset = Self.receiverCenterOffset(passband: demod.mode.passband(bandwidth: demod.bandwidth), sampleRate: settings.sampleRate)
        tune(to: vfo - offset)
        setVFOInTunedSpan(vfo)
        var note = "Receiver moved \(FrequencyFormatting.compact(hertz: offset)) below the listening frequency, off its center spike"
        if listeningOnReceiverCenter { note += "; at this sample rate the filter still reaches it" }
        log(note)
    }

    /// What the Listen Zoom header's alert says, if the listening frequency
    /// has a problem: outside the tuned span, on the receiver center, or
    /// inside a notch that is on.
    public var listenAlert: String? {
        if listeningOutsideReceiver {
            return "The listening frequency is outside what the receiver is tuned to, so nothing is heard. The bar above the spectrum offers to fix it."
        }
        if listeningOnReceiverCenter { return "Listening on the receiver center spike. See Listen in the sidebar's Radio tab: Move Receiver Away." }
        if let hit = notchAtVFO {
            return "The listening frequency is inside the \(hit.filter.name), which is on. See Listen in the sidebar's Radio tab: Turn Off."
        }
        return nil
    }
}
#endif
