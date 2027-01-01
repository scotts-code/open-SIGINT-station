// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A station as a file has it, before the user decides what to keep.
public struct ImportedStation: Equatable, Sendable, Identifiable {
    /// Its place in the file, from 0.
    public var id: Int
    public var station: Station
    /// The banks the file puts it in.
    public var banks: [String]
    /// Something the user should look at: a mode that is unusual there, or
    /// one the file doesn't say.
    public var question: ModeQuestion?

    public init(id: Int, station: Station, banks: [String] = [], question: ModeQuestion? = nil) {
        self.id = id
        self.station = station
        self.banks = banks
        self.question = question
    }
}

/// Why a station's mode is pointed out, and what it could be instead.
public struct ModeQuestion: Equatable, Sendable {
    public var text: String
    /// The other mode to offer, by its id; nil when there is none to offer.
    public var other: String?

    public init(text: String, other: String?) {
        self.text = text
        self.other = other
    }
}

/// Stations read from a file another program made.
public struct StationFile: Equatable, Sendable {
    /// What made it, for the user: "CHIRP file", "RT Systems file for Yaesu VX-8".
    public var kind: String
    public var stations: [ImportedStation]
    /// What could not be read, for the user.
    public var notes: [String]

    public init(kind: String, stations: [ImportedStation], notes: [String] = []) {
        self.kind = kind
        self.stations = stations
        self.notes = notes
    }

    /// The banks in use, in the order they first appear.
    public var banks: [String] {
        var names: [String] = []
        for name in stations.flatMap(\.banks) where !names.contains(name) { names.append(name) }
        return names
    }

    public enum Problem: Error, Equatable, LocalizedError {
        case unknownKind
        case missingColumns([String])
        case noStations
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .unknownKind:
                return "This is not a file the app can read stations from. It reads CHIRP's CSV files and RT Systems' radio files."
            case .missingColumns(let names):
                return "This CSV file has no column named " + names.joined(separator: " or ") + ", so it isn't laid out as CHIRP does it."
            case .noStations:
                return "There are no stations in this file."
            case .damaged(let what):
                return "This RT Systems file is not laid out as expected (\(what)), so nothing was read from it."
            }
        }
    }

    public static func read(_ data: Data) throws -> StationFile {
        let file = RTSystemsFile.isOne(data) ? try RTSystemsFile.read(data) : try ChirpFile.read(data)
        guard !file.stations.isEmpty else { throw Problem.noStations }
        return file
    }
}

/// What a mode's name in a radio's file means here.
enum RadioMode {
    /// The app's mode for a CHIRP mode name; nil when it can't be heard as
    /// what it is, or the file leaves it to the radio.
    static func id(chirp name: String) -> String? {
        switch name.uppercased() {
        case "FM", "NFM": return "nfm"
        case "WFM": return "wfm"
        case "AM", "NAM": return "am"
        case "USB": return "usb"
        case "LSB": return "lsb"
        case "CW", "NCW", "CWR", "NCWR": return "cw"
        case "DV": return "dstar"
        default: return nil
        }
    }

    /// CHIRP's name for one of the app's modes.
    static func chirp(_ id: String) -> String {
        switch id {
        case "nfm": return "FM"
        case "dstar": return "DV"
        case "freedv": return "USB"
        default: return id.uppercased()
        }
    }

    /// What a mode id is called in the app.
    static func name(_ id: String) -> String {
        switch id {
        case "dstar": return "D-STAR"
        case "freedv": return "FreeDV"
        default: return id.uppercased()
        }
    }

    /// The mode nearly everyone uses at a frequency, where there is one.
    static func usual(at hertz: Double) -> (id: String, why: String)? {
        switch hertz / 1e6 {
        case 88 ... 108: return ("wfm", "FM broadcast stations use WFM")
        case 118 ... 137: return ("am", "Aircraft channels use AM")
        case 144 ... 174, 400 ... 512: return ("nfm", "Most stations here use NFM")
        default: return nil
        }
    }

    /// The mode of a station and, when the user should look at it, why.
    /// The file's mode is never changed here.
    static func settle(named name: String, known: String?, at hertz: Double) -> (id: String, question: ModeQuestion?) {
        let usual = usual(at: hertz)
        guard let known else {
            let id = usual?.id ?? "nfm"
            let said = name.isEmpty || name.uppercased() == "AUTO" ? "The file leaves the mode to the radio"
                : "The app can't play \(name)"
            return (id, ModeQuestion(text: "\(said), so it is set to \(Self.name(id)).", other: nil))
        }
        // Digital voice and sideband are picked on purpose.
        guard let usual, usual.id != known, ["am", "nfm", "wfm"].contains(known) else { return (known, nil) }
        return (known, ModeQuestion(text: usual.why + ".", other: usual.id))
    }
}
