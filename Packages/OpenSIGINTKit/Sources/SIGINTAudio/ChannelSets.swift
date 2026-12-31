// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// How a receiver was set when a channel set was saved, so that opening the
/// set can offer to tune it there again.
public struct ChannelSetReceiver: Codable, Equatable, Sendable {
    public var tuner: TunerRef
    /// The receiver's name, to say which one is missing.
    public var name: String
    public var centerFrequencyHz: Double
    public var sampleRate: Double
    /// Antenna input, when the receiver has a choice.
    public var inputName: String?

    public init(tuner: TunerRef, name: String, centerFrequencyHz: Double, sampleRate: Double, inputName: String? = nil) {
        self.tuner = tuner
        self.name = name
        self.centerFrequencyHz = centerFrequencyHz
        self.sampleRate = sampleRate
        self.inputName = inputName
    }
}

/// A named group of channels, with where the receivers were.
public struct ChannelSet: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public internal(set) var name: String
    public var list: ChannelList
    public var receivers: [ChannelSetReceiver]

    public init(id: UUID = UUID(), name: String, list: ChannelList, receivers: [ChannelSetReceiver]) {
        self.id = id
        self.name = name
        self.list = list
        self.receivers = receivers
    }

    /// The set with its tuners replaced by the ones the station knows now. A
    /// tuner with no match stays, so its channels show their receiver as
    /// stopped and are not lost.
    public func onTuners(_ match: (ChannelSetReceiver) -> TunerRef?) -> ChannelSet {
        var changed = self
        var now: [TunerRef: TunerRef] = [:]
        for index in receivers.indices {
            guard let tuner = match(receivers[index]) else { continue }
            now[receivers[index].tuner] = tuner
            changed.receivers[index].tuner = tuner
        }
        for channel in list.channels {
            guard let tuner = now[channel.tuner] else { continue }
            changed.list.update(channel.id) { $0.tuner = tuner }
        }
        return changed
    }
}

/// The saved channel sets, in channel-sets.json in the app's own folder
/// (Application Support), readable by this user only. Never in the
/// repository or in anything exported.
public struct ChannelSetStore: Sendable {
    public static let fileName = "channel-sets.json"
    static let version = 1

    private struct File: Codable {
        var version: Int
        var sets: [ChannelSet]
    }

    public let url: URL
    public private(set) var sets: [ChannelSet] = []
    /// What went wrong while loading, for the user; nil when all is well.
    public private(set) var problem: String?

    /// Loads the sets in `directory`. A file that can't be read is renamed,
    /// never overwritten; if even that fails, nothing is saved over it.
    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
            guard file.version <= Self.version else { throw CocoaError(.fileReadUnknown) }
            sets = file.sets
        } catch {
            var aside = directory.appendingPathComponent("channel-sets-unreadable.json"), number = 1
            while FileManager.default.fileExists(atPath: aside.path) {
                number += 1
                aside = directory.appendingPathComponent("channel-sets-unreadable-\(number).json")
            }
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                problem = "The saved channel sets could not be read. The file was kept as \(aside.lastPathComponent)."
            } catch {
                isLocked = true
                problem = "The saved channel sets could not be read, so new sets are not saved."
            }
        }
    }

    private var isLocked = false

    public subscript(id: UUID) -> ChannelSet? { sets.first { $0.id == id } }

    /// Saves the channels as a new set. A name already in use gets a number.
    @discardableResult
    public mutating func add(name: String, list: ChannelList, receivers: [ChannelSetReceiver]) throws -> ChannelSet {
        let set = ChannelSet(name: freeName(name, except: nil), list: list, receivers: receivers)
        try save(sets + [set])
        return set
    }

    /// Saves over a set's channels and receivers; its name stays.
    public mutating func replace(_ id: UUID, list: ChannelList, receivers: [ChannelSetReceiver]) throws {
        try change(id) {
            $0.list = list
            $0.receivers = receivers
        }
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        let free = freeName(name, except: id)
        try change(id) { $0.name = free }
    }

    public mutating func remove(_ id: UUID) throws {
        guard self[id] != nil else { return }
        try save(sets.filter { $0.id != id })
    }

    private mutating func change(_ id: UUID, _ change: (inout ChannelSet) -> Void) throws {
        guard let index = sets.firstIndex(where: { $0.id == id }) else { return }
        var changed = sets
        change(&changed[index])
        try save(changed)
    }

    /// "Field day", then "Field day 2" when that is taken.
    private func freeName(_ wanted: String, except id: UUID?) -> String {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Channel set" : trimmed
        let taken = Set(sets.filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    /// Writes first and keeps the change only when that worked, so the list
    /// shown and the file never differ.
    private mutating func save(_ new: [ChannelSet]) throws {
        guard !isLocked else { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(File(version: Self.version, sets: new))
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        sets = new
    }
}
