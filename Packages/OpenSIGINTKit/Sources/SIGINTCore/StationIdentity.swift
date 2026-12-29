// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// Names for the things the station engine works with: a source (one device
// or recording), one tuner of it, and a channel (a tuned slice of a tuner's
// capture). Recordings, log entries, markers, analyses, scans and alerts
// store these instead of "the displayed channel", so several sources can run
// at once. See the core engine refactor plan, contract 1.

/// A source of samples: one receiver (with all of its tuners), one recording
/// or one network stream. Stable for as long as the source is known to the
/// station, and local to this Mac: it never holds a receiver serial, so it
/// can be written into exported files.
public struct SourceID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// A new, unique identifier.
    public static func make() -> SourceID {
        SourceID(UUID().uuidString.lowercased())
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One tuner of a source: the RSPduo has tuners 0 and 1, most receivers and
/// every recording have only tuner 0. The same number as `IQBlock.channel`.
public struct TunerRef: Hashable, Codable, Sendable, CustomStringConvertible {
    public var source: SourceID
    public var tuner: Int

    public init(source: SourceID, tuner: Int = 0) {
        self.source = source
        self.tuner = tuner
    }

    public var description: String { "\(source.rawValue)/\(tuner)" }
}

/// A channel: a tuned slice of one tuner's capture, with its own centre,
/// bandwidth and output rate. Listening, Listen Zoom, decoders and
/// multi-span child waterfalls each use one.
public struct ChannelID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public static func make() -> ChannelID {
        ChannelID(UUID().uuidString.lowercased())
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What a channel is: where it sits in its tuner's capture and what rate it
/// is delivered at.
public struct ChannelSpec: Hashable, Codable, Sendable {
    public var tuner: TunerRef
    /// Radio frequency at the channel's centre, in hertz.
    public var centerFrequencyHz: Double
    /// Width kept around the centre, in hertz.
    public var bandwidthHz: Double
    /// Complex samples per second the channel is delivered at.
    public var outputRate: Double

    public init(tuner: TunerRef, centerFrequencyHz: Double, bandwidthHz: Double, outputRate: Double) {
        self.tuner = tuner
        self.centerFrequencyHz = centerFrequencyHz
        self.bandwidthHz = bandwidthHz
        self.outputRate = outputRate
    }
}
