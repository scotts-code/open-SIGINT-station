// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum FrequencyFormatting {
    /// Formats a frequency in hertz with a sensible unit, for example
    /// "14.230000 MHz" or "-12.5 kHz".
    public static func string(hertz: Double, decimals: Int? = nil) -> String {
        let magnitude = abs(hertz)
        let (divisor, unit, defaultDecimals): (Double, String, Int)
        switch magnitude {
        case 1e9...: (divisor, unit, defaultDecimals) = (1e9, "GHz", 6)
        case 1e6...: (divisor, unit, defaultDecimals) = (1e6, "MHz", 6)
        case 1e3...: (divisor, unit, defaultDecimals) = (1e3, "kHz", 3)
        default: (divisor, unit, defaultDecimals) = (1, "Hz", 1)
        }
        let places = decimals ?? defaultDecimals
        return String(format: "%.\(places)f %@", hertz / divisor, unit)
    }

    /// Formats a sample rate, for example "2.048 MS/s".
    public static func sampleRate(_ rate: Double) -> String {
        switch rate {
        case 1e6...: return String(format: "%.3f MS/s", rate / 1e6)
        case 1e3...: return String(format: "%.3f kS/s", rate / 1e3)
        default: return String(format: "%.0f S/s", rate)
        }
    }
}
