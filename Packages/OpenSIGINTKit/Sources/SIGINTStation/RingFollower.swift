// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore

/// Follows one tuner's samples as they arrive, at its own pace. This is the
/// one place that knows what can happen to a stream: retunes, gaps, a file
/// that loops, a new sample rate, a changed buffer length, a restart, and a
/// follower that falls behind.
///
/// Each block it gives sits on one tuning with nothing missing inside. A
/// block that doesn't start where the last one ended follows a gap, as in
/// the receiver's own stream. How far this follower has read affects nobody
/// else. Not thread-safe: one per thread or task.
public final class RingFollower {
    /// What becomes of samples the receiver lost.
    public enum Gaps: Sendable {
        /// Passed over: the next block starts later than expected.
        case passedOver
        /// Read as silence, so that time runs on evenly.
        case silence
    }

    public let engine: SourceEngine
    public let tuner: Int
    /// Further behind than this, it skips ahead (seconds). With `.infinity`
    /// only the length of the buffer sets a limit.
    public let maximumLag: Double
    /// Where it skips to: this far behind the newest sample (seconds).
    public let resumeLag: Double
    public let gaps: Gaps
    /// The last block carried straight on from the one before it. False for
    /// the first block, and after a retune, a gap passed over, a seam, a
    /// restart or a skip: whoever keeps state between blocks starts afresh.
    public private(set) var continues = false
    /// Samples passed over so far because this follower was too slow.
    /// Samples the receiver itself lost are not counted here.
    public private(set) var skipped = 0

    private var place: SampleRing.Place?
    /// The start of a piece (`piece(of:)`) whose end has not arrived.
    private var partial: IQBlock?

    /// Starts at the newest sample, or `startLag` seconds before it, or at
    /// the sample number `start`: one still held, or one to come.
    public init(engine: SourceEngine, tuner: Int, maximumLag: Double, resumeLag: Double = 0.1, startLag: Double = 0,
                from start: Int? = nil, gaps: Gaps = .passedOver) {
        self.engine = engine
        self.tuner = tuner
        self.maximumLag = maximumLag
        self.resumeLag = min(resumeLag, maximumLag)
        self.gaps = gaps
        if let ring = engine.ring(channel: tuner), let newest = ring.newestPlace {
            let rate = ring.segment(at: newest.index - 1)?.sampleRate ?? 0
            place = start.map { SampleRing.Place(run: newest.run, index: $0) } ?? ring.place(back: Int(startLag * rate))
        }
    }

    /// The number of the next sample it wants; nil before there are any.
    public var nextIndex: Int? { place?.index }

    /// The next samples, at most `limit`; nil when there is nothing new.
    public func next(limit: Int = SampleRing.chunkLimit) -> IQBlock? {
        guard let first = stretch(limit: limit) else { return nil }
        place = first.next
        skipped += first.skipped
        continues = first.continues
        var block = first.block
        // More than is copied under one lock: what carries straight on is
        // joined to it, and the rest waits for the next call.
        while block.count < limit, block.count >= SampleRing.chunkLimit, let more = stretch(limit: limit - block.count), more.continues {
            place = more.next
            block.samples += more.block.samples
            block.tags += more.block.tags
        }
        return block
    }

    /// The next `size` samples in one piece, on one tuning and with none
    /// missing; nil until they have all arrived. Shorter stretches between
    /// gaps and retunes are passed over. For spectra, which need whole
    /// frames. Use this or `next`, not both on one follower.
    public func piece(of size: Int) -> IQBlock? {
        while let block = next(limit: size - (partial?.count ?? 0)) {
            if continues, partial != nil {
                partial?.samples += block.samples
                partial?.tags += block.tags
            } else {
                partial = block
            }
            if let whole = partial, whole.count >= size {
                partial = nil
                return whole
            }
        }
        return nil
    }

    private func stretch(limit: Int) -> SampleRing.Stretch? {
        guard let ring = engine.ring(channel: tuner), let newest = ring.newestPlace else { return nil }
        // No samples yet when this started: from the first one on.
        let from = place ?? SampleRing.Place(run: 0, index: 0)
        let rate = ring.segment(at: newest.index - 1)?.sampleRate ?? 0
        guard rate > 0 else { return nil }
        // Far more samples than any buffer holds.
        func samples(_ seconds: Double) -> Int { Int(min(seconds * rate, 1e15)) }
        return ring.stretch(from: from, limit: limit, maximumLag: samples(maximumLag), resumeLag: samples(resumeLag),
                            silentGaps: gaps == .silence, tuner: tuner)
    }
}
