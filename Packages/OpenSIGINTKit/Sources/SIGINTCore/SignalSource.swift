// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What kind of thing produces the samples.
public enum SignalSourceKind: String, Sendable, Codable {
    case file
    case receiver
    case network
}

/// A description of a signal source that the rest of the app can show and
/// reason about.
public struct SignalSourceInfo: Sendable, Equatable {
    public var name: String
    public var kind: SignalSourceKind
    public var sampleRate: Double
    public var centerFrequency: Double?

    public init(name: String, kind: SignalSourceKind, sampleRate: Double, centerFrequency: Double?) {
        self.name = name
        self.kind = kind
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
    }
}

/// Anything that delivers IQ samples: a recorded file, a USB receiver or a
/// networked receiver.
///
/// This is the Phase 0 shape of the protocol. Phase 1 adds receiver
/// capability profiles (R-01, R-05) and tuning control.
public protocol SignalSource: AnyObject {
    var info: SignalSourceInfo { get }

    /// Starts delivering samples. A source supports one consumer at a time;
    /// calling this again ends the previous stream.
    func makeBlockStream() -> AsyncStream<IQBlock>

    /// The same, into an outlet instead of a stream: how the station takes
    /// samples, on a thread of its own. `outlet` is finished when the
    /// source stops or fails.
    func deliver(to outlet: any BlockOutlet)

    /// Stops delivering samples and finishes the stream.
    func stop()
}
