// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTDecode

/// A digital mode picked in Listen like AM or NFM. The app reads its text;
/// it does not turn its voice into sound.
public enum DigitalMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case dstar

    public var id: String { rawValue }
    public var name: String { "D-STAR" }
    /// The demodulator that keeps the channel's level and place on screen.
    var carrier: DemodMode { .nfm }
    /// Listen plays nothing in this mode: heard as FM it is only a buzz.
    var isSilent: Bool { self == .dstar }
    /// The channel the decoder reads, Hz. The Listen filter shows it.
    var channelHz: Double { DecoderFrequencies.dstarChannelHz }
}

/// Everything the Mode control offers.
public enum ListenMode: Hashable, Identifiable, Sendable {
    case analog(DemodMode)
    case digital(DigitalMode)

    public static let allCases = DemodMode.allCases.map(ListenMode.analog) + DigitalMode.allCases.map(ListenMode.digital)

    public var id: String {
        switch self {
        case let .analog(mode): return mode.rawValue
        case let .digital(mode): return mode.rawValue
        }
    }

    public var name: String {
        switch self {
        case let .analog(mode): return mode.name
        case let .digital(mode): return mode.name
        }
    }

    /// From a saved `id`; nil for a mode this version does not know.
    public init?(id: String) {
        if let mode = DemodMode(rawValue: id) { self = .analog(mode) }
        else if let mode = DigitalMode(rawValue: id) { self = .digital(mode) }
        else { return nil }
    }
}

extension AudioSettings {
    /// The mode picked in Listen.
    public var mode: ListenMode { digital.map(ListenMode.digital) ?? .analog(demod.mode) }

    /// Listen is on in D-STAR, so its text is decoded.
    var readsDStar: Bool { enabled && digital == .dstar }

    /// Changes the mode. An analog mode gets back the filter width last
    /// used with it; a digital one has a fixed width.
    mutating func setMode(_ new: ListenMode) {
        guard new != mode else { return }
        if digital == nil { bandwidths[demod.mode] = demod.bandwidth }
        switch new {
        case let .analog(mode):
            digital = nil
            demod.mode = mode
            demod.bandwidth = bandwidths[mode] ?? mode.defaultBandwidth
        case let .digital(mode):
            digital = mode
            demod.mode = mode.carrier
            demod.bandwidth = mode.channelHz
        }
    }
}
