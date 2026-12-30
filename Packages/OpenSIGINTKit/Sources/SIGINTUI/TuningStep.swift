// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The receiver frequency stepper's step and rounding.
public enum TuningStep {
    /// About a tenth of the sample rate, rounded to 1, 2 or 5 times a power
    /// of ten: 200 kHz at 2 MS/s, 1 MHz at 8 MS/s, 50 kHz at 500 kS/s.
    public static func size(sampleRate: Double) -> Double {
        guard sampleRate > 0 else { return 0 }
        let rough = sampleRate / 10
        let decade = pow(10, log10(rough).rounded(.down))
        let mantissa = rough / decade
        let nice: Double = mantissa < 1.5 ? 1 : (mantissa < 3.5 ? 2 : (mantissa < 7.5 ? 5 : 10))
        return nice * decade
    }

    /// The next multiple of the step up (positive) or down, so an odd
    /// frequency (typed, or from a double-click) snaps onto round values.
    public static func stepped(_ frequency: Double, by step: Double) -> Double {
        guard step != 0 else { return frequency }
        let size = abs(step)
        // A hair of tolerance so 10.0 MHz counts as on the grid despite rounding.
        let position = frequency / size
        let index = step > 0 ? (position + 1e-9).rounded(.down) + 1 : (position - 1e-9).rounded(.up) - 1
        return max(index * size, 0)
    }
}
