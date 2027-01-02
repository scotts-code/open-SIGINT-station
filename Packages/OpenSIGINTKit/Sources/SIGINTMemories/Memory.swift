// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A place to listen: what a radio's memory channel, a repeater directory
/// and one of the app's own memories have in common.
public struct Station: Codable, Equatable, Sendable {
    public var name: String
    public var frequencyHz: Double
    /// The app's Listen mode by its id: "nfm", "am", "dstar".
    public var mode: String
    /// How far the transmit frequency lies from `frequencyHz`, Hz; 0 for
    /// none. Shown and exported only: the app doesn't transmit.
    public var shiftHz: Double
    public var comment: String
    /// What the file it came from said, under CHIRP's column names (tones,
    /// power, D-STAR call signs), so that it goes back out unchanged.
    public var fields: [String: String]
    /// The user looked at an unusual mode and kept it.
    public var keepsMode: Bool

    public init(name: String, frequencyHz: Double, mode: String, shiftHz: Double = 0, comment: String = "",
                fields: [String: String] = [:], keepsMode: Bool = false) {
        self.name = name
        self.frequencyHz = frequencyHz
        self.mode = mode
        self.shiftHz = shiftHz
        self.comment = comment
        self.fields = fields
        self.keepsMode = keepsMode
    }

    private enum CodingKeys: String, CodingKey { case name, frequencyHz, mode, shiftHz, comment, fields, keepsMode }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let frequency = try c.decode(Double.self, forKey: .frequencyHz)
        guard frequency.isFinite, frequency > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .frequencyHz, in: c, debugDescription: "The frequency must be above 0 Hz.")
        }
        self.init(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "", frequencyHz: frequency,
                  mode: try c.decode(String.self, forKey: .mode),
                  shiftHz: try c.decodeIfPresent(Double.self, forKey: .shiftHz) ?? 0,
                  comment: try c.decodeIfPresent(String.self, forKey: .comment) ?? "",
                  fields: try c.decodeIfPresent([String: String].self, forKey: .fields) ?? [:],
                  keepsMode: try c.decodeIfPresent(Bool.self, forKey: .keepsMode) ?? false)
    }

    /// The same place heard the same way: how an import finds what the user
    /// already has. Names don't count, since radios cut them short.
    public func isSamePlace(as other: Station) -> Bool {
        abs(frequencyHz - other.frequencyHz) < 50 && mode == other.mode
    }
}

/// A saved frequency with its settings, like a radio's memory channel. What
/// is nil stays as it is when jumping there.
public struct Memory: Codable, Equatable, Sendable, Identifiable {
    /// How it sounds. Always kept for a memory saved in the app; a file from
    /// a radio has none of it.
    public struct Sound: Codable, Equatable, Sendable {
        public var filterHz: Double
        /// Nil: squelch off.
        public var squelchDB: Double?
        /// The audio AGC by its id.
        public var agc: String

        public init(filterHz: Double, squelchDB: Double?, agc: String) {
            self.filterHz = filterHz
            self.squelchDB = squelchDB
            self.agc = agc
        }
    }

    /// The receiver's gain controls, which mean something on that receiver
    /// model only.
    public struct Gain: Codable, Equatable, Sendable {
        public var receiverModel: String
        /// Nil: the receiver's own AGC.
        public var fixedDB: Double?
        /// Driver controls such as the LNA state. Never the antenna power.
        public var options: [String: Double]

        public init(receiverModel: String, fixedDB: Double?, options: [String: Double]) {
            self.receiverModel = receiverModel
            self.fixedDB = fixedDB
            self.options = options
        }
    }

    public var id: UUID
    /// The number on its badge, from 1: "M07".
    public internal(set) var number: Int
    public var station: Station
    /// The banks it is in; none is fine.
    public var banks: [UUID]
    public var sound: Sound?
    /// Listen opens only on this access tone (CTCSS), Hz. Nil: no tone
    /// squelch, whatever Listen had before.
    public var toneSquelchHz: Double?
    public var inputName: String?
    public var sampleRate: Double?
    public var gain: Gain?
    /// The live decoder to start, by its id.
    public var decoder: String?
    /// How much of the band is on screen, Hz.
    public var visibleWidthHz: Double?
    /// The file it was imported from.
    public var source: String?

    public init(id: UUID = UUID(), number: Int = 0, station: Station, banks: [UUID] = [], sound: Sound? = nil, inputName: String? = nil,
                sampleRate: Double? = nil, gain: Gain? = nil, decoder: String? = nil, visibleWidthHz: Double? = nil, source: String? = nil,
                toneSquelchHz: Double? = nil) {
        self.id = id
        self.number = number
        self.station = station
        self.banks = banks
        self.sound = sound
        self.inputName = inputName
        self.sampleRate = sampleRate
        self.gain = gain
        self.decoder = decoder
        self.visibleWidthHz = visibleWidthHz
        self.source = source
        self.toneSquelchHz = toneSquelchHz
    }

    public var label: String { Self.label(number) }
    public static func label(_ number: Int) -> String { number < 10 ? "M0\(number)" : "M\(number)" }
}

/// A named group of memories. A memory can be in several.
public struct MemoryBank: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public internal(set) var name: String
    /// Shown on the Memory bar.
    public var isOnBar: Bool

    public init(id: UUID = UUID(), name: String, isOnBar: Bool = true) {
        self.id = id
        self.name = name
        self.isOnBar = isOnBar
    }
}

/// Stations someone else publishes: a repeater directory, or the file an
/// organization gives its members. Read-only, and replaced as a whole.
public struct StationList: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public internal(set) var name: String
    public internal(set) var stations: [Station]
    /// The file it was imported from, and when.
    public internal(set) var source: String
    public internal(set) var imported: Date
    public var isOnBar: Bool

    public init(id: UUID = UUID(), name: String, stations: [Station], source: String, imported: Date, isOnBar: Bool = false) {
        self.id = id
        self.name = name
        self.stations = stations
        self.source = source
        self.imported = imported
        self.isOnBar = isOnBar
    }
}
