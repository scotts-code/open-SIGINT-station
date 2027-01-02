// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The tones of selective calling for aircraft (SELCAL), from ICAO Annex 10,
/// Volume III, with the 16 tones added by Amendment 91 in 2022.
public enum SELCALCode {
    public struct Tone: Equatable, Sendable {
        public let letter: Character
        public let hertz: Double
    }

    /// In the order in which the characters of a pair are written.
    public static let tones: [Tone] = [
        ("A", 312.6), ("B", 346.7), ("C", 384.6), ("D", 426.6), ("E", 473.2), ("F", 524.8), ("G", 582.1), ("H", 645.7),
        ("J", 716.1), ("K", 794.3), ("L", 881.0), ("M", 977.2), ("P", 1083.9), ("Q", 1202.3), ("R", 1333.5), ("S", 1479.1),
        ("T", 329.2), ("U", 365.2), ("V", 405.0), ("W", 449.3), ("X", 498.3), ("Y", 552.7), ("Z", 613.1), ("1", 680.0),
        ("2", 754.2), ("3", 836.6), ("4", 927.9), ("5", 1029.2), ("6", 1141.6), ("7", 1266.2), ("8", 1404.4), ("9", 1557.8),
    ].map { Tone(letter: $0.0, hertz: $0.1) }

    /// How far a tone may be from its place: 3 Hz, or 0.5% for the higher
    /// ones. Senders keep within 0.15%; the rest is for measuring weak ones.
    static func reach(_ hertz: Double) -> Double { max(3, 0.005 * hertz) }

    /// Index in `tones` of the tone at a frequency above the carrier.
    static func tone(at hertz: Double) -> Int? {
        tones.indices.filter { abs(tones[$0].hertz - hertz) <= reach(tones[$0].hertz) }
            .min { abs(tones[$0].hertz - hertz) < abs(tones[$1].hertz - hertz) }
    }

    /// The code for two pairs of tones, "AB-CD"; nil unless all four differ.
    static func text(_ first: (Int, Int), _ second: (Int, Int)) -> String? {
        guard Set([first.0, first.1, second.0, second.1]).count == 4 else { return nil }
        func pair(_ p: (Int, Int)) -> String { String([tones[min(p.0, p.1)].letter, tones[max(p.0, p.1)].letter]) }
        return pair(first) + "-" + pair(second)
    }

    /// The frequencies of a code's four tones, pair by pair; nil when it is not a code.
    public static func hertz(_ code: String) -> [Double]? {
        let letters = code.filter { $0 != "-" }
        let found = letters.compactMap { c in tones.first { $0.letter == c }?.hertz }
        return letters.count == 4 && found.count == 4 && Set(letters).count == 4 ? found : nil
    }
}
