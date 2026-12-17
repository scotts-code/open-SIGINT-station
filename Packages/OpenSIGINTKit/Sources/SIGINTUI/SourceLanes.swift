// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTProfiles

/// A small live waterfall for a source the main waterfall isn't showing,
/// such as the RSPduo's other tuner: drawn as a lane under the main
/// waterfall, or in the source's own window once popped out.
public struct SourceLane: Equatable, Sendable {
    public var channel: Int
    /// Spectrum lines in dBFS, newest first, at most `SourceLanes.lineLimit`.
    public var lines: [[Float]] = []
    public var centerFrequency: Double?
    public var sampleRate: Double = 0
    /// Its own colour scale, eased towards each line's fitted range: each
    /// tuner has its own antenna and gain, so one scale doesn't fit both.
    public var scale = DisplayScale.default

    public init(channel: Int) {
        self.channel = channel
    }

    /// Adds a line, newest first. A retune or rate change clears the old
    /// lines, which are on another axis; the first line sets the scale.
    public mutating func append(_ row: WaterfallRow) {
        if row.centerFrequency != centerFrequency || row.sampleRate != sampleRate {
            centerFrequency = row.centerFrequency
            sampleRate = row.sampleRate
            lines.removeAll()
        }
        if let fitted = DisplayScale.fitted(to: row.powerDB) {
            scale = lines.isEmpty ? fitted : scale.easing(towards: fitted, fraction: 0.05)
        }
        lines.insert(row.powerDB, at: 0)
        if lines.count > SourceLanes.lineLimit { lines.removeLast(lines.count - SourceLanes.lineLimit) }
    }
}

public enum SourceLanes {
    /// Lines kept for each lane: 10 s at the lane rate.
    public static let lineLimit = 150
    /// Lanes use a small FFT and a slow line rate, so a lane costs little
    /// next to the main waterfall.
    public static let fftSize = 1_024
    public static let linesPerSecond = 15.0
}

/// Lines from the processing task for the lanes, with their channel, on
/// their way to the main actor. Like `RowMailbox`, posting never waits.
final class LaneMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [(channel: Int, row: WaterfallRow)] = []
    private var drainScheduled = false
    static let capacity = 64

    /// Returns true when the caller should schedule a drain.
    func post(channel: Int, row: WaterfallRow) -> Bool {
        lock.withLock {
            rows.append((channel, row))
            if rows.count > Self.capacity { rows.removeFirst(rows.count - Self.capacity) }
            if drainScheduled { return false }
            drainScheduled = true
            return true
        }
    }

    func take() -> [(channel: Int, row: WaterfallRow)] {
        lock.withLock {
            drainScheduled = false
            defer { rows.removeAll(keepingCapacity: true) }
            return rows
        }
    }
}

/// Spectrum lines for the lanes, one analyzer per channel. Runs on the
/// processing task, for blocks of channels the main waterfall isn't showing.
final class LaneAnalyzers {
    private var analyzers: [Int: SpectrumAnalyzer] = [:]
    private var axes: [Int: (Double?, Double)] = [:]
    private var nextIndex: [Int: Int] = [:]

    /// Feeds a block; returns a line when one is complete.
    func process(_ block: IQBlock, window: SpectrumWindow) -> WaterfallRow? {
        let channel = block.channel
        guard let analyzer = analyzers[channel] ?? SpectrumAnalyzer(size: SourceLanes.fftSize, window: window) else { return nil }
        analyzers[channel] = analyzer
        if let axis = axes[channel], axis.0 == block.centerFrequency, axis.1 == block.sampleRate {
            if let expected = nextIndex[channel], block.startIndex != expected { analyzer.discardPartialFrame() }
        } else {
            axes[channel] = (block.centerFrequency, block.sampleRate)
            analyzer.reset()
        }
        nextIndex[channel] = block.startIndex + block.count
        let framing = SpectrumAnalyzer.framing(samplesPerLine: block.sampleRate / SourceLanes.linesPerSecond, size: analyzer.size)
        analyzer.hop = framing.hop
        analyzer.accumulate(block.samples, limit: framing.frames)
        guard analyzer.framesWaiting >= framing.frames, let line = analyzer.takeLine() else { return nil }
        let row = WaterfallRow(powerDB: line, centerFrequency: block.centerFrequency, sampleRate: block.sampleRate,
                               sampleIndex: block.startIndex + block.count - analyzer.pendingSamples)
        analyzer.accumulate([], limit: framing.frames)
        return row
    }

    /// Forgets a channel, for example once the main waterfall shows it.
    func reset(channel: Int) {
        analyzers[channel] = nil
        axes[channel] = nil
        nextIndex[channel] = nil
    }
}

/// One row of the sidebar's Sources list.
public struct SourceRow: Identifiable, Equatable, Sendable {
    public var channel: Int
    /// "Tuner 1" on a receiver with several, "Receiver" otherwise.
    public var title: String
    /// "14.074 MHz · 2.000 MS/s · Hi-Z".
    public var detail: String
    public var isShownInMain: Bool
    public var isPoppedOut: Bool

    public var id: Int { channel }
}

public enum SourceList {
    /// The rows for an open receiver's channels.
    public static func rows(settings: [ReceiverSettings], displayed: Int, poppedOut: Set<Int>) -> [SourceRow] {
        settings.indices.map { channel in
            let s = settings[channel]
            var detail = [FrequencyFormatting.compact(hertz: s.centerFrequencyHz), FrequencyFormatting.sampleRate(s.sampleRate)]
            if let input = s.inputName {
                detail.append(InputChoices.prettyTitle(InputChoices.splitTuner(input).rest))
            }
            return SourceRow(channel: channel,
                             title: settings.count > 1 ? "Tuner \(channel + 1)" : "Receiver",
                             detail: detail.joined(separator: " · "),
                             isShownInMain: channel == displayed,
                             isPoppedOut: poppedOut.contains(channel))
        }
    }

    /// The device line above the rows: "SDRplay RSPduo · Dual tuner".
    public static func deviceTitle(profile: ReceiverProfile, channels: Int) -> String {
        guard profile.operatingModes.count > 1 else { return profile.name }
        return profile.name + (channels > 1 ? " · Dual tuner" : " · Single tuner")
    }
}
