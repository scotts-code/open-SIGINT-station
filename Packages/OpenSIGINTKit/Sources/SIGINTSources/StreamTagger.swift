// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles

/// Works out the stream tags for each block a driver delivers: stream start,
/// retunes, rate changes, other setting changes, input changes, overload,
/// reference lock, dropped samples, and a host-clock time anchor about once
/// a second (core engine refactor plan, contract 2).
///
/// A driver calls `noteSettings` when settings are applied, `noteOverload`
/// and `noteReferenceLock` when the hardware reports them, `reset` when a
/// new stream starts, and `tags(...)` for every block. Safe to call from the
/// driver's callback thread and from the thread applying settings.
public final class StreamTagger: @unchecked Sendable {
    private struct ChannelState {
        var started = false
        var expected = 0
        var frequency: Double?
        var rate = 0.0
        var nextAnchor = 0
        var pending: [StreamTag.Kind] = []
    }

    private let lock = NSLock()
    private var channels: [Int: ChannelState] = [:]
    private var settings: [ReceiverSettings] = []
    /// Seconds of samples between host-clock time anchors.
    public let anchorInterval: Double
    /// Buffering assumed between the hardware and the callback, in seconds.
    public let latency: Double

    public init(anchorInterval: Double = 1, latency: Double = 0.01) {
        self.anchorInterval = anchorInterval
        self.latency = latency
    }

    /// A new stream is starting (first start, after a stall, after a
    /// sleep): the next block on every channel gets a stream-start tag.
    public func reset() {
        lock.withLock {
            channels = [:]
        }
    }

    /// Settings were applied. Changes other than frequency and rate (which
    /// the blocks themselves show) are tagged on the next block of the
    /// channel they apply to.
    public func noteSettings(_ newSettings: [ReceiverSettings]) {
        lock.withLock {
            let old = settings
            settings = newSettings
            guard !old.isEmpty else { return }
            for (channel, new) in newSettings.enumerated() where channel < old.count {
                let before = old[channel]
                if before.inputName != new.inputName, let input = new.inputName {
                    channels[channel, default: ChannelState()].pending.append(.input(input))
                }
                if let change = Self.describeChange(from: before, to: new) {
                    channels[channel, default: ChannelState()].pending.append(.settingsChanged(change))
                }
            }
        }
    }

    public func noteOverload(channel: Int, _ overloaded: Bool) {
        lock.withLock { channels[channel, default: ChannelState()].pending.append(.overload(overloaded)) }
    }

    public func noteReferenceLock(channel: Int, _ locked: Bool) {
        lock.withLock { channels[channel, default: ChannelState()].pending.append(.referenceLock(locked)) }
    }

    /// The tags for a block about to be delivered, all at its first sample.
    public func tags(channel: Int, startIndex: Int, count: Int, centerFrequency: Double?, sampleRate: Double,
                     now: Date = Date()) -> [StreamTag] {
        lock.withLock {
            var state = channels[channel] ?? ChannelState()
            var kinds: [StreamTag.Kind] = []
            if !state.started {
                kinds.append(.streamStart)
                state.started = true
                state.nextAnchor = startIndex
            } else {
                if startIndex > state.expected { kinds.append(.samplesDropped(startIndex - state.expected)) }
                if startIndex < state.expected { kinds.append(.streamStart) }
                if centerFrequency != state.frequency, let frequency = centerFrequency {
                    kinds.append(.retune(centerFrequencyHz: frequency))
                }
                if sampleRate != state.rate { kinds.append(.sampleRate(sampleRate)) }
            }
            kinds.append(contentsOf: state.pending)
            state.pending = []
            state.frequency = centerFrequency
            state.rate = sampleRate
            state.expected = startIndex + count
            if count > 0, startIndex + count > state.nextAnchor || kinds.contains(.streamStart) {
                let anchor = TimeAnchor.hostClock(lastSampleIndex: startIndex + count - 1, sampleRate: sampleRate,
                                                  blockCount: count, latency: latency, now: now)
                kinds.append(.time(anchor))
                state.nextAnchor = startIndex + count + max(1, Int(anchorInterval * sampleRate))
            }
            channels[channel] = state
            return kinds.map { StreamTag(sampleIndex: startIndex, $0) }
        }
    }

    /// A short description of what changed between two settings, leaving out
    /// frequency, rate and input (tagged on their own); nil when nothing else
    /// changed.
    static func describeChange(from old: ReceiverSettings, to new: ReceiverSettings) -> String? {
        var parts: [String] = []
        if old.gain != new.gain {
            switch new.gain {
            case .agc: parts.append("gain AGC")
            case .fixed(let dB): parts.append("gain \(FrequencyFormatting.trimmedNumber(dB, digits: 3)) dB")
            }
        }
        if old.modeName != new.modeName, let mode = new.modeName { parts.append("mode \(mode)") }
        let oldOptions = old.driverOptions ?? [:]
        let newOptions = new.driverOptions ?? [:]
        for key in Set(oldOptions.keys).union(newOptions.keys).sorted() where oldOptions[key] != newOptions[key] {
            if let value = newOptions[key] {
                parts.append("\(key) \(FrequencyFormatting.trimmedNumber(value, digits: 6))")
            } else {
                parts.append("\(key) cleared")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
