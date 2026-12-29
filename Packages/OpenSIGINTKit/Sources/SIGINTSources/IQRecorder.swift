// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles

/// What a recording was made with, written into its SigMF metadata so a
/// later analysis knows the limits it was captured under (R-05, AN-05).
public struct RecordingContext: Sendable {
    public var receiver: ReceiverProfile
    public var settings: ReceiverSettings
    public var antenna: AntennaProfile?
    /// What sits between the antenna and the receiver.
    public var chain: SignalChain?
    /// The level calibration in force, if any. The frequency reference is
    /// the receiver profile's.
    public var levelCalibration: LevelCalibration?
    /// Serial numbers and antenna sites stay out unless the user asks.
    public var privacy: ProfileMetadata.PrivacyOptions
    /// The bands whose raw signal is never written to disk.
    public var policy: PrivacyPolicy = .usDefault

    public init(receiver: ReceiverProfile, settings: ReceiverSettings, antenna: AntennaProfile? = nil,
                chain: SignalChain? = nil, levelCalibration: LevelCalibration? = nil,
                privacy: ProfileMetadata.PrivacyOptions = .init()) {
        self.receiver = receiver
        self.settings = settings
        self.antenna = antenna
        self.chain = chain
        self.levelCalibration = levelCalibration
        self.privacy = privacy
    }
}

/// Records one channel of a receiver to a SigMF file (F-14).
///
/// Retunes and settings changes start new capture segments, and samples the
/// receiver dropped are noted in the segment that follows the gap
/// (`oss:dropped_samples`), so the recording never silently joins two
/// pieces of signal. A change of sample rate cannot be expressed in one
/// SigMF file: `append` then asks for a new file.
///
/// Every recording of raw signal goes through here, so this is where the
/// privacy policy is applied: a span that touches a blocked band is refused
/// with `PrivacyBlock` before a file is made, and a retune into one closes
/// the file, keeping what was recorded so far.
///
/// Not thread-safe: feed it from one task.
public final class IQRecorder {
    public enum AppendResult: Equatable, Sendable {
        case written
        /// The block belongs to another channel.
        case otherChannel
        /// The sample rate changed: finish this file and start another.
        case needsNewFile
    }

    public static let droppedSamplesKey = "oss:dropped_samples"
    public static let recorderName = "open-SIGINT-station"

    public let channel: Int
    public let baseURL: URL
    public private(set) var context: RecordingContext
    public private(set) var droppedSamples = 0
    public var samplesWritten: Int { writer.samplesWritten }
    public var duration: Double { Double(samplesWritten) / context.settings.sampleRate }

    private let writer: SigMFWriter
    private let startDate: Date
    private var firstIndex: Int?
    private var expectedIndex: Int?
    private var currentFrequency: Double?

    /// - Parameters:
    ///   - baseURL: path without extension; existing files are never overwritten.
    ///   - startDate: when the first sample was received. For a recording
    ///     that starts from the rolling buffer this is in the past.
    ///   - extraGlobal: further global metadata fields.
    public init(baseURL: URL, context: RecordingContext, channel: Int = 0, startDate: Date = Date(),
                description: String? = nil, extraGlobal: [String: JSONValue] = [:]) throws {
        try context.policy.requireRecordable(centerFrequency: context.settings.centerFrequencyHz, sampleRate: context.settings.sampleRate)
        let global = try ProfileMetadata.globalFields(receiver: context.receiver, settings: context.settings,
                                                      antenna: context.antenna, chain: context.chain,
                                                      levelCalibration: context.levelCalibration, privacy: context.privacy)
        writer = try SigMFWriter(baseURL: baseURL, sampleRate: context.settings.sampleRate,
                                 centerFrequency: context.settings.centerFrequencyHz, startDate: startDate,
                                 description: description, recorder: Self.recorderName,
                                 extraGlobal: global.merging(extraGlobal) { own, _ in own })
        self.baseURL = baseURL
        self.context = context
        self.channel = channel
        self.startDate = startDate
        currentFrequency = context.settings.centerFrequencyHz
    }

    @discardableResult
    public func append(_ block: IQBlock) throws -> AppendResult {
        guard block.channel == channel else { return .otherChannel }
        guard block.sampleRate == context.settings.sampleRate else { return .needsNewFile }
        try closeIfBlocked(block.centerFrequency)
        if firstIndex == nil { firstIndex = block.startIndex }

        var fields: [String: JSONValue] = [:]
        var newSegment = false
        if let expected = expectedIndex, block.startIndex != expected {
            if block.startIndex > expected {
                let gap = block.startIndex - expected
                droppedSamples += gap
                fields[Self.droppedSamplesKey] = .int(Int64(gap))
            }
            newSegment = true
        }
        // A recording played round again: the pieces don't join up.
        if expectedIndex != nil, block.startsStream { newSegment = true }
        if let frequency = block.centerFrequency, frequency != currentFrequency {
            currentFrequency = frequency
            newSegment = true
        }
        if newSegment {
            writer.addCapture(frequency: currentFrequency, date: date(ofSample: block.startIndex), fields: fields)
        }
        try writer.append(block.samples)
        expectedIndex = block.startIndex + block.count
        return .written
    }

    /// Notes new settings (gain, input, frequency) from the next sample on.
    /// Returns false if the sample rate changed, which needs a new file.
    @discardableResult
    public func settingsChanged(_ settings: ReceiverSettings, antenna: AntennaProfile?? = nil) throws -> Bool {
        guard settings.sampleRate == context.settings.sampleRate else { return false }
        try closeIfBlocked(settings.centerFrequencyHz)
        context.settings = settings
        var fields: [String: JSONValue] = [ProfileMetadata.receiverSettingsKey: try JSONValue(encoding: settings)]
        if let antenna {
            context.antenna = antenna
            if var profile = antenna {
                if !context.privacy.includeAntennaSite { profile.site = nil }
                fields[ProfileMetadata.antennaProfileKey] = try JSONValue(encoding: profile)
            }
        }
        currentFrequency = settings.centerFrequencyHz
        writer.addCapture(frequency: settings.centerFrequencyHz, date: expectedIndex.map { date(ofSample: $0) } ?? startDate,
                          fields: fields)
        return true
    }

    /// Closes the file and throws when a new center puts the recording in a
    /// blocked band. The center it already has was checked before.
    private func closeIfBlocked(_ frequency: Double?) throws {
        guard let frequency, frequency != currentFrequency else { return }
        do {
            try context.policy.requireRecordable(centerFrequency: frequency, sampleRate: context.settings.sampleRate)
        } catch {
            _ = try writer.finish()
            throw error
        }
    }

    /// Closes the files and returns the recording.
    @discardableResult
    public func finish() throws -> SigMFRecording {
        try writer.finish()
    }

    private func date(ofSample index: Int) -> Date {
        startDate.addingTimeInterval(Double(index - (firstIndex ?? index)) / context.settings.sampleRate)
    }
}

/// Keeps the last few seconds of every channel in memory, so a signal can
/// be saved after it was seen (F-14, "rolling buffer"), or a region of the
/// waterfall pulled back out for analysis.
public struct RollingIQBuffer: Sendable {
    /// How samples are held. 16-bit integers halve the memory and keep the
    /// 14-bit resolution of receivers like the RSPduo; values beyond full
    /// scale (magnitude 1) are clipped.
    public enum Storage: Sendable {
        case float32
        case int16

        /// Bytes per complex sample.
        public var bytesPerSample: Int { self == .int16 ? 4 : 8 }
    }

    /// Seconds to keep.
    public var duration: Double
    /// Memory limit per channel; at high sample rates it shortens the
    /// buffer.
    public var maximumBytesPerChannel: Int
    public let storage: Storage

    private struct Stored: Sendable {
        var startIndex: Int
        var count: Int
        var sampleRate: Double
        var centerFrequency: Double?
        var channel: Int
        var floats: [Float]
        var shorts: [Int16]
    }

    /// Blocks per channel. Entries before `heads[channel]` have aged out and
    /// are dropped in batches, so appending stays cheap with a long buffer.
    private var channelBlocks: [Int: [Stored]] = [:]
    private var heads: [Int: Int] = [:]
    private var counts: [Int: Int] = [:]

    /// The blocks still held on a channel, oldest first.
    private func held(_ channel: Int) -> ArraySlice<Stored>? {
        guard let all = channelBlocks[channel] else { return nil }
        return all[min(heads[channel] ?? 0, all.count)...]
    }

    public init(duration: Double = 30, maximumBytesPerChannel: Int = 512 << 20, storage: Storage = .float32) {
        self.duration = duration
        self.maximumBytesPerChannel = maximumBytesPerChannel
        self.storage = storage
    }

    /// Samples kept per channel at a sample rate.
    public func capacity(sampleRate: Double) -> Int {
        min(Int(duration * sampleRate), maximumBytesPerChannel / storage.bytesPerSample)
    }

    /// Seconds actually kept at a sample rate, after the memory limit.
    public func reach(sampleRate: Double) -> Double {
        sampleRate > 0 ? Double(capacity(sampleRate: sampleRate)) / sampleRate : 0
    }

    /// Memory for `seconds` of one channel.
    public static func estimatedBytes(seconds: Double, sampleRate: Double, storage: Storage = .int16) -> Int {
        Int(seconds * sampleRate) * storage.bytesPerSample
    }

    public mutating func append(_ block: IQBlock) {
        let channel = block.channel
        let stored = store(block)
        var count = counts[channel] ?? 0
        var head = heads[channel] ?? 0
        // A new sample rate or a restart makes the old samples a different
        // capture: start again.
        if let last = channelBlocks[channel]?.last, last.sampleRate != block.sampleRate || block.startIndex < last.startIndex {
            channelBlocks[channel] = []
            head = 0
            count = 0
        }
        // Mutated in place (no copy of the block list per append).
        channelBlocks[channel, default: []].append(stored)
        count += block.count
        let limit = capacity(sampleRate: block.sampleRate)
        let total = channelBlocks[channel]?.count ?? 0
        while head < total - 1, let oldest = channelBlocks[channel]?[head], count - oldest.count >= limit {
            count -= oldest.count
            // Free the samples now; the entry itself goes in the next batch.
            channelBlocks[channel]?[head].shorts = []
            channelBlocks[channel]?[head].floats = []
            head += 1
        }
        if head >= 1_024 && head * 2 >= total {
            channelBlocks[channel]?.removeFirst(head)
            head = 0
        }
        heads[channel] = head
        counts[channel] = count
    }

    private func store(_ block: IQBlock) -> Stored {
        switch storage {
        case .float32:
            return Stored(startIndex: block.startIndex, count: block.count, sampleRate: block.sampleRate,
                          centerFrequency: block.centerFrequency, channel: block.channel, floats: block.samples, shorts: [])
        case .int16:
            var shorts = [Int16](repeating: 0, count: block.samples.count)
            block.samples.withUnsafeBufferPointer { input in
                shorts.withUnsafeMutableBufferPointer { output in
                    for i in 0 ..< input.count {
                        let v = (input[i] * 32_767).rounded()
                        output[i] = Int16(min(max(v, -32_767), 32_767))
                    }
                }
            }
            return Stored(startIndex: block.startIndex, count: block.count, sampleRate: block.sampleRate,
                          centerFrequency: block.centerFrequency, channel: block.channel, floats: [], shorts: shorts)
        }
    }

    private static func floats(_ stored: Stored, from: Int = 0, count: Int? = nil) -> [Float] {
        let n = count ?? stored.count - from
        if !stored.floats.isEmpty { return Array(stored.floats[(2 * from) ..< (2 * (from + n))]) }
        var out = [Float](repeating: 0, count: 2 * n)
        stored.shorts.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                for i in 0 ..< 2 * n { output[i] = Float(input[2 * from + i]) / 32_767 }
            }
        }
        return out
    }

    private static func block(_ stored: Stored) -> IQBlock {
        IQBlock(samples: floats(stored), sampleRate: stored.sampleRate, centerFrequency: stored.centerFrequency,
                startIndex: stored.startIndex, channel: stored.channel)
    }

    /// The buffered blocks of a channel, oldest first.
    public func blocks(channel: Int) -> [IQBlock] { (held(channel) ?? []).map(Self.block) }

    /// The buffered blocks of a channel that start at or after a sample index.
    public func blocks(channel: Int, from sampleIndex: Int) -> [IQBlock] {
        guard let stored = held(channel) else { return [] }
        var low = stored.startIndex, high = stored.endIndex
        while low < high {
            let mid = (low + high) / 2
            if stored[mid].startIndex < sampleIndex { low = mid + 1 } else { high = mid }
        }
        return stored[low...].map(Self.block)
    }

    /// Seconds of signal buffered on a channel.
    public func bufferedDuration(channel: Int) -> Double {
        guard let first = held(channel)?.first else { return 0 }
        return Double(counts[channel] ?? 0) / first.sampleRate
    }

    /// Sample indices buffered on a channel (oldest to just past the newest).
    public func sampleRange(channel: Int) -> Range<Int>? {
        guard let blocks = held(channel), let first = blocks.first, let last = blocks.last else { return nil }
        return first.startIndex ..< (last.startIndex + last.count)
    }

    /// A stretch of buffered signal, for analysis of a selected region.
    public struct Slice: Sendable {
        /// Interleaved IQ; samples the receiver dropped are zeros.
        public var samples: [Float]
        public var sampleRate: Double
        public var centerFrequency: Double?
        public var startIndex: Int
        public var channel: Int
        /// Samples inside the slice that were dropped and filled with zeros.
        public var missingSamples: Int
        /// Samples asked for that were older than the buffer (not included).
        public var tooOldSamples: Int
        /// The receiver was retuned inside the asked range: only the part on
        /// the newest tuning is included.
        public var retuned: Bool

        public var count: Int { samples.count / 2 }
        public var duration: Double { sampleRate > 0 ? Double(count) / sampleRate : 0 }

        public init(samples: [Float], sampleRate: Double, centerFrequency: Double?, startIndex: Int, channel: Int,
                    missingSamples: Int, tooOldSamples: Int, retuned: Bool) {
            self.samples = samples
            self.sampleRate = sampleRate
            self.centerFrequency = centerFrequency
            self.startIndex = startIndex
            self.channel = channel
            self.missingSamples = missingSamples
            self.tooOldSamples = tooOldSamples
            self.retuned = retuned
        }
    }

    /// Samples `range` of a channel, as far as they are still buffered.
    /// Returns nil when none of the range is held.
    public func slice(channel: Int, range: Range<Int>) -> Slice? {
        guard let stored = held(channel), !range.isEmpty else { return nil }
        // Blocks are in sample order: binary-search the first one that
        // reaches the range instead of walking a long buffer.
        var low = stored.startIndex, high = stored.endIndex
        while low < high {
            let mid = (low + high) / 2
            if stored[mid].startIndex + stored[mid].count <= range.lowerBound { low = mid + 1 } else { high = mid }
        }
        let overlapping = stored[low...].prefix { $0.startIndex < range.upperBound }.filter { $0.startIndex < range.upperBound && $0.startIndex + $0.count > range.lowerBound }
        guard let newest = overlapping.last else { return nil }
        // After a retune, keep only the blocks since the last change.
        var kept: [Stored] = []
        for block in overlapping.reversed() {
            if block.centerFrequency != newest.centerFrequency { break }
            kept.insert(block, at: 0)
        }
        let retuned = kept.count != overlapping.count
        guard let first = kept.first, let last = kept.last else { return nil }
        let start = max(range.lowerBound, first.startIndex)
        let end = min(range.upperBound, last.startIndex + last.count)
        guard end > start else { return nil }
        var samples = [Float](repeating: 0, count: 2 * (end - start))
        var filled = 0
        for block in kept {
            let from = max(start, block.startIndex)
            let to = min(end, block.startIndex + block.count)
            guard to > from else { continue }
            let piece = Self.floats(block, from: from - block.startIndex, count: to - from)
            let offset = 2 * (from - start)
            samples.replaceSubrange(offset ..< (offset + piece.count), with: piece)
            filled += to - from
        }
        let oldest = stored.first?.startIndex ?? start
        return Slice(samples: samples, sampleRate: first.sampleRate, centerFrequency: first.centerFrequency, startIndex: start,
                     channel: channel, missingSamples: (end - start) - filled,
                     tooOldSamples: max(0, min(oldest, range.upperBound) - range.lowerBound), retuned: retuned)
    }

    public mutating func removeAll() {
        channelBlocks.removeAll()
        heads.removeAll()
        counts.removeAll()
    }

    /// Writes the last `seconds` (default: everything) of a channel to a new
    /// recording and returns the recorder, still open, so recording can carry
    /// on live. `now` is when the newest buffered sample arrived.
    public func startRecording(baseURL: URL, context: RecordingContext, channel: Int = 0, seconds: Double? = nil,
                               now: Date = Date(), description: String? = nil) throws -> IQRecorder {
        var blocks = self.blocks(channel: channel)
        if let seconds, let rate = blocks.first?.sampleRate {
            var keep = 0
            var total = 0
            for block in blocks.reversed() {
                if Double(total) >= seconds * rate { break }
                total += block.count
                keep += 1
            }
            blocks = Array(blocks.suffix(keep))
        }
        let total = blocks.reduce(0) { $0 + $1.count }
        let rate = blocks.first?.sampleRate ?? context.settings.sampleRate
        var context = context
        if let first = blocks.first {
            context.settings.sampleRate = first.sampleRate
            if let frequency = first.centerFrequency { context.settings.centerFrequencyHz = frequency }
        }
        let recorder = try IQRecorder(baseURL: baseURL, context: context, channel: channel,
                                      startDate: now.addingTimeInterval(-Double(total) / rate), description: description)
        for block in blocks { try recorder.append(block) }
        return recorder
    }
}
