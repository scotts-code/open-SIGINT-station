// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Saves and loads receiver profiles, antenna profiles and antenna
/// assignments as JSON files in one directory:
///
///     <id>.receiver.json   one per receiver profile
///     <id>.antenna.json    one per antenna profile
///     assignments.json     which antenna is on which input
///
/// These names are git-ignored by the repository, because they can hold
/// serial numbers and locations. Writes are atomic, so a crash never leaves
/// a half-written profile.
public struct ProfileStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public enum StoreError: LocalizedError, Equatable {
        case invalidID(String)
        case newerSchema(file: String, version: Int, supported: Int)
        case notFound(String)

        public var errorDescription: String? {
            switch self {
            case .invalidID(let id):
                return "\(id) is not a valid profile id: use letters, digits, '.', '_' and '-' only."
            case .newerSchema(let file, let version, let supported):
                return "\(file) was written by a newer version of the app (layout \(version); this version reads up to \(supported))."
            case .notFound(let id):
                return "No profile with id \(id)."
            }
        }
    }

    static let receiverSuffix = ".receiver.json"
    static let antennaSuffix = ".antenna.json"
    static let assignmentsFile = "assignments.json"

    /// True if an id is safe to use as a file name.
    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, id.first != "." else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII || "._-".unicodeScalars.contains(scalar)
        }
    }

    // MARK: Receivers

    public func save(_ profile: ReceiverProfile) throws {
        try write(profile, id: profile.id, suffix: Self.receiverSuffix)
    }

    public func receiver(id: String) throws -> ReceiverProfile {
        try read(ReceiverProfile.self, id: id, suffix: Self.receiverSuffix, supported: ReceiverProfile.currentSchemaVersion)
    }

    public func receivers() throws -> [ReceiverProfile] {
        try ids(suffix: Self.receiverSuffix).map { try receiver(id: $0) }
    }

    public func deleteReceiver(id: String) throws {
        try delete(id: id, suffix: Self.receiverSuffix)
    }

    // MARK: Antennas

    public func save(_ profile: AntennaProfile) throws {
        try write(profile, id: profile.id, suffix: Self.antennaSuffix)
    }

    public func antenna(id: String) throws -> AntennaProfile {
        try read(AntennaProfile.self, id: id, suffix: Self.antennaSuffix, supported: AntennaProfile.currentSchemaVersion)
    }

    public func antennas() throws -> [AntennaProfile] {
        try ids(suffix: Self.antennaSuffix).map { try antenna(id: $0) }
    }

    /// Deletes an antenna profile and any assignment to it.
    public func deleteAntenna(id: String) throws {
        try delete(id: id, suffix: Self.antennaSuffix)
        var assignments = try self.assignments()
        assignments.removeAntenna(id: id)
        try save(assignments)
    }

    // MARK: Assignments

    public func assignments() throws -> AntennaAssignments {
        let url = directory.appendingPathComponent(Self.assignmentsFile)
        guard FileManager.default.fileExists(atPath: url.path) else { return AntennaAssignments() }
        return try JSONDecoder.profiles.decode(AntennaAssignments.self, from: Data(contentsOf: url))
    }

    public func save(_ assignments: AntennaAssignments) throws {
        try createDirectory()
        try JSONEncoder.profiles.encode(assignments).write(to: directory.appendingPathComponent(Self.assignmentsFile), options: .atomic)
    }

    /// Puts an antenna on a receiver input in one step (AN-03) and returns
    /// the updated assignments.
    @discardableResult
    public func switchAntenna(to antennaID: String, receiverID: String, inputName: String) throws -> AntennaAssignments {
        _ = try antenna(id: antennaID) // must exist
        var assignments = try self.assignments()
        assignments.assign(antennaID: antennaID, receiverID: receiverID, inputName: inputName)
        try save(assignments)
        return assignments
    }

    /// The antenna on a receiver input, if one is assigned and exists.
    public func activeAntenna(receiverID: String, inputName: String) throws -> AntennaProfile? {
        guard let id = try assignments().antennaID(receiverID: receiverID, inputName: inputName) else { return nil }
        return try? antenna(id: id)
    }

    // MARK: Files

    private func createDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(id: String, suffix: String) throws -> URL {
        guard Self.isValidID(id) else { throw StoreError.invalidID(id) }
        return directory.appendingPathComponent(id + suffix)
    }

    private func write<T: Encodable>(_ value: T, id: String, suffix: String) throws {
        let url = try url(id: id, suffix: suffix)
        try createDirectory()
        try JSONEncoder.profiles.encode(value).write(to: url, options: .atomic)
    }

    private struct Versioned: Decodable { var schemaVersion: Int }

    private func read<T: Decodable>(_ type: T.Type, id: String, suffix: String, supported: Int) throws -> T {
        let url = try url(id: id, suffix: suffix)
        guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.notFound(id) }
        let data = try Data(contentsOf: url)
        let version = try JSONDecoder.profiles.decode(Versioned.self, from: data).schemaVersion
        guard version <= supported else {
            throw StoreError.newerSchema(file: url.lastPathComponent, version: version, supported: supported)
        }
        return try JSONDecoder.profiles.decode(type, from: data)
    }

    private func delete(id: String, suffix: String) throws {
        let url = try url(id: id, suffix: suffix)
        guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.notFound(id) }
        try FileManager.default.removeItem(at: url)
    }

    private func ids(suffix: String) throws -> [String] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(suffix) }
            .map { String($0.dropLast(suffix.count)) }
            .filter(Self.isValidID)
            .sorted()
    }
}

extension JSONEncoder {
    /// Readable, stable JSON for profile files.
    static var profiles: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var profiles: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
