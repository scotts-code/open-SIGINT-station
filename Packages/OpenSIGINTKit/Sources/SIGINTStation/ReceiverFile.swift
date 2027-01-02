// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTMeasure
import SIGINTProfiles

/// Everything the app knows about one receiver: the one on the desk, not
/// its model. One file each, under a name the user chooses.
///
/// What belongs to the place (noise sources), to antennas and cables, or to
/// signals (memories, remembered carriers) is not in it. It says only which
/// antenna and signal chain are on each input.
///
/// A receiver is recognized by `code`, which is made from its serial number
/// but doesn't show it (see `ReceiverCode`).
public struct ReceiverFile: Codable, Sendable, Equatable, Identifiable {
    /// How the receiver was last used.
    public struct LastUse: Codable, Sendable, Equatable {
        public var channelSettings: [ReceiverSettings]
        public var displayedChannel: Int?
        /// Each tuner's settings when both last ran.
        public var firstTuner: ReceiverSettings?
        public var secondTuner: ReceiverSettings?
        /// The sample rate from before both tuners ran.
        public var singleTunerRate: Double?

        public init(channelSettings: [ReceiverSettings], displayedChannel: Int? = nil, firstTuner: ReceiverSettings? = nil,
                    secondTuner: ReceiverSettings? = nil, singleTunerRate: Double? = nil) {
            self.channelSettings = channelSettings
            self.displayedChannel = displayedChannel
            self.firstTuner = firstTuner
            self.secondTuner = secondTuner
            self.singleTunerRate = singleTunerRate
        }
    }

    public static let currentVersion = 1

    public var schemaVersion = Self.currentVersion
    public var id = UUID()
    public var name: String
    public var notes = ""
    public var driverName: String
    /// The model's profile (see `ReceiverProfile`).
    public var profileID: String
    public var code: String?
    /// False until the user has said which receiver this is.
    public var isConfirmed = false
    /// True when it was given what older versions had saved for the model.
    public var tookEarlierData = false
    public var lastOpened: Date?

    /// Lines the receiver makes itself ("birdies"), and the rules that
    /// foretell them.
    public var ownLines: [ReceiverOwnLine] = []
    public var patterns: [ClockPattern] = []
    public var frequencyReference: FrequencyReference?
    public var levelCalibrations: [LevelCalibration] = []
    public var passbandResponses: [PassbandResponse] = []
    public var notches: [PlacedNotch] = []
    /// Antenna and chain ids by input name ("" for a receiver without named inputs).
    public var antennas: [String: String] = [:]
    public var chains: [String: String] = [:]
    public var lastUse: LastUse?
    /// When each part last changed, by `ReceiverFilePart`.
    public var changed: [String: Date] = [:]

    public init(name: String, driverName: String, profileID: String) {
        self.name = name
        self.driverName = driverName
        self.profileID = profileID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Decodable>(_ key: CodingKeys) throws -> [T] { try values.decodeIfPresent([T].self, forKey: key) ?? [] }
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
        driverName = try values.decode(String.self, forKey: .driverName)
        profileID = try values.decode(String.self, forKey: .profileID)
        code = try values.decodeIfPresent(String.self, forKey: .code)
        isConfirmed = try values.decodeIfPresent(Bool.self, forKey: .isConfirmed) ?? true
        tookEarlierData = try values.decodeIfPresent(Bool.self, forKey: .tookEarlierData) ?? false
        lastOpened = try values.decodeIfPresent(Date.self, forKey: .lastOpened)
        ownLines = try list(.ownLines)
        patterns = try list(.patterns)
        frequencyReference = try values.decodeIfPresent(FrequencyReference.self, forKey: .frequencyReference)
        levelCalibrations = try list(.levelCalibrations)
        passbandResponses = try list(.passbandResponses)
        notches = try list(.notches)
        antennas = try values.decodeIfPresent([String: String].self, forKey: .antennas) ?? [:]
        chains = try values.decodeIfPresent([String: String].self, forKey: .chains) ?? [:]
        lastUse = try values.decodeIfPresent(LastUse.self, forKey: .lastUse)
        changed = try values.decodeIfPresent([String: Date].self, forKey: .changed) ?? [:]
    }

    // MARK: What older versions saved by model

    /// Takes over what was measured or set for the model before there was a
    /// file for each receiver.
    public mutating func take(_ earlier: EarlierReceiverData) {
        ownLines = earlier.ownLines
        patterns = earlier.patterns
        frequencyReference = earlier.frequencyReference
        levelCalibrations = earlier.levelCalibrations
        passbandResponses = earlier.passbandResponses
        notches = earlier.notches
        antennas = earlier.antennas
        chains = earlier.chains
        tookEarlierData = true
    }

    /// Empty again, except for its name, its code and how it is used now.
    public mutating func forgetEarlierData() {
        let now = lastUse
        take(EarlierReceiverData())
        lastUse = now
        tookEarlierData = false
    }
}

/// What versions before `ReceiverFile` saved for a receiver model, in
/// several files. They are read, never changed: they stay as a backup.
public struct EarlierReceiverData: Sendable, Equatable {
    public var ownLines: [ReceiverOwnLine] = []
    public var patterns: [ClockPattern] = []
    public var frequencyReference: FrequencyReference?
    public var levelCalibrations: [LevelCalibration] = []
    public var passbandResponses: [PassbandResponse] = []
    public var notches: [PlacedNotch] = []
    public var antennas: [String: String] = [:]
    public var chains: [String: String] = [:]

    public init() {}

    public var isEmpty: Bool { self == EarlierReceiverData() }

    /// - Parameters:
    ///   - profiles: the folder with profiles, calibrations and assignments.
    ///   - session: the folder with the birdies and notches, if any.
    public static func read(profileID: String, profiles: ProfileStore, session: URL?) -> EarlierReceiverData {
        func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
            (session?.appendingPathComponent(name)).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        func onInputs(_ byInput: [String: String]) -> [String: String] {
            let prefix = profileID + "/"
            return Dictionary(byInput.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) },
                              uniquingKeysWith: { first, _ in first })
        }
        var out = EarlierReceiverData()
        let lines = load(ReceiverOwnLines.self, "receiver-own-lines.json")
        out.ownLines = lines?.byReceiver[profileID] ?? []
        out.patterns = lines?.patterns[profileID] ?? []
        out.notches = load([String: [PlacedNotch]].self, "notches.json")?[profileID] ?? []
        out.frequencyReference = (try? profiles.receiver(id: profileID))?.frequencyReference
        out.levelCalibrations = ((try? profiles.levelCalibrations()) ?? []).filter { $0.conditions.receiverID == profileID }
        out.passbandResponses = ((try? profiles.passbandResponses()) ?? []).filter { $0.receiverID == profileID }
        out.antennas = onInputs((try? profiles.assignments())?.byInput ?? [:])
        out.chains = onInputs((try? profiles.chainAssignments())?.byInput ?? [:])
        return out
    }
}

/// The receiver files on disk, one readable JSON file each:
///
///     shack-rspduo.receiver-file.json
///
/// Named after the receiver when it is saved, so renaming one renames its
/// file. They are user files, never part of the repository.
public struct ReceiverFileStore: Sendable {
    public static let suffix = ".receiver-file.json"
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Every readable file by its name on disk, and the names of those that
    /// can't be read. A file that can't be read, or that a newer version
    /// wrote, is left alone.
    public func load() -> (files: [String: ReceiverFile], unreadable: [String]) {
        var files: [String: ReceiverFile] = [:], unreadable: [String] = []
        for url in urls() {
            if let file = Self.read(url) {
                // A copy made by hand in the Finder is not a second receiver.
                if !files.values.contains(where: { $0.id == file.id }) { files[url.lastPathComponent] = file }
            } else {
                unreadable.append(url.lastPathComponent)
            }
        }
        return (files, unreadable)
    }

    /// - Parameter previous: its name on disk until now, if it has one.
    /// - Returns: its name on disk from now on.
    public func save(_ file: ReceiverFile, previous: String?) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = freeName(for: file, previous: previous)
        try Self.encoder.encode(file).write(to: directory.appendingPathComponent(name), options: .atomic)
        if let previous, previous != name { try? delete(previous) }
        return name
    }

    public func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func urls() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(Self.suffix) }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    private static func read(_ url: URL) -> ReceiverFile? {
        guard let data = try? Data(contentsOf: url), let file = try? decoder.decode(ReceiverFile.self, from: data),
              file.schemaVersion <= ReceiverFile.currentVersion else { return nil }
        return file
    }

    /// The name in letters that are safe in a file name, with a number when
    /// another receiver has it.
    private func freeName(for file: ReceiverFile, previous: String?) -> String {
        let safe = file.name.lowercased().unicodeScalars.map { (scalar: Unicode.Scalar) -> String in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
        }.joined().split(separator: "-").joined(separator: "-").prefix(60)
        let stem = safe.isEmpty ? "receiver" : String(safe)
        var number = 1
        while true {
            let name = stem + (number == 1 ? "" : "-\(number)") + Self.suffix
            if name == previous || !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) { return name }
            number += 1
        }
    }
}
