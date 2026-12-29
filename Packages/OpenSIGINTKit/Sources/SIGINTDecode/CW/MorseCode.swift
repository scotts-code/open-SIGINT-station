// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// International Morse code (Recommendation ITU-R M.1677-1), plus the
/// procedural signals operators send as one character.
public enum MorseCode {
    /// Shown for a pattern that is no Morse character.
    public static let unknown = "*"

    /// Patterns by character: "." for a dot, "-" for a dash.
    public static let patterns: [String: String] = [
        "A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".", "F": "..-.", "G": "--.", "H": "....", "I": "..",
        "J": ".---", "K": "-.-", "L": ".-..", "M": "--", "N": "-.", "O": "---", "P": ".--.", "Q": "--.-", "R": ".-.",
        "S": "...", "T": "-", "U": "..-", "V": "...-", "W": ".--", "X": "-..-", "Y": "-.--", "Z": "--..",
        "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-", "5": ".....", "6": "-....", "7": "--...",
        "8": "---..", "9": "----.",
        ".": ".-.-.-", ",": "--..--", "?": "..--..", "/": "-..-.", "=": "-...-", "-": "-....-", ":": "---...",
        "'": ".----.", "\"": ".-..-.", ")": "-.--.-", "@": ".--.-.",
        // "(" has the same pattern as <KN>, which is far more common on the air; "+" the same as <AR>.
        "<KN>": "-.--.", "<AR>": ".-.-.", "<SK>": "...-.-", "<AS>": ".-...", "<BK>": "-...-.-",
        "<SOS>": "...---...", "<HH>": "........",
    ]

    static let characters: [String: String] = Dictionary(uniqueKeysWithValues: patterns.map { ($1, $0) })

    /// The character for a pattern, or `unknown`.
    public static func character(_ pattern: String) -> String { characters[pattern] ?? unknown }

    /// Splits text into characters and procedural signals ("<AR>").
    /// Lower case is read as upper case; anything with no pattern is left out.
    static func tokens(_ word: Substring) -> [String] {
        var out: [String] = []
        var rest = word.uppercased()[...]
        while let first = rest.first {
            if first == "<", let end = rest.firstIndex(of: ">") {
                out.append(String(rest[...end]))
                rest = rest[rest.index(after: end)...]
            } else {
                out.append(String(first))
                rest = rest.dropFirst()
            }
        }
        return out.filter { patterns[$0] != nil }
    }
}

/// Keyed-carrier waveforms, for test signals.
public enum CWModulator {
    /// How the text is sent.
    public struct Keying: Sendable {
        /// Words a minute, by the word PARIS: a dot lasts 1.2 s / speed.
        public var wordsPerMinute = 20.0
        /// Length of a dash in dots.
        public var dash = 3.0
        /// Spread of each length as a fraction of itself, for a hand key.
        public var jitter = 0.0
        /// Rise and fall time, seconds.
        public var edge = 0.005

        public init(wordsPerMinute: Double = 20, dash: Double = 3, jitter: Double = 0, edge: Double = 0.005) {
            self.wordsPerMinute = wordsPerMinute
            self.dash = dash
            self.jitter = jitter
            self.edge = edge
        }
    }

    /// Key-down stretches of a text: start and length in seconds.
    /// - Parameter spread: a unit normal random number for each length.
    public static func marks(_ text: String, keying: Keying, spread: () -> Double = { 0 }) -> [(start: Double, length: Double)] {
        let dot = 1.2 / keying.wordsPerMinute
        func length(_ units: Double) -> Double { units * dot * max(0.3, 1 + keying.jitter * spread()) }
        var out: [(start: Double, length: Double)] = []
        var t = 0.0
        for (w, word) in text.split(separator: " ").enumerated() {
            if w > 0 { t += length(7) }
            for (c, token) in MorseCode.tokens(word).enumerated() {
                if c > 0 { t += length(3) }
                for (e, element) in (MorseCode.patterns[token] ?? "").enumerated() {
                    if e > 0 { t += length(1) }
                    let mark = length(element == "." ? 1 : keying.dash)
                    out.append((t, mark))
                    t += mark
                }
            }
        }
        return out
    }

    /// Adds a keyed carrier to interleaved I/Q.
    public static func add(_ marks: [(start: Double, length: Double)], to iq: inout [Float], sampleRate: Double, offsetHz: Double,
                           amplitude: Double, startTime: Double, edge: Double = 0.005) {
        let n = iq.count / 2
        let w = 2 * Double.pi * offsetHz / sampleRate
        for mark in marks {
            // Raised-cosine edges, half their height at the mark's ends.
            let on = startTime + mark.start, off = on + mark.length
            let lo = max(0, Int((on - edge / 2) * sampleRate)), hi = min(n - 1, Int((off + edge / 2) * sampleRate) + 1)
            guard lo <= hi else { continue }
            for k in lo ... hi {
                let t = Double(k) / sampleRate
                let inside = min(t - on, off - t) / max(edge, 1e-9) + 0.5
                let level = amplitude * (0.5 - 0.5 * cos(Double.pi * min(1, max(0, inside))))
                iq[2 * k] += Float(level * cos(w * Double(k)))
                iq[2 * k + 1] += Float(level * sin(w * Double(k)))
            }
        }
    }
}
