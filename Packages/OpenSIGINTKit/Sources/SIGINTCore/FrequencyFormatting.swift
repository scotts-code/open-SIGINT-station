// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// A frequency with no trailing zeros, to at most `digits` significant
    /// figures, for text people read: "-20 kHz", "6.88 MHz", "86 Hz".
    public static func compact(hertz: Double, digits: Int = 6) -> String {
        let magnitude = abs(hertz)
        let (divisor, unit): (Double, String)
        switch magnitude {
        case 1e9...: (divisor, unit) = (1e9, "GHz")
        case 1e6...: (divisor, unit) = (1e6, "MHz")
        case 1e3...: (divisor, unit) = (1e3, "kHz")
        default: (divisor, unit) = (1, "Hz")
        }
        return trimmedNumber(hertz / divisor, digits: digits) + " " + unit
    }

    /// A number to at most `digits` significant figures, without trailing
    /// zeros or exponent: "6.88", "-20", "0.5".
    public static func trimmedNumber(_ value: Double, digits: Int = 6) -> String {
        guard value.isFinite else { return String(value) }
        let magnitude = abs(value)
        let whole = magnitude >= 1 ? Int(log10(magnitude)) + 1 : 1
        let places = max(digits - whole, 0)
        var text = String(format: "%.\(places)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// Text such as a SigMF `core:comment`, with its plain numbers made
    /// readable: "-20000.0 Hz" becomes "-20 kHz", "6880000.0 Hz/s" becomes
    /// "6.88 MHz/s", and "86.000" becomes "86".
    public static func readable(_ text: String) -> String {
        let source = text as NSString
        var result = ""
        var position = 0
        for match in numberPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: position, length: match.range.location - position))
            let number = source.substring(with: match.range(at: 1))
            if match.range(at: 2).location != NSNotFound, let value = Double(number) {
                result += compact(hertz: value)
            } else {
                result += trimZeros(number)
            }
            position = match.range.location + match.range.length
        }
        result += source.substring(from: position)
        return result
    }

    /// A number, with " Hz" after it when there is one; not inside a word
    /// or a longer number.
    private static let numberPattern = try! NSRegularExpression(pattern: #"(?<![\w.])(-?\d+(?:\.\d+)?)( Hz\b)?(?![\w.])"#)

    /// Drops trailing zeros after a decimal point ("86.000" to "86").
    private static func trimZeros(_ number: String) -> String {
        guard number.contains(".") else { return number }
        var text = number
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
