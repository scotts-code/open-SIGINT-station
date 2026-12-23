import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources

/// One source's recent samples and its recording: a sample ring per tuner,
/// fed from the source's block stream, and the recorder that writes one
/// tuner to disk. Blocks arrive on the processing thread; the screen and the
/// analyses read slices from any thread.
///
/// Every tuner's samples are kept, whichever one is on screen (the RSPduo's
/// second tuner too). Rings are allocated once per sample rate and keep
/// int16 (or the chosen storage) samples, so a long buffer costs no
/// allocation per block.
public final class SourceEngine: @unchecked Sendable {
    public struct Status: Sendable, Equatable {
        public var dropped: Int
        public var recordedSeconds: Double
        public var recorderProblem: String?
    }

    /// Most memory the raw IQ buffer may take per tuner, whatever the
    /// duration chosen.
    public static let maximumBufferBytes = 4 << 30

    /// Below this many samples left to write, a recording started from the
    /// buffer catches up under the lock and goes live.
    static let catchUpLimit = 1 << 16

    public let storage: SampleStorage
    public let maximumBytesPerTuner: Int

    private let lock = NSLock()
    private var seconds: Double
    private var rings: [Int: SampleRing] = [:]
    private var ringRates: [Int: Double] = [:]
    private var recorder: IQRecorder?
    private var recorderProblem: String?
    private var expected: [Int: Int] = [:]
    private var dropped = 0
    private var lastBlock = ContinuousClock.now

    public init(rollingSeconds: Double, storage: SampleStorage = .int16, maximumBytesPerTuner: Int = SourceEngine.maximumBufferBytes) {
        seconds = rollingSeconds
        self.storage = storage
        self.maximumBytesPerTuner = maximumBytesPerTuner
    }

    // MARK: Buffer settings

    /// Samples kept per tuner at a sample rate.
    public func capacity(sampleRate: Double) -> Int {
        let wanted = max(1, Int((lock.withLock { seconds } * sampleRate).rounded(.up)))
        return min(wanted, max(1, maximumBytesPerTuner / storage.bytesPerSample))
    }

    /// Seconds actually kept at a sample rate, after the memory limit.
    public func bufferReach(sampleRate: Double) -> Double {
        sampleRate > 0 ? Double(capacity(sampleRate: sampleRate)) / sampleRate : 0
    }

    /// A new buffer length; rings take it on their next block, keeping as
    /// many of the newest samples as fit.
    public func setRollingDuration(_ newSeconds: Double) {
        lock.withLock { seconds = newSeconds }
    }

    /// The ring of a tuner, if it has had samples.
    public func ring(channel: Int) -> SampleRing? {
        lock.withLock { rings[channel] }
    }

    // MARK: Writing (processing thread)

    /// Takes a block from the source: into its tuner's ring, and to the
    /// recorder if it is recording that tuner.
    public func ingest(_ block: IQBlock) {
        let rate = block.sampleRate
        let wanted = capacity(sampleRate: rate)
        lock.withLock {
            lastBlock = ContinuousClock.now
            if let next = expected[block.channel], block.startIndex > next { dropped += block.startIndex - next }
            expected[block.channel] = block.startIndex + block.count
            let ring: SampleRing
            if let existing = rings[block.channel], ringRates[block.channel] == rate {
                // A new length: keep what fits (a stored-format copy, no
                // conversion).
                ring = existing.capacity == wanted ? existing : existing.resized(capacity: wanted)
            } else {
                // A new sample rate is a different capture: start again.
                ring = SampleRing(storage: storage, capacity: wanted)
            }
            rings[block.channel] = ring
            ringRates[block.channel] = rate
            ring.append(block)
            guard let recorder else { return }
            do {
                if try recorder.append(block) == .needsNewFile {
                    try recorder.finish()
                    self.recorder = nil
                    recorderProblem = "Recording stopped: the sample rate changed."
                }
            } catch {
                self.recorder = nil
                recorderProblem = "Recording stopped: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Reading (any thread)

    /// Sample indices buffered on a tuner (oldest to just past the newest).
    public func sampleRange(channel: Int) -> Range<Int>? {
        guard let range = ring(channel: channel)?.indexRange, !range.isEmpty else { return nil }
        return range
    }

    /// Samples `range` of a tuner, as far as they are still buffered and on
    /// the newest tuning. Nil when none of the range is held.
    public func slice(channel: Int, range: Range<Int>) -> RollingIQBuffer.Slice? {
        guard let ring = ring(channel: channel), !range.isEmpty else { return nil }
        let held = ring.indexRange
        let segments = ring.segments(in: range)
        guard let newest = segments.last else { return nil }
        // After a retune, keep only the part since the last change.
        let retuned = segments.count > 1
        let lower = max(range.lowerBound, held.lowerBound, newest.startIndex)
        let upper = min(range.upperBound, held.upperBound)
        guard upper > lower else { return nil }
        let (samples, got) = ring.floats(lower ..< upper)
        guard !got.isEmpty else { return nil }
        var missing = 0
        for tag in ring.tags(in: got.lowerBound ..< got.upperBound + 1) {
            guard case .samplesDropped(let lost) = tag.kind else { continue }
            let gap = (tag.sampleIndex - lost) ..< tag.sampleIndex
            missing += max(0, min(gap.upperBound, got.upperBound) - max(gap.lowerBound, got.lowerBound))
        }
        // The writer may have moved on past the oldest samples asked for
        // while they were copied: those count as too old too.
        let oldest = got.lowerBound > lower ? got.lowerBound : held.lowerBound
        return RollingIQBuffer.Slice(samples: samples, sampleRate: newest.sampleRate, centerFrequency: newest.centerFrequency,
                                     startIndex: got.lowerBound, channel: channel, missingSamples: missing,
                                     tooOldSamples: max(0, min(oldest, range.upperBound) - range.lowerBound),
                                     retuned: retuned)
    }

    // MARK: Recording

    /// Starts recording a tuner. With `fromBufferSeconds`, the recording
    /// starts that far back in the buffer: what is buffered is written from
    /// a reader outside the lock, so the stream keeps flowing, and the
    /// recorder goes live once it has caught up.
    public func startRecording(baseURL: URL, context: RecordingContext, channel: Int, fromBufferSeconds bufferSeconds: Double?,
                               now: Date = Date()) throws {
        let previous = lock.withLock { () -> IQRecorder? in
            defer { recorder = nil; recorderProblem = nil }
            return recorder
        }
        try previous?.finish()
        guard let bufferSeconds, let ring = ring(channel: channel), let rate = ringRate(channel: channel),
              !ring.indexRange.isEmpty else {
            let fresh = try IQRecorder(baseURL: baseURL, context: context, channel: channel)
            lock.withLock { recorder = fresh }
            return
        }
        let held = ring.indexRange
        let back = Self.recordable(ring, held: held, back: min(held.count, Int((bufferSeconds * rate).rounded())), policy: context.policy)
        var position = held.upperBound - back
        var context = context
        context.settings.sampleRate = rate
        if let frequency = ring.segment(at: position)?.centerFrequency { context.settings.centerFrequencyHz = frequency }
        let fresh = try IQRecorder(baseURL: baseURL, context: context, channel: channel,
                                   startDate: now.addingTimeInterval(-Double(back) / rate))
        while true {
            let (done, target) = try lock.withLock { () -> (Bool, Int) in
                // The ring may have been replaced (a new rate or length):
                // carry on from whatever ring is current.
                guard let current = rings[channel], ringRates[channel] == rate else {
                    recorder = fresh
                    return (true, position)
                }
                let end = current.indexRange.upperBound
                if end - position < Self.catchUpLimit {
                    // Little left: finish under the lock so nothing is missed.
                    try Self.write(current, channel: channel, from: position, to: end, into: fresh)
                    recorder = fresh
                    return (true, end)
                }
                return (false, end)
            }
            if done { return }
            guard let current = self.ring(channel: channel) else { return }
            try Self.write(current, channel: channel, from: position, to: target, into: fresh)
            position = target
        }
    }

    public func stopRecording() throws {
        try lock.withLock {
            defer { recorder = nil }
            try recorder?.finish()
        }
    }

    public func settingsChanged(_ settings: [ReceiverSettings], antenna: AntennaProfile?) {
        lock.withLock {
            guard let recorder, settings.indices.contains(recorder.channel) else { return }
            do {
                if try !recorder.settingsChanged(settings[recorder.channel], antenna: .some(antenna)) {
                    try recorder.finish()
                    self.recorder = nil
                    recorderProblem = "Recording stopped: the sample rate changed."
                }
            } catch {
                self.recorder = nil
                recorderProblem = "Recording stopped: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Health

    public func status() -> Status {
        lock.withLock { Status(dropped: dropped, recordedSeconds: recorder?.duration ?? 0, recorderProblem: recorderProblem) }
    }

    /// Forgets dropped-sample counts, after a reconfiguration or restart.
    public func resetDropCount() {
        lock.withLock {
            expected.removeAll()
            dropped = 0
        }
    }

    /// Starts the stall clock afresh, as when a stream starts.
    public func markAlive() {
        lock.withLock { lastBlock = ContinuousClock.now }
    }

    public func secondsSinceLastBlock() -> Double {
        let elapsed = lock.withLock { ContinuousClock.now - lastBlock }
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
    }

    /// Ends any recording and forgets every buffered sample.
    public func reset() {
        lock.withLock {
            _ = try? recorder?.finish()
            recorder = nil
            rings.removeAll()
            ringRates.removeAll()
            expected.removeAll()
            dropped = 0
        }
    }

    // MARK: Private

    private func ringRate(channel: Int) -> Double? {
        lock.withLock { ringRates[channel] }
    }

    /// How far back a recording from the buffer may start: after the last
    /// stretch tuned to a private band. When the newest samples are in one,
    /// just the last sample, which the recorder refuses with the reason.
    private static func recordable(_ ring: SampleRing, held: Range<Int>, back: Int, policy: PrivacyPolicy) -> Int {
        var start = held.upperBound
        for segment in ring.segments(in: (held.upperBound - back) ..< held.upperBound).reversed() {
            do {
                try policy.requireRecordable(centerFrequency: segment.centerFrequency, sampleRate: segment.sampleRate)
            } catch {
                return max(1, held.upperBound - start)
            }
            start = segment.startIndex
        }
        return back
    }

    /// Writes `from ..< to` of a ring to a recorder, in blocks that each sit
    /// on one tuning. Samples the receiver dropped (zeros in the ring) are
    /// left out, so the recording notes the gap as it would live.
    private static func write(_ ring: SampleRing, channel: Int, from: Int, to: Int, into recorder: IQRecorder) throws {
        guard from < to else { return }
        let segments = ring.segments(in: from ..< to)
        let gaps: [Range<Int>] = ring.tags(in: from ..< to + 1).compactMap {
            guard case .samplesDropped(let lost) = $0.kind else { return nil }
            return ($0.sampleIndex - lost) ..< $0.sampleIndex
        }
        var index = from
        while index < to {
            if let gap = gaps.first(where: { $0.contains(index) }) {
                index = min(gap.upperBound, to)
                continue
            }
            var stop = min(to, index + SampleRing.chunkLimit)
            if let next = segments.first(where: { $0.startIndex > index }) { stop = min(stop, next.startIndex) }
            if let gap = gaps.first(where: { $0.lowerBound > index }) { stop = min(stop, gap.lowerBound) }
            let (samples, got) = ring.floats(index ..< stop)
            // Overwritten before it could be written: the recording shows a
            // gap from here.
            guard !got.isEmpty else {
                index = max(stop, ring.indexRange.lowerBound)
                continue
            }
            let segment = segments.last { $0.startIndex <= got.lowerBound } ?? ring.segment(at: got.lowerBound)
            let block = IQBlock(samples: samples, sampleRate: segment?.sampleRate ?? 0, centerFrequency: segment?.centerFrequency,
                                startIndex: got.lowerBound, channel: channel)
            _ = try recorder.append(block)
            index = got.upperBound
        }
    }
}
