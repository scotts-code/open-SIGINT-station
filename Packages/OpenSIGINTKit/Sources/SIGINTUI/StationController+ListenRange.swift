// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay

/// The receiver sets what can be heard: listening picks a frequency inside
/// the span the receiver is tuned to. A frequency typed into Listen outside
/// that span is not taken silently; the Listen section says so and offers
/// to move the receiver there instead.
extension StationController {
    /// The frequencies the listening VFO can reach: the span the receiver
    /// is tuned to (center ± half the sample rate), or nil with no receiver.
    public var listenRange: ClosedRange<Double>? {
        guard let settings = displayedSettings, settings.sampleRate > 0 else { return nil }
        let half = settings.sampleRate / 2
        return (settings.centerFrequencyHz - half) ... (settings.centerFrequencyHz + half)
    }

    /// Whether `frequency` is one the listening VFO can reach now.
    public func canListen(at frequency: Double) -> Bool {
        listenRange?.contains(frequency) ?? true
    }

    /// Whether the VFO has been left outside the span the receiver is tuned
    /// to (after a retune), where listening hears nothing.
    public var listeningOutsideReceiver: Bool {
        audio.enabled && !canListen(at: audio.demod.vfoFrequency)
    }

    /// Whether the receiver can tune so that `frequency` can be heard: a
    /// receiver is open (a recording cannot retune) and covers it.
    public func receiverCanReach(_ frequency: Double) -> Bool {
        guard receiver != nil else { return false }
        guard let ranges = activeProfile?.frequencyRanges, !ranges.isEmpty else { return true }
        return ranges.contains { $0.lowerHz <= frequency && frequency <= $0.upperHz }
    }

    /// Where Move Receiver There puts the receiver's center to listen at
    /// `frequency`: below it by the same offset Move Receiver Away uses on
    /// receivers with a center spike, on it otherwise.
    public func receiverCenter(toListenAt frequency: Double) -> Double {
        guard receiverHasCenterSpike, let settings = displayedSettings else { return frequency }
        let demod = audio.demod
        return frequency - Self.receiverCenterOffset(passband: demod.mode.passband(bandwidth: demod.bandwidth),
                                                     sampleRate: settings.sampleRate)
    }

    /// Retunes the receiver so `frequency` is in its span, then listens there.
    public func moveReceiver(toListenAt frequency: Double) {
        guard receiverCanReach(frequency) else { return }
        tune(to: receiverCenter(toListenAt: frequency))
        listen(at: frequency)
        log("Receiver moved to listen at \(FrequencyFormatting.string(hertz: frequency))")
    }

    /// Puts the VFO back in the middle of the span the receiver is tuned
    /// to, beside the center spike if the receiver has one.
    public func bringVFOIntoReceiverSpan() {
        guard let range = listenRange else { return }
        let center = (range.lowerBound + range.upperBound) / 2
        var target = center
        if receiverHasCenterSpike, let settings = displayedSettings {
            let demod = audio.demod
            target += Self.receiverCenterOffset(passband: demod.mode.passband(bandwidth: demod.bandwidth),
                                                sampleRate: settings.sampleRate)
        }
        setVFO(target)
    }

    /// Short text for the range Listen can reach, such as
    /// "87.500–89.500 MHz".
    public static func rangeText(_ range: ClosedRange<Double>) -> String {
        String(format: "%.3f–%.3f MHz", range.lowerBound / 1e6, range.upperBound / 1e6)
    }
}
#endif
