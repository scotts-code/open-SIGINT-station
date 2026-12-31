// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What an HD Radio station says about itself and how well it is received,
/// read line by line from nrsc5's log (the wording of its main.c).
public struct HDRadioInfo: Equatable, Sendable {
    /// One of the station's programs. HD1 is number 0.
    public struct Program: Equatable, Sendable, Identifiable {
        public var number: Int
        /// "Talk", "Rock" and so on, as the station sends it.
        public var type: String
        /// The station marked it as not open to everyone.
        public var restricted = false

        public var id: Int { number }
        public var name: String { "HD\(number + 1)" }
    }

    public var synchronized = false
    /// The station was listened to for long enough, and no digital signal
    /// was found. One that turns up later is still taken.
    public internal(set) var notFound = false
    public var stationName: String?
    public var slogan: String?
    public var message: String?
    /// An emergency alert, until the station ends it.
    public var alert: String?
    public var programs: [Program] = []
    // The chosen program's.
    public var title: String?
    public var artist: String?
    public var album: String?
    /// How far the digital signal stands above its errors (modulation
    /// error ratio), dB, below and above the station's frequency.
    public var lowerMERDB: Double?
    public var upperMERDB: Double?
    /// The share of bits received wrong, before the decoder corrects them.
    public var bitErrorRate: Double?
    public var audioKbps: Double?

    public init() {}

    /// Takes one line of the log. Lines it does not know change nothing.
    mutating func read(_ line: String) {
        // Each line starts with the time, "20:18:00 ".
        var text = Substring(line)
        let time = line.prefix(9)
        if time.count == 9, time.last == " ", time.filter({ $0 == ":" }).count == 2 { text = line.dropFirst(9) }
        if text == "Synchronized" {
            synchronized = true
            notFound = false
        } else if text == "Lost synchronization" {
            synchronized = false
            lowerMERDB = nil
            upperMERDB = nil
            bitErrorRate = nil
            audioKbps = nil
        } else if text == "Alert ended" {
            alert = nil
        } else if text.hasPrefix("Audio program ") {
            readProgram(text.dropFirst("Audio program ".count))
        } else if let colon = text.range(of: ": ") {
            readValue(String(text[..<colon.lowerBound]), Self.clean(text[colon.upperBound...]))
        }
    }

    private mutating func readValue(_ key: String, _ value: String) {
        let kept: String? = value.isEmpty ? nil : value
        switch key {
        case "Station name": stationName = kept
        case "Slogan": slogan = kept
        case "Message": message = kept
        case "Alert": alert = kept
        case "Title":
            // A new title starts a new item; its other tags follow.
            if kept != title {
                artist = nil
                album = nil
            }
            title = kept
        case "Artist": artist = kept
        case "Album": album = kept
        case "MER":
            // "8.8 dB (lower), 4.4 dB (upper)"
            let parts = value.components(separatedBy: ", ")
            guard parts.count == 2 else { return }
            lowerMERDB = Self.number(parts[0])
            upperMERDB = Self.number(parts[1])
        case "BER": bitErrorRate = Self.number(value)
        case "Audio bit rate": audioKbps = Self.number(value)
        default: break
        }
    }

    /// "0: public, type: Talk, sound experience 0"
    private mutating func readProgram(_ text: Substring) {
        guard let colon = text.range(of: ": "), let number = Int(text[..<colon.lowerBound]), (0 ... 7).contains(number) else { return }
        let parts = text[colon.upperBound...].components(separatedBy: ", ")
        var program = Program(number: number, type: "", restricted: parts[0] == "restricted")
        if let type = parts.first(where: { $0.hasPrefix("type: ") }) { program.type = Self.clean(type.dropFirst(6)) }
        // A station that gives no type sends "None".
        if program.type == "None" { program.type = "" }
        programs.removeAll { $0.number == number }
        programs.append(program)
        programs.sort { $0.number < $1.number }
    }

    /// The number a text starts with.
    private static func number(_ text: String) -> Double? {
        Double(text.prefix { $0.isNumber || $0 == "." || $0 == "-" })
    }

    /// A station's text without control characters, at most 300 characters.
    private static func clean(_ text: Substring) -> String {
        let shown = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespaces).prefix(300))
    }
}
