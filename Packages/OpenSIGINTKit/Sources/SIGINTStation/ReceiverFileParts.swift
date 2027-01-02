// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTProfiles

/// What a receiver's file holds, in the parts that can be forgotten or
/// loaded one at a time.
public enum ReceiverFilePart: String, CaseIterable, Identifiable, Sendable {
    case birdies, clockPatterns, frequencyReference, levelCalibrations, rollOff, notches, connections

    public var id: String { rawValue }

    /// True for what can hold for another receiver of the same model too.
    /// The rest was measured on one receiver, or set for it.
    public var fitsTheModel: Bool { self == .clockPatterns }
}

extension ReceiverFile {
    public func has(_ part: ReceiverFilePart) -> Bool { count(part) > 0 }

    public func count(_ part: ReceiverFilePart) -> Int {
        switch part {
        case .birdies: return ownLines.count
        case .clockPatterns: return patterns.count
        case .frequencyReference: return frequencyReference == nil ? 0 : 1
        case .levelCalibrations: return levelCalibrations.count
        case .rollOff: return passbandResponses.count
        case .notches: return notches.count
        case .connections: return Set(antennas.keys).union(chains.keys).count
        }
    }

    /// When it was measured, oldest and newest. Nil for what is set rather
    /// than measured, or has no date.
    public func measured(_ part: ReceiverFilePart) -> ClosedRange<Date>? {
        let dates: [Date]
        switch part {
        case .frequencyReference: dates = [frequencyReference?.correction?.date].compactMap { $0 }
        case .levelCalibrations: dates = levelCalibrations.compactMap(\.date)
        case .rollOff: dates = passbandResponses.compactMap(\.date)
        case .birdies, .clockPatterns, .notches, .connections: dates = []
        }
        guard let first = dates.min(), let last = dates.max() else { return nil }
        return first ... last
    }

    public mutating func forget(_ part: ReceiverFilePart) {
        take([part], from: ReceiverFile(name: "", driverName: driverName, profileID: profileID))
    }

    /// Replaces parts by another file's.
    public mutating func take(_ parts: Set<ReceiverFilePart>, from other: ReceiverFile) {
        for part in parts {
            switch part {
            case .birdies: ownLines = other.ownLines
            case .clockPatterns: patterns = other.patterns
            case .frequencyReference: frequencyReference = other.frequencyReference
            case .levelCalibrations: levelCalibrations = other.levelCalibrations
            case .rollOff: passbandResponses = other.passbandResponses
            case .notches: notches = other.notches
            case .connections:
                antennas = other.antennas
                chains = other.chains
            }
            changed[part.rawValue] = other.changed[part.rawValue]
        }
    }

    /// Dates the parts that differ from an earlier state of this file.
    public mutating func dateChanges(since old: ReceiverFile, at date: Date) {
        for part in ReceiverFilePart.allCases where changed[part.rawValue] == old.changed[part.rawValue] {
            var same = self
            same.take([part], from: old)
            if same != self { changed[part.rawValue] = date }
        }
    }

    // MARK: A copy to keep or to give away

    /// Ends the name of a copy. Not `ReceiverFileStore.suffix`, so a copy put
    /// in the app's folder is never taken for the receiver's own file.
    public static let copySuffix = ".receiver-copy.json"

    /// Without what belongs to one person or one Mac: the code made from
    /// the serial number, the notes, the names typed for the unit, and where
    /// the receiver was last tuned.
    public var forACopy: ReceiverFile {
        var copy = self
        copy.code = nil
        copy.notes = ""
        copy.lastUse = nil
        copy.lastOpened = nil
        copy.tookEarlierData = false
        for i in copy.levelCalibrations.indices { copy.levelCalibrations[i].unitName = nil }
        for i in copy.passbandResponses.indices { copy.passbandResponses[i].unitName = nil }
        return copy
    }

    public func copyData() throws -> Data { try ReceiverFileStore.encoder.encode(forACopy) }

    public enum CopyProblem: Error, Equatable, LocalizedError {
        case unreadable, newer

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "This is not a copy of a receiver’s file, or it is damaged."
            case .newer: return "A newer version of the app saved this copy. Update the app to load it."
            }
        }
    }

    /// Reads a saved copy, or a receiver's own file.
    public static func copy(from data: Data) throws -> ReceiverFile {
        struct Version: Decodable { var schemaVersion: Int }
        let decoder = ReceiverFileStore.decoder
        guard let version = try? decoder.decode(Version.self, from: data) else { throw CopyProblem.unreadable }
        guard version.schemaVersion <= currentVersion else { throw CopyProblem.newer }
        guard var file = try? decoder.decode(ReceiverFile.self, from: data) else { throw CopyProblem.unreadable }
        file = file.forACopy
        // It can come from someone else: the widths get their limits again.
        file.notches = file.notches.map { PlacedNotch(id: $0.id, frequency: $0.frequency, width: $0.width, isOn: $0.isOn) }
        for i in file.levelCalibrations.indices { file.levelCalibrations[i].unitName = file.name }
        for i in file.passbandResponses.indices { file.passbandResponses[i].unitName = file.name }
        return file
    }
}
