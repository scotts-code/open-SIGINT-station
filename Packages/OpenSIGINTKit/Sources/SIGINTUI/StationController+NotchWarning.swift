// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTProfiles

/// Notch warning: tuning or listening inside a receiver notch that is
/// switched on (FM broadcast with the MW and FM notch ticked) hears the
/// signal through a filter built to remove it.
extension StationController {
    /// The switched-on notch that cuts `frequency` on the displayed
    /// tuner's input, or nil.
    public func activeNotch(at frequency: Double) -> NotchHit? {
        guard let settings = displayedSettings else { return nil }
        return ReceiverFilter.notch(covering: frequency, filters: switchableFilters(forChannel: displayedChannel), settings: settings)
    }

    /// The notch that cuts the receiver's center frequency.
    public var notchAtReceiverCenter: NotchHit? {
        displayedSettings.flatMap { activeNotch(at: $0.centerFrequencyHz) }
    }

    /// The notch that cuts the listening frequency, while listening.
    public var notchAtVFO: NotchHit? {
        guard audio.enabled else { return nil }
        return activeNotch(at: audio.demod.vfoFrequency)
    }

    /// Switches the warned-about notch off on the displayed tuner.
    public func turnOffNotch(_ hit: NotchHit) {
        setFilter(hit.filter, on: false, channel: displayedChannel)
    }
}
#endif
