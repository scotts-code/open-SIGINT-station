// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// US registrations ("N12345") worked out from the 24-bit address. The FAA
/// hands out A00001 to ADF7C7 in the order of the registrations, so no
/// list, and no lookup on the internet, is needed.
public enum AircraftRegistration {
    /// The letters allowed at the end; I and O look like digits.
    private static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    /// Endings of up to two letters: none, 24 single letters, 24 x 24 pairs.
    private static let suffixes = 1 + 24 + 24 * 24
    /// Registrations that start with 1, 2, 3 or 4 given digits, those digits alone included.
    private static let blocks = [101_711, 10_111, 951, 35]

    public static func unitedStates(address: UInt32) -> String? {
        guard (0xA00001 ... 0xADF7C7).contains(address) else { return nil }
        var rest = Int(address) - 0xA00001
        var text = "N"
        for (place, block) in blocks.enumerated() {
            let digit = rest / block + (place == 0 ? 1 : 0)
            guard digit <= 9 else { return nil }
            text += String(digit)
            rest %= block
            if place < 3 {
                if rest < suffixes { return text + suffix(rest) }
                rest -= suffixes
            } else {
                // After four digits: nothing, one letter, or a fifth digit.
                if rest == 0 { return text }
                return text + (rest <= 24 ? String(letters[rest - 1]) : String(rest - 25))
            }
        }
        return nil
    }

    private static func suffix(_ n: Int) -> String {
        guard n > 0 else { return "" }
        let first = (n - 1) / 25, second = (n - 1) % 25
        return String(letters[first]) + (second == 0 ? "" : String(letters[second - 1]))
    }
}
