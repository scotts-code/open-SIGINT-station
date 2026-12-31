// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Whether a channel can run, from what the tuners hear now.
public enum ChannelState: Equatable, Sendable {
    case running
    /// Its tuner hears another range. The channel keeps its frequency and
    /// starts again by itself when the range covers it.
    case waiting
    /// Its tuner is not running.
    case receiverStopped
    /// It touches a private band; the reason, for the user.
    case blocked(String)
}

/// What a channel plays on each side; 0 is silent.
public struct StereoGain: Equatable, Sendable {
    public var left: Float
    public var right: Float

    public static let silent = StereoGain(left: 0, right: 0)

    public init(left: Float, right: Float) {
        self.left = left
        self.right = right
    }

    public var isSilent: Bool { left == 0 && right == 0 }
}

/// The user's channels, in the order shown, and the one selected. A plain
/// value: the engine and the screen both work from it, and neither is needed
/// to change or test it.
public struct ChannelList: Equatable, Sendable {
    /// How far a priority channel lowers the others, dB.
    public static let priorityDropDB: Float = 15

    public private(set) var channels: [ListenChannel] = []
    /// Always one of `channels`, or nil when there are none.
    public private(set) var selectedID: ChannelID?
    /// Silences every channel and leaves each one's own mute as it is.
    /// Decoding goes on.
    public var allMuted = false
    /// The last number given out. Numbers are not reused until the list is
    /// empty, so "channel 3" never turns into another signal.
    private var lastNumber = 0

    public init() {}

    /// Channels from a file or a set. One listed twice is kept once, and a
    /// missing or repeated number gets the next free one.
    public init(channels: [ListenChannel], selectedID: ChannelID? = nil, allMuted: Bool = false) {
        var ids = Set<ChannelID>(), numbers = Set<Int>()
        lastNumber = max(channels.map(\.number).max() ?? 0, 0)
        for var channel in channels where ids.insert(channel.id).inserted {
            if channel.number < 1 || !numbers.insert(channel.number).inserted {
                lastNumber += 1
                channel.number = lastNumber
                numbers.insert(lastNumber)
            }
            self.channels.append(channel)
        }
        self.allMuted = allMuted
        self.selectedID = self.channels.contains { $0.id == selectedID } ? selectedID : self.channels.first?.id
    }

    public var isEmpty: Bool { channels.isEmpty }
    public var selected: ListenChannel? { selectedID.flatMap { self[$0] } }

    public subscript(id: ChannelID) -> ListenChannel? { channels.first { $0.id == id } }

    // MARK: Changes

    /// Adds a channel at the end, numbered and selected. Returns its ID.
    @discardableResult
    public mutating func add(_ channel: ListenChannel) -> ChannelID {
        var added = channel
        if self[added.id] != nil { added.id = .make() }
        lastNumber += 1
        added.number = lastNumber
        channels.append(added)
        selectedID = added.id
        return added.id
    }

    /// Removes a channel. If it was selected, the one after it is next, or
    /// the one before when it was the last.
    public mutating func remove(_ id: ChannelID) {
        guard let index = channels.firstIndex(where: { $0.id == id }) else { return }
        channels.remove(at: index)
        if selectedID == id {
            selectedID = channels.isEmpty ? nil : channels[min(index, channels.count - 1)].id
        }
        if channels.isEmpty { lastNumber = 0 }
    }

    public mutating func select(_ id: ChannelID) {
        if self[id] != nil { selectedID = id }
    }

    /// Changes one channel. Its ID and number stay.
    public mutating func update(_ id: ChannelID, _ change: (inout ListenChannel) -> Void) {
        guard let index = channels.firstIndex(where: { $0.id == id }) else { return }
        var changed = channels[index]
        change(&changed)
        changed.id = id
        changed.number = channels[index].number
        channels[index] = changed
    }

    // MARK: Range

    /// - Parameter heard: the clean range of every running tuner, Hz.
    public func state(of channel: ListenChannel, heard: [TunerRef: ClosedRange<Double>], policy: PrivacyPolicy = .usDefault) -> ChannelState {
        if let block = channel.demod.privacyBlock(policy) { return .blocked(block.errorDescription ?? "Private band.") }
        if let band = channel.decodedHz {
            let reasons = policy.bandReasons(band.lowerBound, band.upperBound)
            if !reasons.isEmpty { return .blocked("Decoding is off in private bands: it " + reasons.joined(separator: "; ") + ".") }
        }
        guard let range = heard[channel.tuner] else { return .receiverStopped }
        return channel.isCovered(by: range, at: channel.frequencyHz) ? .running : .waiting
    }

    /// The channels that wait on a running tuner, for the "out of range" banner.
    public func waiting(on tuner: TunerRef, heard: [TunerRef: ClosedRange<Double>], policy: PrivacyPolicy = .usDefault) -> [ListenChannel] {
        channels.filter { $0.tuner == tuner && state(of: $0, heard: heard, policy: policy) == .waiting }
    }

    public enum MoveResult: Equatable, Sendable {
        case moved
        /// Another running tuner hears the frequency, so the channel is on it now.
        case movedToTuner(TunerRef)
        /// No running tuner hears it; the channel stays where it was.
        case notHeard
    }

    /// Moves a channel to a frequency some running tuner hears: its own if
    /// it can, else the one where the frequency lies closest to the middle.
    /// Never retunes a receiver.
    public mutating func move(_ id: ChannelID, toHz frequency: Double, heard: [TunerRef: ClosedRange<Double>]) -> MoveResult {
        guard let channel = self[id], frequency.isFinite, frequency > 0 else { return .notHeard }
        if let own = heard[channel.tuner], channel.isCovered(by: own, at: frequency) {
            update(id) { $0.frequencyHz = frequency }
            return .moved
        }
        func distance(_ range: ClosedRange<Double>) -> Double { abs((range.lowerBound + range.upperBound) / 2 - frequency) }
        let others = heard.filter { channel.isCovered(by: $0.value, at: frequency) }
        // Equally near ones in a fixed order, so the same tuner wins every time.
        guard let best = others.min(by: { (distance($0.value), $0.key.description) < (distance($1.value), $1.key.description) })?.key
        else { return .notHeard }
        update(id) {
            $0.frequencyHz = frequency
            $0.tuner = best
        }
        return .movedToTuner(best)
    }

    // MARK: Sound

    /// What each channel plays now.
    /// - Parameters:
    ///   - running: the channels that run (`state` is `.running`). A solo
    ///     that is waiting does not silence the others.
    ///   - active: the channels carrying a signal (squelch open, or a voice
    ///     decoder reporting a call), for priority.
    public func gains(running: Set<ChannelID>, active: Set<ChannelID> = []) -> [ChannelID: StereoGain] {
        let solo = channels.contains { $0.isSoloed && running.contains($0.id) }
        func isAudible(_ c: ListenChannel) -> Bool {
            running.contains(c.id) && !allMuted && !c.isMuted && c.volume > 0 && (!solo || c.isSoloed)
        }
        let priority = channels.contains { $0.hasPriority && active.contains($0.id) && isAudible($0) }
        let lowered = Float(pow(10, Double(-Self.priorityDropDB) / 20))
        return Dictionary(uniqueKeysWithValues: channels.map { c in
            guard isAudible(c) else { return (c.id, .silent) }
            let gain = c.sliderGain * (priority && !c.hasPriority ? lowered : 1)
            return (c.id, StereoGain(left: gain * min(1, 1 - c.balance), right: gain * min(1, 1 + c.balance)))
        })
    }
}

extension ChannelList: Codable {
    enum CodingKeys: String, CodingKey { case channels, selected, allMuted, lastNumber }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(channels: try c.decode([ListenChannel].self, forKey: .channels),
                  selectedID: try c.decodeIfPresent(ChannelID.self, forKey: .selected),
                  allMuted: try c.decodeIfPresent(Bool.self, forKey: .allMuted) ?? false)
        if !channels.isEmpty { lastNumber = max(lastNumber, try c.decodeIfPresent(Int.self, forKey: .lastNumber) ?? 0) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(channels, forKey: .channels)
        try c.encodeIfPresent(selectedID, forKey: .selected)
        try c.encode(allMuted, forKey: .allMuted)
        try c.encode(lastNumber, forKey: .lastNumber)
    }
}
