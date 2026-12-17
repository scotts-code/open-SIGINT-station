// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTProfiles

/// The Sources list: every channel of the open receiver as a source, one in
/// the main waterfall, the others as lanes under it or in their own windows.
extension StationController {
    /// The Sources list's rows.
    public var sourceRows: [SourceRow] {
        guard receiver != nil else { return [] }
        return SourceList.rows(settings: channelSettings, displayed: displayedChannel, poppedOut: poppedOutSources)
    }

    /// Sources drawn as lanes under the main waterfall, in channel order.
    public var laneChannels: [Int] {
        guard showSourceLanes else { return [] }
        return channelSettings.indices.filter { $0 != displayedChannel && !poppedOutSources.contains($0) }
    }

    /// Shows a source in the main waterfall. A popped-out one comes back.
    public func showInMain(_ channel: Int) {
        guard channelSettings.indices.contains(channel) else { return }
        poppedOutSources.remove(channel)
        displayedChannel = channel
    }

    /// Whether a source can go into its own window: there has to be
    /// another source left for the main waterfall.
    public func canPopOut(_ channel: Int) -> Bool {
        channelSettings.count > 1 && channelSettings.indices.contains(channel) && !poppedOutSources.contains(channel)
    }

    /// Moves a source into its own window. The main waterfall switches to
    /// another source if it was showing this one.
    public func popOut(_ channel: Int) {
        guard canPopOut(channel) else { return }
        poppedOutSources.insert(channel)
        if channel == displayedChannel,
           let other = channelSettings.indices.first(where: { $0 != channel && !poppedOutSources.contains($0) })
            ?? channelSettings.indices.first(where: { $0 != channel }) {
            displayedChannel = other
        }
        // A channel popped out of the main waterfall has no lane yet.
        lanesBox.value = true
        log("\(sourceTitle(channel)) in its own window")
    }

    /// Puts a popped-out source back as a lane (its window closed).
    public func bringBack(_ channel: Int) {
        guard poppedOutSources.remove(channel) != nil else { return }
        lanesBox.value = showSourceLanes
        log("\(sourceTitle(channel)) back in the main window")
    }

    /// "Tuner 2", or "Receiver" with one channel.
    public func sourceTitle(_ channel: Int) -> String {
        channelSettings.count > 1 ? "Tuner \(channel + 1)" : "Receiver"
    }

    /// Takes the lane lines the processing task has left since the last drain.
    func drainLanes(from mailbox: LaneMailbox) {
        let rows = mailbox.take()
        // Lines from a stream that has since been stopped are not wanted.
        guard mailbox === laneMailbox else { return }
        receiveLaneRows(rows)
    }

    /// Adds lines to the lanes; lines for the main waterfall's own channel,
    /// or with lanes off and nothing popped out, are dropped.
    func receiveLaneRows(_ rows: [(channel: Int, row: WaterfallRow)]) {
        for (channel, row) in rows where channel != displayedChannel && channelSettings.indices.contains(channel) {
            guard showSourceLanes || poppedOutSources.contains(channel) else { continue }
            var lane = lanes[channel] ?? SourceLane(channel: channel)
            lane.append(row)
            lanes[channel] = lane
        }
    }

    /// Drops pop-outs for channels that no longer exist (back to one tuner).
    func prunePoppedOutSources() {
        poppedOutSources = poppedOutSources.filter { channelSettings.indices.contains($0) }
        lanes = lanes.filter { channelSettings.indices.contains($0.key) }
    }
}
#endif
