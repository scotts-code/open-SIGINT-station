// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// Time and events on a sample stream (core engine refactor plan, contract 2).
//
// Every sample keeps its index on its tuner. A time anchor says what time a
// given index was, how well that is known and where the time came from; tags
// mark events at exact samples, like GNU Radio's stream tags (ideas only, no
// GNU Radio code). Direction finding, TDOA and fingerprinting need both.

/// Where a stream's times come from, worst to best.
public enum TimeSource: String, Codable, Sendable, Comparable, CaseIterable {
    /// The computer's clock when a block arrived: off by the host's
    /// buffering, typically milliseconds.
    case hostClock
    /// The computer's clock while it is synchronised by NTP.
    case ntp
    /// A GPS pulse-per-second edge seen in, or alongside, the samples.
    case gpsPPS
    /// Taken from a recording's metadata (SigMF `core:datetime`).
    case recording

    private var rank: Int {
        switch self {
        case .hostClock: return 0
        case .recording: return 1
        case .ntp: return 2
        case .gpsPPS: return 3
        }
    }

    public static func < (lhs: TimeSource, rhs: TimeSource) -> Bool { lhs.rank < rhs.rank }
}

/// Ties a sample index to a time: sample `sampleIndex` was at `time`
/// (seconds since 1970, UTC), within `uncertainty` seconds (k = 1).
public struct TimeAnchor: Codable, Sendable, Equatable {
    public var sampleIndex: Int
    public var time: Double
    public var sampleRate: Double
    public var uncertainty: Double
    public var source: TimeSource

    public init(sampleIndex: Int, time: Double, sampleRate: Double, uncertainty: Double, source: TimeSource) {
        self.sampleIndex = sampleIndex
        self.time = time
        self.sampleRate = sampleRate
        self.uncertainty = uncertainty
        self.source = source
    }

    /// An anchor from the host clock for a block that has just arrived: its
    /// last sample is taken to be "now", and the uncertainty covers the
    /// block's own length plus `latency` for buffering in the driver.
    public static func hostClock(lastSampleIndex: Int, sampleRate: Double, blockCount: Int,
                                 latency: Double = 0.01, now: Date = Date()) -> TimeAnchor {
        let blockSeconds = sampleRate > 0 ? Double(blockCount) / sampleRate : 0
        return TimeAnchor(sampleIndex: lastSampleIndex, time: now.timeIntervalSince1970, sampleRate: sampleRate,
                          uncertainty: blockSeconds + latency, source: .hostClock)
    }

    /// The time of another sample on the same stream, assuming the sample
    /// clock runs at exactly `sampleRate` (no clock error).
    public func time(ofSample index: Int) -> Double {
        guard sampleRate > 0 else { return time }
        return time + Double(index - sampleIndex) / sampleRate
    }

    /// When a sample of a played recording was recorded, by this anchor of
    /// its own. Each time round, the stream's samples count on past the
    /// recording's `length`.
    public func recordedTime(ofSample index: Int, length: Int?) -> Double {
        var position = index - sampleIndex
        if let length, length > 0 { position = (position % length + length) % length }
        return time(ofSample: sampleIndex + position)
    }

    /// The sample nearest a time.
    public func sampleIndex(at time: Double) -> Int {
        guard sampleRate > 0 else { return sampleIndex }
        return sampleIndex + Int(((time - self.time) * sampleRate).rounded())
    }

    public var date: Date { Date(timeIntervalSince1970: time) }
}

/// An event at an exact sample of one tuner's stream.
public struct StreamTag: Codable, Sendable, Equatable {
    /// Index of the first sample the event applies to.
    public var sampleIndex: Int
    public var kind: Kind

    public init(sampleIndex: Int, _ kind: Kind) {
        self.sampleIndex = sampleIndex
        self.kind = kind
    }

    public enum Kind: Codable, Sendable, Equatable {
        /// The first sample of a stream (or of a stream restarted after a
        /// stall, a sleep or a seek, or a recording's next time round,
        /// where the sample indices carry on). The signal does not join up
        /// with the sample before it.
        case streamStart
        /// The centre frequency changed; samples from here are at this one.
        case retune(centerFrequencyHz: Double)
        /// The sample rate changed.
        case sampleRate(Double)
        /// Any other receiver setting changed (gain, LNA state, filters,
        /// AGC, bias-T), described for the log.
        case settingsChanged(String)
        /// The receiver input or antenna in use changed.
        case input(String)
        /// The receiver reported overload starting (true) or ending (false).
        case overload(Bool)
        /// The external frequency reference locked (true) or was lost (false).
        case referenceLock(Bool)
        /// Samples were lost before this one.
        case samplesDropped(Int)
        /// A new time anchor applies from here.
        case time(TimeAnchor)
    }
}
