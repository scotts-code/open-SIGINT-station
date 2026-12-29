// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTProfiles

/// The Sources list: every channel of the open receiver as a source, the
/// selected one in the main waterfall with its settings below the list.
extension StationController {
    /// The Sources list's rows.
    public var sourceRows: [SourceRow] {
        guard receiver != nil else { return [] }
        return SourceList.rows(settings: channelSettings, displayed: displayedChannel)
    }

    /// Shows a source in the main waterfall.
    public func showInMain(_ channel: Int) {
        guard channelSettings.indices.contains(channel) else { return }
        displayedChannel = channel
    }

    /// "Tuner 2", or "Receiver" with one channel.
    public func sourceTitle(_ channel: Int) -> String {
        channelSettings.count > 1 ? "Tuner \(channel + 1)" : "Receiver"
    }
}
#endif
