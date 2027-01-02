// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources

/// One source's recent samples and its recording: a sample ring per tuner,
/// fed from the source's block stream, and the recorder that writes one
/// tuner to disk. Blocks arrive on the intake thread; the screen and the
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
        /// Samples left out of the recording because the disk fell behind.
        public var recorderSkipped = 0
    }

    /// Most memory the raw IQ buffer may take per tuner, whatever the
    /// duration chosen.
    public static let maximumBufferBytes = 4 << 30

    /// The memory limit per tuner for a Mac with `physicalMemory` bytes:
    /// the buffers of two tuners together take at most about 35% of it, and
    /// never more than `maximumBufferBytes` each. A 48 GB Mac keeps the full
    /// 4 GB per tuner; an 8 GB Mac about 1.4 GB.
    public static func memoryLimitPerTuner(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        let share = Double(physicalMemory) * 0.35 / 2
        return max(64 << 20, min(maximumBufferBytes, Int(share)))
    }

    /// Below this many samples left to write, a recording started from the
    /// buffer catches up under the lock and goes live.
    static let catchUpLimit = 1 << 16

    /// How rings keep samples: each source in its own format (8-bit
    /// sources in int8, half the memory). A change applies from the next
    /// block, starting the rings again.
    public var storage: SampleStorage { lock.withLock { storageNow } }
    public let maximumBytesPerTuner: Int

    /// Guards the maps, counts and published recorder state below. Never
    /// held across a copy, an allocation or a disk write.
    private let lock = NSLock()
    /// Guards ring appends and the recorder. Taken before `lock`, never after.
    private let writeLock = NSLock()
    private var seconds: Double
    private var storageNow: SampleStorage
    private var rings: [Int: SampleRing] = [:]
    private var ringRates: [Int: Double] = [:]
    /// Rings of a new length, being filled while the old ones go on.
    private var resizes: [Int: SampleRing.Resize] = [:]
    private var recorder: RecordingQueue?
    /// Ended by a new rate or a private band, and still being written.
    private var closing: RecordingQueue?
    private var recorderProblem: String?
    private var recordedSeconds: Double = 0
    private var recorderSkipped = 0
    /// Recordings being started from the buffer or closed.
    private let unfinished = DispatchGroup()
    /// The recording being started, until it is live or over (under `writeLock`).
    private var starting: RecordingStart?
    /// For tests: runs each time a piece of the buffer is in the file.
    var bufferPieceWritten: (() -> Void)?
    private var expected: [Int: Int] = [:]
    private var dropped = 0
    private var lastBlock = ContinuousClock.now

    public init(rollingSeconds: Double, storage: SampleStorage = .int16,
                maximumBytesPerTuner: Int = SourceEngine.memoryLimitPerTuner()) {
        seconds = rollingSeconds
        storageNow = storage
        self.maximumBytesPerTuner = maximumBytesPerTuner
    }

    // MARK: Buffer settings

    /// Samples kept per tuner at a sample rate.
    public func capacity(sampleRate: Double) -> Int {
        let (length, format): (Double, SampleStorage) = lock.withLock { (seconds, storageNow) }
        let wanted = max(1, Int((length * sampleRate).rounded(.up)))
        return min(wanted, max(1, maximumBytesPerTuner / format.bytesPerSample))
    }

    /// Seconds actually kept at a sample rate, after the memory limit.
    public func bufferReach(sampleRate: Double) -> Double {
        sampleRate > 0 ? Double(capacity(sampleRate: sampleRate)) / sampleRate : 0
    }

    /// A new storage format, for a new source.
    public func setStorage(_ newStorage: SampleStorage) {
        lock.withLock { storageNow = newStorage }
    }

    /// A new buffer length. Rings keep as many of the newest samples as fit;
    /// a long one changes once its samples are copied, a moment later, and
    /// takes every block meanwhile.
    public func setRollingDuration(_ newSeconds: Double) {
        lock.withLock { seconds = newSeconds }
    }

    /// The ring of a tuner, if it has had samples.
    public func ring(channel: Int) -> SampleRing? {
        lock.withLock { rings[channel] }
    }

    // MARK: Writing (intake thread)

    /// Held while a block of a stream is taken, so none of an earlier
    /// stream comes in after `beginStream` returns. Taken before the others.
    private let streamLock = NSLock()
    private var currentStream = 0

    /// Starts taking a new stream, whose blocks carry the number returned.
    /// The task reading the stream before it may still hold a few blocks:
    /// their numbering is the old one, and among the new samples they would
    /// start the ring over or leave a gap in it.
    @discardableResult
    public func beginStream() -> Int {
        streamLock.withLock {
            currentStream += 1
            return currentStream
        }
    }

    /// Takes a block of stream `number`, unless another has begun since.
    public func ingest(_ block: IQBlock, stream number: Int) {
        streamLock.withLock {
            guard number == currentStream else { return }
            ingest(block)
        }
    }

    /// Takes a block from the source: into its tuner's ring, and to the
    /// recorder if it is recording that tuner.
    public func ingest(_ block: IQBlock) {
        let rate = block.sampleRate
        let wanted = capacity(sampleRate: rate)
        let (existing, sameRate, storage) = lock.withLock { () -> (SampleRing?, Bool, SampleStorage) in
            lastBlock = ContinuousClock.now
            if let next = expected[block.channel], block.startIndex > next, !block.startsStream { dropped += block.startIndex - next }
            expected[block.channel] = block.startIndex + block.count
            let ring = rings[block.channel]
            return (ring, ringRates[block.channel] == rate && ring?.storage == storageNow, storageNow)
        }
        let ring: SampleRing
        if let existing, sameRate {
            ring = fitted(existing, channel: block.channel, capacity: wanted)
        } else {
            // A new sample rate is a different capture and starts again.
            ring = SampleRing(storage: storage, capacity: wanted)
            lock.withLock {
                resizes.removeValue(forKey: block.channel)?.cancel()
                rings[block.channel] = ring
                ringRates[block.channel] = rate
            }
            existing.map(Self.letGoLater)
        }
        defer { announceSamples() }
        // The ring append and the recorder share their own lock, so a
        // recording from the buffer can catch up without missing a block,
        // and a slow disk never holds the lock the screen reads through.
        writeLock.withLock {
            ring.append(block)
            guard let recorder else { return }
            // Only handed over here: a disk that pauses (a hard disk
            // spinning up) must not hold up the stream.
            if block.channel == recorder.channel,
               let reason = rate != recorder.sampleRate ? Self.rateChanged : recorder.refusal(center: block.centerFrequency) {
                close(recorder, reason: reason)
                return
            }
            let problem = recorder.append(block)
            if problem != nil { self.recorder = nil }
            let seconds = recorder.duration, skipped = recorder.skipped
            lock.withLock {
                recordedSeconds = problem == nil ? seconds : 0
                recorderSkipped = skipped
                if let problem { recorderProblem = problem }
            }
        }
    }

    /// The ring to write to: one with room for `capacity` samples as soon as
    /// it has the old one's, and the old one until then. Copying a few
    /// seconds of samples takes longer than the next blocks take to come.
    private func fitted(_ ring: SampleRing, channel: Int, capacity: Int) -> SampleRing {
        var resize = lock.withLock { resizes[channel] }
        if let known = resize, known.old !== ring || known.new.capacity != capacity {
            known.cancel()
            resize = nil
            lock.withLock { resizes[channel] = nil }
        }
        if ring.capacity == capacity { return ring }
        let current: SampleRing.Resize
        if let resize { current = resize } else {
            current = SampleRing.Resize(ring, capacity: capacity)
            lock.withLock { resizes[channel] = current }
            if min(ring.indexRange.count, capacity) > Self.catchUpLimit {
                DispatchQueue.global(qos: .userInitiated).async { current.copy(until: Self.catchUpLimit) }
            } else {
                // So little that it is done before the next block.
                current.copy(until: Self.catchUpLimit)
            }
        }
        guard current.isReady else { return ring }
        let new = current.finish()
        lock.withLock {
            resizes[channel] = nil
            rings[channel] = new
        }
        Self.letGoLater(ring)
        return new
    }

    /// Giving back gigabytes takes the system a while, so the last hold on
    /// an old ring is not let go by the thread that takes the samples.
    private static func letGoLater(_ ring: SampleRing) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { withExtendedLifetime(ring) {} }
    }

    // MARK: Following (threads of their own)

    /// Counts blocks taken, for threads that follow the rings.
    private let arrivals = NSCondition()
    private var arrivalCount = 0

    /// How many blocks have been taken so far.
    var blocksTaken: Int { arrivals.withLock { arrivalCount } }

    private func announceSamples() {
        arrivals.withLock {
            arrivalCount += 1
            arrivals.broadcast()
        }
    }

    /// Blocks the calling thread until more blocks than `count` have been
    /// taken, or until `seconds` have passed. Only for a thread of its own,
    /// never the main thread or a Swift task.
    func waitForBlocks(after count: Int, seconds: Double) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        arrivals.withLock {
            while arrivalCount == count, arrivals.wait(until: deadline) {}
        }
    }

    // MARK: Reading (any thread)

    /// Sample indices buffered on a tuner (oldest to just past the newest).
    public func sampleRange(channel: Int) -> Range<Int>? {
        guard let range = ring(channel: channel)?.indexRange, !range.isEmpty else { return nil }
        return range
    }

    /// What a tuner is on now.
    public struct Tuning: Equatable, Sendable {
        /// Sample indices buffered, as in `sampleRange`.
        public var range: Range<Int>
        public var centerFrequency: Double
        public var sampleRate: Double
    }

    /// The tuning and rate of a tuner's newest sample, and the samples held.
    public func tuning(channel: Int) -> Tuning? {
        guard let ring = ring(channel: channel) else { return nil }
        let range = ring.indexRange
        guard !range.isEmpty, let segment = ring.segment(at: range.upperBound - 1), let center = segment.centerFrequency,
              segment.sampleRate > 0 else { return nil }
        return Tuning(range: range, centerFrequency: center, sampleRate: segment.sampleRate)
    }

    /// The time anchor that best ties a sample to clock time: the newest at
    /// or before it, or else the newest held on that tuner. Nil when the
    /// stream carries no clock time.
    public func timeAnchor(channel: Int, near index: Int) -> TimeAnchor? {
        guard let ring = ring(channel: channel) else { return nil }
        return ring.timeAnchor(atOrBefore: index) ?? ring.timeAnchor(atOrBefore: ring.indexRange.upperBound)
    }

    /// Samples `range` of a tuner, as far as they are still buffered and on
    /// the newest tuning. Nil when none of the range is held.
    public func slice(channel: Int, range: Range<Int>) -> RollingIQBuffer.Slice? {
        ring(channel: channel)?.slice(channel: channel, range: range)
    }

    // MARK: Recording

    /// A recording asked for and not yet live. A stop meanwhile notes here
    /// where the recording ends.
    public final class RecordingStart: @unchecked Sendable {
        fileprivate let channel: Int
        // Guarded by the engine's write lock.
        fileprivate var isOver = false
        /// What the recording ends with: the buffer at the stop.
        fileprivate var last: (ring: SampleRing, rate: Double, end: Int)?

        fileprivate init(channel: Int) { self.channel = channel }
    }

    /// Notes that a recording begins now, for a `startRecording` that runs
    /// on another thread a moment later: a stop before then counts for it
    /// too. Each call must be followed by that `startRecording`.
    public func announceRecording(channel: Int) -> RecordingStart {
        unfinished.enter()
        return writeLock.withLock {
            endStarting()
            let start = RecordingStart(channel: channel)
            starting = start
            return start
        }
    }

    /// Ends the recording being started, if any, with the newest sample.
    /// Under `writeLock`.
    private func endStarting() {
        guard let start = starting else { return }
        starting = nil
        start.isOver = true
        if let ring = ring(channel: start.channel), let rate = ringRate(channel: start.channel) {
            start.last = (ring, rate, ring.indexRange.upperBound)
        }
    }

    /// Starts recording a tuner. With `fromBufferSeconds`, the recording
    /// starts that far back in the buffer: what is buffered is written from
    /// a reader outside the lock, so the stream keeps flowing, and the
    /// recorder goes live once it has caught up. Stopped before that, it
    /// still writes everything up to the stop.
    /// - Parameter announced: from `announceRecording`, for the same tuner.
    public func startRecording(baseURL: URL, context: RecordingContext, channel: Int, fromBufferSeconds bufferSeconds: Double?,
                               now: Date = Date(), announced: RecordingStart? = nil) throws {
        let start = announced ?? announceRecording(channel: channel)
        defer {
            writeLock.withLock { if starting === start { starting = nil } }
            unfinished.leave()
        }
        // One that is over already leaves alone what was started since.
        let (isOver, last, previous) = writeLock.withLock { () -> (Bool, (ring: SampleRing, rate: Double, end: Int)?, RecordingQueue?) in
            if start.isOver { return (true, start.last, nil) }
            defer { recorder = nil; closing = nil }
            return (false, nil, recorder)
        }
        if !isOver { lock.withLock { recorderProblem = nil; recordedSeconds = 0; recorderSkipped = 0 } }
        try previous?.finish()
        guard let bufferSeconds, let ring = isOver ? last?.ring : ring(channel: channel),
              let rate = isOver ? last?.rate : ringRate(channel: channel), !ring.indexRange.isEmpty else {
            try install(IQRecorder(baseURL: baseURL, context: context, channel: channel), start: start)
            return
        }
        var held = ring.indexRange
        if let last { held = min(held.lowerBound, last.end) ..< last.end }
        let back = Self.recordable(ring, held: held, back: min(held.count, Int((bufferSeconds * rate).rounded())), policy: context.policy)
        var position = held.upperBound - back
        var context = context
        context.settings.sampleRate = rate
        if let frequency = ring.segment(at: position)?.centerFrequency { context.settings.centerFrequencyHz = frequency }
        // The first sample's time from the stream's own time anchor when
        // there is one (it counts dropped samples too), else from the clock.
        let startDate = (ring.timeAnchor(atOrBefore: position) ?? ring.timeAnchor(atOrBefore: ring.indexRange.upperBound))
            .map { Date(timeIntervalSince1970: $0.time(ofSample: position)) } ?? now.addingTimeInterval(-Double(back) / rate)
        let fresh = try IQRecorder(baseURL: baseURL, context: context, channel: channel, startDate: startDate)
        while true {
            let step = try writeLock.withLock { () -> CatchUp in
                if start.isOver {
                    // Stopped (or restarted) while the buffer was written.
                    guard let last = start.last, last.rate == rate, last.end > position else { return .over }
                    return .piece(last.ring, end: last.end, isLast: true)
                }
                // Asked for in here: a block goes into the newest ring under
                // the same lock, so none is missed when the ring is replaced.
                // The ring may have been replaced (a new rate or length):
                // carry on from whatever ring is current.
                if let current = self.ring(channel: channel), ringRate(channel: channel) == rate {
                    let end = current.indexRange.upperBound
                    if end - position >= Self.catchUpLimit { return .piece(current, end: end, isLast: false) }
                    // Little left: finish under the lock so nothing is missed.
                    try Self.write(current, channel: channel, from: position, to: end, into: fresh)
                }
                recorder = queue(fresh)
                starting = nil
                return .live
            }
            switch step {
            case .live:
                return
            case .over:
                _ = try fresh.finish()
                return
            case let .piece(ring, end, isLast):
                try Self.write(ring, channel: channel, from: position, to: end, into: fresh)
                position = end
                if isLast {
                    _ = try fresh.finish()
                    return
                }
            }
            bufferPieceWritten?()
            let written = fresh.duration
            writeLock.withLock {
                guard !start.isOver else { return }
                lock.withLock { recordedSeconds = written }
            }
        }
    }

    private enum CatchUp {
        /// The recorder takes the blocks from here on.
        case live
        /// Stopped, with nothing left to write.
        case over
        /// The buffer up to `end` is to be written, outside the lock.
        case piece(SampleRing, end: Int, isLast: Bool)
    }

    /// Puts a new recorder live, unless the recording was stopped meanwhile.
    private func install(_ fresh: IQRecorder, start: RecordingStart) throws {
        try writeLock.withLock {
            guard !start.isOver else {
                _ = try fresh.finish()
                return
            }
            recorder = queue(fresh)
            starting = nil
        }
    }

    /// Most seconds of a live recording waiting in memory for the disk.
    static let writeAheadSeconds = 10.0

    private func queue(_ recorder: IQRecorder) -> RecordingQueue {
        let wanted = Self.writeAheadSeconds * recorder.context.settings.sampleRate
        let most = maximumBytesPerTuner / 4 / RecordingQueue.bytesPerSample
        return RecordingQueue(recorder: recorder, limit: max(1 << 16, min(Int(wanted), most)))
    }

    /// Seconds of the recording still waiting for the disk. Stopping waits
    /// for them, so stop off the main thread when there are many.
    public func recordingBacklog() -> Double {
        writeLock.withLock { (recorder ?? closing).map { Double($0.waiting) / $0.sampleRate } ?? 0 }
    }

    /// Ends the recording. A recording still writing out the buffer (a
    /// `startRecording` running on another thread) finishes its file there.
    public func stopRecording() throws {
        try endRecording()()
    }

    /// Takes the recording off the stream at once and returns the rest of
    /// the work: writing what still waits for the disk and closing the file.
    /// Run it off the main thread when `recordingBacklog` is long.
    public func endRecording() -> @Sendable () throws -> Void {
        let (ending, closing) = writeLock.withLock { () -> (RecordingQueue?, RecordingQueue?) in
            defer { recorder = nil; self.closing = nil }
            endStarting()
            return (recorder, self.closing)
        }
        lock.withLock { recordedSeconds = 0; recorderSkipped = 0 }
        guard let ending else { return { closing?.waitUntilWritten() } }
        let unfinished = unfinished
        unfinished.enter()
        return {
            defer { unfinished.leave() }
            try ending.finish()
        }
    }

    /// Waits until ended recordings are written and closed, before the app
    /// quits. False when that took longer than `seconds`.
    @discardableResult
    public func waitForEndedRecordings(seconds: Double) -> Bool {
        unfinished.wait(timeout: .now() + seconds) == .success
    }

    public func settingsChanged(_ settings: [ReceiverSettings], antenna: AntennaProfile?) {
        writeLock.withLock {
            guard let recorder, settings.indices.contains(recorder.channel) else { return }
            let new = settings[recorder.channel]
            if let reason = new.sampleRate != recorder.sampleRate ? Self.rateChanged : recorder.refusal(center: new.centerFrequencyHz) {
                close(recorder, reason: reason)
            } else {
                recorder.settingsChanged(new, antenna: antenna)
            }
        }
    }

    private static let rateChanged = "Recording stopped: the sample rate changed."

    /// Ends a recording that can't go on, under `writeLock`. The reason is
    /// reported once the file is closed, so it can be opened or moved then.
    private func close(_ recorder: RecordingQueue, reason: String) {
        self.recorder = nil
        closing = recorder
        unfinished.enter()
        recorder.finishLater { [self] in
            writeLock.withLock {
                // Not if the user stopped it, or started another, meanwhile.
                if closing === recorder {
                    closing = nil
                    lock.withLock { recorderProblem = reason; recordedSeconds = 0 }
                }
            }
            unfinished.leave()
        }
    }

    // MARK: Health

    public func status() -> Status {
        lock.withLock { Status(dropped: dropped, recordedSeconds: recordedSeconds, recorderProblem: recorderProblem, recorderSkipped: recorderSkipped) }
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
        writeLock.withLock {
            _ = try? recorder?.finish()
            recorder = nil
            closing = nil
            endStarting()
        }
        lock.withLock {
            recordedSeconds = 0
            for resize in resizes.values { resize.cancel() }
            resizes.removeAll()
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
        // Where a looping recording starts over: a new piece there too.
        let seams = ring.tags(in: from ..< to).filter { $0.kind == .streamStart }
        var index = from
        while index < to {
            if let gap = gaps.first(where: { $0.contains(index) }) {
                index = min(gap.upperBound, to)
                continue
            }
            var stop = min(to, index + SampleRing.chunkLimit)
            if let next = segments.first(where: { $0.startIndex > index }) { stop = min(stop, next.startIndex) }
            if let gap = gaps.first(where: { $0.lowerBound > index }) { stop = min(stop, gap.lowerBound) }
            if let seam = seams.first(where: { $0.sampleIndex > index }) { stop = min(stop, seam.sampleIndex) }
            let (samples, got) = ring.floats(index ..< stop)
            // Overwritten before it could be written: the recording shows a
            // gap from here.
            guard !got.isEmpty else {
                index = max(stop, ring.indexRange.lowerBound)
                continue
            }
            let segment = segments.last { $0.startIndex <= got.lowerBound } ?? ring.segment(at: got.lowerBound)
            let block = IQBlock(samples: samples, sampleRate: segment?.sampleRate ?? 0, centerFrequency: segment?.centerFrequency,
                                startIndex: got.lowerBound, channel: channel,
                                tags: seams.filter { $0.sampleIndex == got.lowerBound })
            _ = try recorder.append(block)
            index = got.upperBound
        }
    }
}

extension SampleRing {
    /// Samples `range` for analysis, as far as they are still held and on
    /// the newest tuning. Nil when none of the range is held.
    public func slice(channel: Int, range: Range<Int>) -> RollingIQBuffer.Slice? {
        guard !range.isEmpty else { return nil }
        let held = indexRange
        let segments = segments(in: range)
        guard let newest = segments.last else { return nil }
        // After a retune, keep only the part since the last change.
        let retuned = segments.count > 1
        let lower = max(range.lowerBound, held.lowerBound, newest.startIndex)
        let upper = min(range.upperBound, held.upperBound)
        guard upper > lower else { return nil }
        let (samples, got) = floats(lower ..< upper)
        guard !got.isEmpty else { return nil }
        var missing = 0
        // A gap is tagged at the first sample after it, which can lie past
        // the end of the slice: look as far as the newest sample.
        for tag in tags(in: (got.lowerBound + 1) ..< max(got.upperBound, indexRange.upperBound) + 1) {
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
}
