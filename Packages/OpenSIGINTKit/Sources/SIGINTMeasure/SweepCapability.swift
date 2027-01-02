// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What a radar could measure with a repeating sweep. These are limits set
/// by the signal, not observations of what it is watching. They assume the
/// transmitter and receiver are close together, compared with the distance
/// to the target, and that one burst is processed as one coherent look.
public struct SweepCapability: Sendable, Equatable {
    static let c = 299_792_458.0

    /// Smallest separation in distance, m: c / 2B.
    public var rangeResolution: Double
    /// Distance at which echoes start to overlap the next sweep, m: cT / 2.
    public var unambiguousRange: Double
    /// Highest speed towards or away that is not mistaken for another,
    /// m/s: a quarter wavelength per sweep.
    public var unambiguousSpeed: Double
    /// Smallest difference in speed, m/s: half a wavelength per burst. Nil
    /// when the whole burst was not measured.
    public var speedResolution: Double?

    public init?(_ sweep: RepeatingSweepMeasurement) {
        guard let f = sweep.centerFrequency.value?.value, f > 0, let span = sweep.span.value, span.bound == .estimate, span.value > 0,
              let rate = sweep.repetitionFrequency.value?.value, rate > 0 else { return nil }
        rangeResolution = Self.c / (2 * span.value)
        unambiguousRange = Self.c / (2 * rate)
        unambiguousSpeed = Self.c / f * rate / 4
        if let burst = sweep.burstDuration.value, burst.bound == .estimate, burst.value > 0 {
            speedResolution = Self.c / f / (2 * burst.value)
        }
    }

    public var summary: String {
        func km(_ m: Double) -> String { String(format: "%.0f km", m / 1_000) }
        func kmh(_ v: Double) -> String { String(format: "%.0f km/h", v * 3.6) }
        var text = "As a radar, this signal could separate targets \(km(rangeResolution)) apart, out to \(km(unambiguousRange)), and tell speeds up to \(kmh(unambiguousSpeed)) towards or away"
        if let speedResolution { text += " in steps of \(kmh(speedResolution))" }
        return text + ". This assumes one site and one look per burst. It doesn't show what is being watched."
    }
}
