// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Decibel conversions used throughout the generator.
///
/// Power is the mean of |s|^2 for complex baseband samples, where a complex
/// sample of magnitude 1.0 is full scale (0 dBFS), as in `IQBlock`.
public enum Decibels {
    /// Power ratio from decibels: 10^(dB/10).
    public static func powerRatio(_ decibels: Double) -> Double {
        Foundation.pow(10.0, decibels / 10.0)
    }

    /// Decibels from a power ratio.
    public static func fromPowerRatio(_ ratio: Double) -> Double {
        10.0 * Foundation.log10(ratio)
    }

    /// Amplitude (envelope magnitude) whose power is `decibels` dBFS.
    public static func amplitude(dBFS decibels: Double) -> Double {
        Foundation.pow(10.0, decibels / 20.0)
    }

    /// dBFS of a complex envelope with this magnitude.
    public static func dBFS(amplitude: Double) -> Double {
        20.0 * Foundation.log10(amplitude)
    }
}
