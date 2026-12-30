// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles

/// One row of the sidebar's Sources list.
public struct SourceRow: Identifiable, Equatable, Sendable {
    public var channel: Int
    /// "Tuner 1" on a receiver with several, "Receiver" otherwise.
    public var title: String
    /// Where it is tuned: "14.074 MHz", shown beside the title.
    public var frequency: String
    /// "2.000 MS/s · Hi-Z".
    public var detail: String
    public var isShownInMain: Bool

    public var id: Int { channel }
}

public enum SourceList {
    /// The rows for an open receiver's channels.
    public static func rows(settings: [ReceiverSettings], displayed: Int) -> [SourceRow] {
        settings.indices.map { channel in
            let s = settings[channel]
            var detail = [FrequencyFormatting.sampleRate(s.sampleRate)]
            if let input = s.inputName {
                detail.append(InputChoices.prettyTitle(InputChoices.splitTuner(input).rest))
            }
            return SourceRow(channel: channel,
                             title: settings.count > 1 ? "Tuner \(channel + 1)" : "Receiver",
                             frequency: FrequencyFormatting.compact(hertz: s.centerFrequencyHz),
                             detail: detail.joined(separator: " · "),
                             isShownInMain: channel == displayed)
        }
    }

    /// The device line above the rows: "SDRplay RSPduo · Dual tuner".
    public static func deviceTitle(profile: ReceiverProfile, channels: Int) -> String {
        guard profile.operatingModes.count > 1 else { return profile.name }
        return profile.name + (channels > 1 ? " · Dual tuner" : " · Single tuner")
    }
}
