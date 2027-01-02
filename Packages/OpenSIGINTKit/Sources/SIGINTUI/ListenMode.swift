// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTDecode
import SIGINTOperations

/// A digital mode picked in Listen like AM or NFM.
public enum DigitalMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case dstar, freedv

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .dstar: return "D-STAR"
        case .freedv: return "FreeDV"
        }
    }
    /// The demodulator that keeps the channel's level and place on screen.
    var carrier: DemodMode { self == .freedv ? .usb : .nfm }
    /// Listen plays nothing in this mode: heard as FM it is only a buzz.
    var isSilent: Bool { self == .dstar }
    /// The channel, Hz, that the Listen filter shows.
    var channelHz: Double { self == .freedv ? DemodMode.usb.defaultBandwidth : DecoderFrequencies.dstarChannelHz }
    /// For the button that picks it.
    var help: String {
        switch self {
        case .dstar:
            return "D-STAR radios: shows callsigns, messages and data. The voice is not played. Pick AM to WFM to go back to sound."
        case .freedv:
            return "FreeDV digital voice on the ham bands: plays the voice and shows the call sign (RADE V1 and V2, FreeDV 2.0 and later). "
                + "Click the signal, or tune to its dial frequency; the app finds the exact middle."
        }
    }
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

    /// Listen is on in FreeDV, so its voice is decoded.
    var playsFreeDV: Bool { enabled && digital == .freedv }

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
