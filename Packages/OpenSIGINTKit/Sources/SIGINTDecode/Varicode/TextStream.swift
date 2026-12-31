// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// One character read from a PSK31 or MFSK16 signal.
struct TextCharacter {
    /// Number in Latin-1.
    var number: Int
    /// Seconds from the start of the input. The end lies a little before
    /// the next character may start.
    var start: Double
    var end: Double
}

/// Text read from one signal.
struct TextReading {
    /// Hertz from the center of the samples: the carrier, or the lowest tone.
    var offsetHz: Double
    /// In 2500 Hz, as the other modes give it.
    var snrDB: Double
    var characters: [TextCharacter]
}

/// What PSK31 and MFSK16 share: long inputs are read a piece at a time, so
/// that small errors of a transmitter's clock and drift do not add up, and
/// the characters become messages.
enum TextStream {
    /// Seconds read at once, and how far pieces reach into each other.
    static let piece = 20.0

    /// - Parameters:
    ///   - overlap: seconds two pieces share: what a character needs on
    ///     both sides of it to be read well.
    ///   - tail: seconds needed after the start of a character.
    ///   - read: every signal in a piece, strongest first.
    static func read(_ block: IQBlock, overlap: Double, tail: Double, sameSignalHz: Double, read: ([Float]) -> [TextReading]) -> [TextReading] {
        let total = block.duration
        guard total > piece + overlap else { return read(block.samples) }
        var tracks: [TextReading] = [], start = 0.0
        while true {
            let end = min(total, start + piece), last = end >= total
            let from = Int(start * block.sampleRate), to = min(block.count, Int(end * block.sampleRate))
            for var found in read(Array(block.samples[2 * from ..< 2 * to])) {
                for i in found.characters.indices {
                    found.characters[i].start += start
                    found.characters[i].end += start
                }
                if !last { found.characters.removeAll { $0.start >= end - tail } }
                if let i = tracks.indices.min(by: { abs(tracks[$0].offsetHz - found.offsetHz) < abs(tracks[$1].offsetHz - found.offsetHz) }),
                   abs(tracks[i].offsetHz - found.offsetHz) < sameSignalHz {
                    let read = tracks[i].characters.last?.end ?? 0
                    tracks[i].characters += found.characters.filter { $0.start >= read }
                    // Follows a slow drift.
                    tracks[i].offsetHz = found.offsetHz
                } else if !found.characters.isEmpty {
                    tracks.append(found)
                }
            }
            if last { break }
            // The last piece is as long as the others, to know its signals as well.
            start = min(end - overlap, total - piece)
        }
        return tracks
    }

    /// Seconds without a character after which a new line is begun.
    static let pause = 3.0

    /// One message for each character, or for each line of text.
    static func messages(_ readings: [TextReading], id: String, byCharacter: Bool, centerHz: Double) -> [DecodedMessage] {
        var out: [DecodedMessage] = []
        for reading in readings {
            func message(_ at: Double, _ text: String, _ fields: [String: String]) -> DecodedMessage {
                DecodedMessage(decoderID: id, timeOffset: at, frequencyHz: centerHz + reading.offsetHz, snrDB: reading.snrDB, text: text, fields: fields)
            }
            if byCharacter {
                out += reading.characters.map { message($0.start, String(character($0.number)), ["end": String(format: "%.3f", $0.end - $0.start)]) }
                continue
            }
            var line = "", start = 0.0, last = -Double.infinity
            func finish() {
                let shown = line.trimmingCharacters(in: .whitespaces)
                if !shown.isEmpty { out.append(message(start, shown, [:])) }
                line = ""
            }
            for c in reading.characters {
                if c.start - last > pause { finish() }
                last = c.end
                switch character(c.number) {
                case "\n", "\r": finish()
                case "\u{8}": _ = line.popLast()
                case let shown where isPrinted(shown):
                    if line.isEmpty, shown == " " { break }
                    if line.isEmpty { start = c.start }
                    line.append(shown)
                default: break
                }
            }
            finish()
        }
        return out.sorted { $0.timeOffset < $1.timeOffset }
    }

    static func character(_ number: Int) -> Character { Character(Unicode.Scalar(UInt8(clamping: number))) }

    /// Whether a character shows on a line: not a control character.
    static func isPrinted(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { $0.value >= 32 && !(127 ... 159).contains($0.value) }
    }
}
