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
    public let engine: SourceEngine
    public let tuner: Int
    /// Further behind than this, it skips ahead (seconds).
    public let maximumLag: Double
    /// Where it skips to: this far behind the newest sample (seconds).
    public let resumeLag: Double
    /// Samples passed over so far because this follower was too slow.
    /// Samples the receiver itself lost are not counted here.
    public private(set) var skipped = 0

    private var place: SampleRing.Place?

    /// Starts at the newest sample.
    public init(engine: SourceEngine, tuner: Int, maximumLag: Double, resumeLag: Double = 0.1) {
        self.engine = engine
        self.tuner = tuner
        self.maximumLag = maximumLag
        self.resumeLag = min(resumeLag, maximumLag)
        place = engine.ring(channel: tuner)?.newestPlace
    }

    /// The next samples, at most `limit`; nil when there is nothing new.
    public func next(limit: Int = SampleRing.chunkLimit) -> IQBlock? {
        guard let ring = engine.ring(channel: tuner), let newest = ring.newestPlace else { return nil }
        // No samples yet when this started: from the first one on.
        let from = place ?? SampleRing.Place(run: 0, index: 0)
        let rate = ring.segment(at: newest.index - 1)?.sampleRate ?? 0
        guard rate > 0, let found = ring.stretch(from: from, limit: limit, maximumLag: Int(maximumLag * rate),
                                                 resumeLag: Int(resumeLag * rate), tuner: tuner) else { return nil }
        place = found.next
        skipped += found.skipped
        return found.block
    }
}
