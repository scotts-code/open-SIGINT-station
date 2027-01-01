// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// How a sample ring holds samples. Each device is stored in its own
/// format, so an 8-bit HackRF takes half the memory of 16-bit storage.
public enum SampleStorage: String, Codable, Sendable, CaseIterable {
    /// Signed 8-bit I and Q (HackRF, RTL-SDR). Code 128 is magnitude 1, as
    /// the drivers scale it, so their samples come back exactly.
    case int8
    /// Signed 16-bit I and Q (RSPduo, most SDRs). Code 32768 is magnitude
    /// 1, as the drivers scale it, so their samples come back exactly.
    case int16
    /// 32-bit float I and Q (recordings, sources that deliver floats).
    case float32

    /// Bytes per complex sample.
    public var bytesPerSample: Int {
        switch self {
        case .int8: return 2
        case .int16: return 4
        case .float32: return 8
        }
    }

    /// The format that keeps a receiver's resolution: 8 bits or fewer fit
    /// in int8, up to 16 bits in int16, anything else in float.
    public static func fitting(adcBits: Int?) -> SampleStorage {
        guard let bits = adcBits, bits > 0 else { return .float32 }
        if bits <= 8 { return .int8 }
        if bits <= 16 { return .int16 }
        return .float32
    }
}

extension SampleStorage {
    /// The format that keeps a recording's samples as they are stored:
    /// 8-bit files in int8, 16-bit in int16, anything else in float.
    public static func fitting(datatype: SigMFDatatype) -> SampleStorage {
        switch datatype.component {
        case .i8, .u8: return .int8
        case .i16, .u16: return .int16
        case .f32, .f64, .i32, .u32: return .float32
        }
    }
}

/// One tuner's recent samples, written by one thread and read by many
/// (core engine refactor plan, contract 3).
///
/// The ring is allocated once and indexed by the stream's own sample index,
/// so a reader asks for samples by index and every reader keeps its own
/// place. Writing and reading share one short lock: a reader copies at most
/// `SampleRing.chunkLimit` samples while holding it, so the driver thread
/// never waits longer than one small copy.
///
/// The ring also keeps the stream's tags (retunes, overload, dropped
/// samples, time anchors) and the centre frequency and rate in force at
/// each sample.
public final class SampleRing: @unchecked Sendable {
    /// The centre frequency and rate from one sample onwards.
    public struct Segment: Sendable, Equatable {
        public var startIndex: Int
        public var centerFrequency: Double?
        public var sampleRate: Double
    }

    /// Where a new reader starts.
    public enum Start: Sendable, Equatable {
        /// At the next sample written.
        case newest
        /// At the oldest sample still held.
        case oldest
        /// This many samples before the newest (clamped to what is held).
        case samplesBack(Int)
        /// At a given sample index (clamped to what is held).
        case index(Int)
    }

    /// What a reader does when the writer has overwritten samples it hasn't
    /// read yet, or when it falls too far behind.
    public enum LagPolicy: Sendable, Equatable {
        /// Every sample matters (the recorder): a read reports the loss as
        /// `SampleRing.Overrun`, then carries on from the oldest sample held.
        case lossless
        /// Only recent samples matter (the display): a reader more than
        /// `maxLag` samples behind skips ahead to `maxLag` before the newest
        /// and the read says how many it skipped.
        case skipAhead(maxLag: Int)
    }

    /// Samples a lossless reader lost before it could read them.
    public struct Overrun: Error, Sendable, Equatable {
        public var lost: Int
        public var resumeIndex: Int
    }

    /// Most samples copied under the lock in one step.
    public static let chunkLimit = 32_768

    public let storage: SampleStorage
    /// Complex samples held.
    public let capacity: Int

    /// The samples are in a temporary file, not in memory.
    public let isInFile: Bool

    private let buffer: UnsafeMutableRawPointer
    private let lock = NSLock()
    /// Index after the newest sample written.
    private var end = 0
    /// Oldest index still held.
    private var start = 0
    private var started = false
    private var tagList: [StreamTag] = []
    private var segmentList: [Segment] = []
    private var droppedTotal = 0
    /// Which unbroken run of sample numbers the ring holds: a new number
    /// each time it starts over, never used by another ring.
    private var run = 0

    /// A ring holding `capacity` complex samples.
    public init(storage: SampleStorage, capacity: Int) {
        precondition(capacity > 0, "A sample ring needs room for at least one sample")
        self.storage = storage
        self.capacity = capacity
        // Not cleared: only samples between `start` and `end` are ever read,
        // and gaps are zeroed when they happen. Leaving it untouched lets the
        // system hand over memory as the ring fills (a 30 s ring no longer
        // takes all its memory the moment a stream starts).
        buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity * storage.bytesPerSample, alignment: 16)
        isInFile = false
    }

    /// A ring holding `seconds` at `sampleRate`, but never more than
    /// `maximumBytes`.
    public convenience init(storage: SampleStorage, seconds: Double, sampleRate: Double, maximumBytes: Int = 4 << 30) {
        let wanted = max(1, Int((seconds * sampleRate).rounded(.up)))
        let limit = max(1, maximumBytes / storage.bytesPerSample)
        self.init(storage: storage, capacity: min(wanted, limit))
    }

    /// A ring over the samples in a file, for reading only.
    private init(storage: SampleStorage, capacity: Int, mapped: UnsafeMutableRawPointer) {
        self.storage = storage
        self.capacity = capacity
        buffer = mapped
        isInFile = true
    }

    deinit {
        if isInFile { munmap(buffer, bytes) } else { buffer.deallocate() }
    }

    /// Bytes a ring of `seconds` at `sampleRate` takes in a storage format.
    public static func capacityBytes(storage: SampleStorage, seconds: Double, sampleRate: Double) -> Int {
        Int((seconds * sampleRate).rounded(.up)) * storage.bytesPerSample
    }

    /// Memory the samples take, in bytes.
    public var bytes: Int { capacity * storage.bytesPerSample }

    /// The sample indices still held.
    public var indexRange: Range<Int> { lock.withLock { start ..< end } }

    /// Samples lost to gaps in the incoming stream since the ring was made.
    public var droppedSamples: Int { lock.withLock { droppedTotal } }

    // MARK: Writing (one thread only)

    /// Adds a block. Its samples must follow on from the last block; a gap
    /// forward is filled with zeros and tagged as dropped samples, and a
    /// jump backwards, a gap longer than the ring or a jump forward tagged as
    /// a stream start (a recording moved by hand) starts the ring over.
    public func append(_ block: IQBlock) {
        block.samples.withUnsafeBufferPointer { samples in
            append(interleaved: samples, startIndex: block.startIndex, centerFrequency: block.centerFrequency,
                   sampleRate: block.sampleRate, tags: block.tags)
        }
    }

    /// Adds interleaved float I/Q (magnitude 1 is full scale).
    public func append(interleaved samples: UnsafeBufferPointer<Float>, startIndex: Int, centerFrequency: Double?,
                       sampleRate: Double, tags: [StreamTag] = []) {
        let count = samples.count / 2
        guard count > 0, let base = samples.baseAddress else {
            if !tags.isEmpty { lock.withLock { insertTags(tags) } }
            return
        }
        lock.withLock {
            prepare(startIndex: startIndex, count: count, centerFrequency: centerFrequency, sampleRate: sampleRate,
                    startsStream: tags.contains { $0.kind == .streamStart })
            insertTags(tags)
            // Only the newest `capacity` samples of a very long block fit.
            let skip = max(0, count - capacity)
            var index = startIndex + skip
            var source = base + 2 * skip
            var remaining = count - skip
            while remaining > 0 {
                let slot = index % capacity
                let run = min(remaining, capacity - slot)
                Self.store(source, count: run, into: buffer, slot: slot, storage: storage)
                source += 2 * run
                index += run
                remaining -= run
            }
            end = startIndex + count
            start = max(start, end - capacity)
            prune()
        }
    }

    /// Adds tags without samples, for events between blocks.
    public func addTags(_ newTags: [StreamTag]) {
        lock.withLock { insertTags(newTags) }
    }

    // Call with the lock held.
    private func insertTags(_ newTags: [StreamTag]) {
        guard !newTags.isEmpty else { return }
        tagList.append(contentsOf: newTags)
        if zip(tagList, tagList.dropFirst()).contains(where: { $0.sampleIndex > $1.sampleIndex }) {
            tagList.sort { $0.sampleIndex < $1.sampleIndex }
        }
    }

    // Call with the lock held: handles a gap or restart before a write.
    private func prepare(startIndex: Int, count: Int, centerFrequency: Double?, sampleRate: Double, startsStream: Bool) {
        // A recording moved forward by hand: nothing was lost on the way.
        let moved = startsStream && startIndex > end
        if !started || startIndex < end || moved || startIndex - end >= capacity {
            // First block, a jump backwards (a seek, a restarted stream) or
            // a gap longer than the ring: start over at this block.
            if started && startIndex > end && !moved {
                droppedTotal += startIndex - end
                tagList.append(StreamTag(sampleIndex: startIndex, .samplesDropped(startIndex - end)))
            }
            // After a jump backwards every tag held belongs to the old
            // stream, even those at indices the new one will reach.
            let backwards = started && startIndex < end
            started = true
            run = Self.nextRun()
            start = startIndex
            end = startIndex
            tagList = backwards ? [] : tagList.filter { $0.sampleIndex >= startIndex }
            segmentList = []
        } else if startIndex > end {
            // A short gap: the lost samples read as zeros.
            let lost = startIndex - end
            droppedTotal += lost
            tagList.append(StreamTag(sampleIndex: startIndex, .samplesDropped(lost)))
            var index = end
            var remaining = lost
            while remaining > 0 {
                let slot = index % capacity
                let run = min(remaining, capacity - slot)
                (buffer + slot * storage.bytesPerSample).initializeMemory(as: UInt8.self, repeating: 0,
                                                                          count: run * storage.bytesPerSample)
                index += run
                remaining -= run
            }
            end = startIndex
        }
        if let last = segmentList.last, last.centerFrequency == centerFrequency, last.sampleRate == sampleRate { return }
        segmentList.append(Segment(startIndex: startIndex, centerFrequency: centerFrequency, sampleRate: sampleRate))
    }

    /// The tags still of use when `start` is the oldest sample held: those
    /// from there on, and the last time anchor before it, which gives the
    /// oldest samples their time.
    private static func kept(_ tags: [StreamTag], from start: Int) -> [StreamTag] {
        let anchor = tags.last { tag in
            guard case .time = tag.kind else { return false }
            return tag.sampleIndex < start
        }
        return (anchor.map { [$0] } ?? []) + tags.filter { $0.sampleIndex >= start }
    }

    // Call with the lock held: forgets tags and segments for samples no
    // longer held, keeping the segment still in force at the oldest sample.
    private func prune() {
        if let first = tagList.first, first.sampleIndex < start { tagList = Self.kept(tagList, from: start) }
        while segmentList.count > 1, segmentList[1].startIndex <= start {
            segmentList.removeFirst()
        }
    }

    // MARK: Reading (any thread)

    /// The tags on samples in a range, oldest first.
    public func tags(in range: Range<Int>) -> [StreamTag] {
        lock.withLock { tagList.filter { range.contains($0.sampleIndex) } }
    }

    /// The centre frequency and rate in force at a sample still held.
    public func segment(at index: Int) -> Segment? {
        lock.withLock {
            guard (start ..< end).contains(index) else { return nil }
            return segmentList.last { $0.startIndex <= index }
        }
    }

    /// The tunings in force over a range of samples still held, oldest
    /// first: each runs from its `startIndex` to the next one's.
    public func segments(in range: Range<Int>) -> [Segment] {
        lock.withLock {
            let lower = max(range.lowerBound, start)
            let upper = min(range.upperBound, end)
            guard lower < upper else { return [] }
            var found: [Segment] = []
            for (i, segment) in segmentList.enumerated() {
                let next = i + 1 < segmentList.count ? segmentList[i + 1].startIndex : end
                if next > lower && segment.startIndex < upper { found.append(segment) }
            }
            return found
        }
    }

    /// A ring of another size holding as many of the newest samples as fit,
    /// with their tags and tunings, copied in the stored format (no
    /// conversion). The writer must not append while this runs.
    public func resized(capacity newCapacity: Int) -> SampleRing {
        let copy = SampleRing(storage: storage, capacity: newCapacity)
        // Only the bookkeeping is read under the lock: the samples are
        // copied outside it, so readers are not held up by a copy of up to
        // gigabytes. That is safe because only the writer changes samples,
        // and it is the one calling this.
        let held = lock.withLock { () -> (start: Int, end: Int, dropped: Int, run: Int, tags: [StreamTag], segments: [Segment])? in
            guard started else { return nil }
            let lower = max(start, end - newCapacity)
            return (lower, end, droppedTotal, run, Self.kept(tagList, from: lower), segmentList)
        }
        guard let held else { return copy }
        let width = storage.bytesPerSample
        var index = held.start
        while index < held.end {
            let fromSlot = index % capacity
            let toSlot = index % newCapacity
            let run = min(held.end - index, capacity - fromSlot, newCapacity - toSlot)
            (copy.buffer + toSlot * width).copyMemory(from: buffer + fromSlot * width, byteCount: run * width)
            index += run
        }
        copy.lock.withLock {
            copy.started = true
            copy.start = held.start
            copy.end = held.end
            copy.droppedTotal = held.dropped
            // The same samples under the same numbers: a follower carries on.
            copy.run = held.run
            copy.tagList = held.tags
            copy.segmentList = held.segments
            copy.prune()
        }
        return copy
    }

    /// A ring of its own holding a range of these samples, with their
    /// tunings, gaps and time anchor, in the stored format; for reading only.
    /// Unlike `resized` it may run on any thread while the writer appends: it
    /// copies a chunk at a time, oldest first. Samples overwritten before they
    /// could be copied are left out at the start. Nil when none of the range
    /// is held.
    ///
    /// With `directory` the samples go to a temporary file there instead of
    /// memory, and are read from it as they are needed. The file has no name
    /// once it is made, so the system removes it when the copy is let go or
    /// the app ends, even after a crash. Throws when it can't be written.
    public func copy(of range: Range<Int>, inFileAt directory: URL? = nil) throws -> SampleRing? {
        let held = indexRange
        let first = max(range.lowerBound, held.lowerBound)
        let upper = min(range.upperBound, held.upperBound)
        guard first < upper else { return nil }
        let count = upper - first
        let width = storage.bytesPerSample
        let file = try directory.map { try UnnamedFile(directory: $0, bytes: count * width) }
        let memory = file == nil ? SampleRing(storage: storage, capacity: count) : nil
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: Self.chunkLimit * width, alignment: 16)
        defer { scratch.deallocate() }
        var from = first
        var index = first
        while index < upper {
            // Copied under the lock, written outside it: a slow disk never
            // holds up the writer.
            let lent: Range<Int>? = withStoredSamples(index ..< upper) { span in
                if let base = span.first.baseAddress { scratch.copyMemory(from: base, byteCount: span.first.count) }
                if let second = span.second, let base = second.baseAddress {
                    (scratch + span.first.count).copyMemory(from: base, byteCount: second.count)
                }
                return span.range
            }
            // Nil when the stream started over while this ran.
            guard let lent else { break }
            // The writer overtook: what was copied no longer joins up.
            if lent.lowerBound > index { from = lent.lowerBound }
            var position = lent.lowerBound
            while position < lent.upperBound {
                let slot = position % count
                let run = min(lent.upperBound - position, count - slot)
                let source = scratch + (position - lent.lowerBound) * width
                if let file {
                    try file.write(source, bytes: run * width, at: slot * width)
                } else if let memory {
                    (memory.buffer + slot * width).copyMemory(from: source, byteCount: run * width)
                }
                position += run
            }
            index = lent.upperBound
        }
        guard index > from else { return nil }
        let copy: SampleRing
        if let memory { copy = memory } else if let file { copy = SampleRing(storage: storage, capacity: count, mapped: try file.map()) } else { return nil }
        let end = index
        let (tags, segments) = lock.withLock { (tagList, segmentList) }
        var kept: [StreamTag] = []
        var anchor: StreamTag?
        for tag in tags {
            if tag.sampleIndex <= from, case .time = tag.kind { anchor = tag }
            if tag.sampleIndex > from, tag.sampleIndex <= end { kept.append(tag) }
            // A gap is tagged at the first sample after it. One that runs
            // past the end of the copy is tagged at the end instead.
            if tag.sampleIndex > end, case .samplesDropped(let lost) = tag.kind, tag.sampleIndex - lost < end {
                kept.append(StreamTag(sampleIndex: end, .samplesDropped(end - (tag.sampleIndex - lost))))
            }
        }
        let next = segments.dropFirst().map(\.startIndex) + [Int.max]
        let tunings = zip(segments, next).filter { $0.0.startIndex < end && $0.1 > from }.map(\.0)
        copy.lock.withLock {
            copy.started = true
            copy.start = from
            copy.end = end
            copy.tagList = (anchor.map { [$0] } ?? []) + kept
            copy.segmentList = tunings
        }
        return copy
    }

    /// The newest time anchor at or before a sample, from the tags held.
    public func timeAnchor(atOrBefore index: Int) -> TimeAnchor? {
        lock.withLock {
            for tag in tagList.reversed() where tag.sampleIndex <= index {
                if case .time(let anchor) = tag.kind { return anchor }
            }
            return nil
        }
    }

    /// Copies samples as interleaved floats, magnitude 1 at full scale.
    /// Returns the range actually copied: the part of `range` still held,
    /// limited to what fits in `output`.
    @discardableResult
    public func copyFloats(_ range: Range<Int>, into output: UnsafeMutableBufferPointer<Float>) -> Range<Int> {
        guard let outBase = output.baseAddress else { return range.lowerBound ..< range.lowerBound }
        let room = output.count / 2
        var copied = 0
        var first: Int?
        var index = range.lowerBound
        while index < range.upperBound, copied < room {
            let step = lock.withLock { () -> Int in
                let from = max(index, start)
                guard from < end else { return -1 }
                if first == nil { first = from } else if from != index { return -1 }
                let count = min(range.upperBound, end) - from
                let wanted = min(count, room - copied, Self.chunkLimit)
                guard wanted > 0 else { return -1 }
                var done = 0
                while done < wanted {
                    let slot = (from + done) % capacity
                    let run = min(wanted - done, capacity - slot)
                    Self.load(from: buffer, slot: slot, count: run, storage: storage, into: outBase + 2 * (copied + done))
                    done += run
                }
                index = from + wanted
                return wanted
            }
            guard step > 0 else { break }
            copied += step
        }
        guard let first else { return range.lowerBound ..< range.lowerBound }
        return first ..< first + copied
    }

    /// Floats for a range still held, as a new array (convenience for
    /// analyses that want their own copy).
    public func floats(_ range: Range<Int>) -> (samples: [Float], range: Range<Int>) {
        let held = indexRange
        let lower = max(range.lowerBound, held.lowerBound)
        let upper = min(range.upperBound, held.upperBound)
        guard lower < upper else { return ([], lower ..< lower) }
        var samples = [Float](repeating: 0, count: 2 * (upper - lower))
        let got = samples.withUnsafeMutableBufferPointer { copyFloats(lower ..< upper, into: $0) }
        if got.count < upper - lower { samples.removeLast(2 * (upper - lower - got.count)) }
        return (samples, got)
    }

    /// Lends the stored bytes of a range (at most `chunkLimit` samples) in
    /// the ring's own format, without copying: up to two parts when the
    /// range wraps round the end of the ring. The lock is held while `body`
    /// runs, so keep it short. Nil when none of the range is held.
    public func withStoredSamples<R>(_ range: Range<Int>, _ body: (StoredSpan) throws -> R) rethrows -> R? {
        lock.lock()
        defer { lock.unlock() }
        let lower = max(range.lowerBound, start)
        let upper = min(range.upperBound, end, lower + Self.chunkLimit)
        guard lower < upper else { return nil }
        let width = storage.bytesPerSample
        let slot = lower % capacity
        let firstCount = min(upper - lower, capacity - slot)
        let firstPart = UnsafeRawBufferPointer(start: buffer + slot * width, count: firstCount * width)
        let secondCount = (upper - lower) - firstCount
        let secondPart = secondCount > 0 ? UnsafeRawBufferPointer(start: buffer, count: secondCount * width) : nil
        return try body(StoredSpan(range: lower ..< upper, storage: storage, first: firstPart, second: secondPart))
    }

    /// Stored samples lent by `withStoredSamples`.
    public struct StoredSpan {
        public let range: Range<Int>
        public let storage: SampleStorage
        public let first: UnsafeRawBufferPointer
        public let second: UnsafeRawBufferPointer?
    }

    /// A new reader with its own place in the ring.
    public func makeReader(start where: Start = .newest, policy: LagPolicy) -> Reader {
        let position = lock.withLock { () -> Int in
            switch `where` {
            case .newest: return end
            case .oldest: return start
            case .samplesBack(let n): return max(start, end - max(0, n))
            case .index(let i): return min(max(i, start), max(end, start))
            }
        }
        return Reader(ring: self, position: position, policy: policy)
    }

    /// Reads one tuner's samples in order from its own place in the ring.
    /// A reader is used from one thread at a time.
    public final class Reader: @unchecked Sendable {
        /// What one read delivered.
        public struct Result: Sendable, Equatable {
            /// Indices of the samples delivered.
            public var range: Range<Int>
            /// Samples skipped before them (skip-ahead readers only).
            public var skipped: Int
            public var count: Int { range.count }
        }

        public let ring: SampleRing
        public let policy: LagPolicy
        /// The next sample this reader will deliver.
        public private(set) var position: Int

        init(ring: SampleRing, position: Int, policy: LagPolicy) {
            self.ring = ring
            self.position = position
            self.policy = policy
        }

        /// Samples written but not yet read.
        public var available: Int { max(0, ring.indexRange.upperBound - position) }

        /// Reads up to `output.count / 2` samples as floats. Throws
        /// `Overrun` (lossless readers) when samples were overwritten before
        /// they were read; the next read carries on from the oldest held.
        public func read(into output: UnsafeMutableBufferPointer<Float>) throws -> Result {
            let held = ring.indexRange
            var skipped = 0
            if position < held.lowerBound {
                let lost = held.lowerBound - position
                position = held.lowerBound
                if case .lossless = policy {
                    throw Overrun(lost: lost, resumeIndex: position)
                }
                skipped += lost
            }
            if case .skipAhead(let maxLag) = policy, held.upperBound - position > maxLag {
                let target = held.upperBound - maxLag
                skipped += target - position
                position = target
            }
            let got = ring.copyFloats(position ..< held.upperBound, into: output)
            if got.lowerBound > position {
                // Overwritten while copying.
                let lost = got.lowerBound - position
                if case .lossless = policy {
                    position = got.lowerBound
                    throw Overrun(lost: lost, resumeIndex: position)
                }
                skipped += lost
            }
            position = got.upperBound
            return Result(range: got, skipped: skipped)
        }

        /// Moves the reader, for example to start over after a retune.
        public func seek(to start: Start) {
            let held = ring.indexRange
            switch start {
            case .newest: position = held.upperBound
            case .oldest: position = held.lowerBound
            case .samplesBack(let n): position = max(held.lowerBound, held.upperBound - max(0, n))
            case .index(let i): position = min(max(i, held.lowerBound), max(held.upperBound, held.lowerBound))
            }
        }
    }

    // MARK: Following (see RingFollower)

    private static let runLock = NSLock()
    nonisolated(unsafe) private static var lastRun = 0

    private static func nextRun() -> Int {
        runLock.withLock {
            lastRun += 1
            return lastRun
        }
    }

    /// A follower's place: the next sample it wants, and the run that
    /// sample number belongs to.
    struct Place: Equatable {
        var run: Int
        var index: Int
    }

    /// Samples in one piece: one tuning, no gap and no seam inside.
    struct Stretch {
        var block: IQBlock
        /// Where the next one starts.
        var next: Place
        /// Samples passed over because the follower was too far behind.
        var skipped: Int
    }

    /// The place just past the newest sample; nil before the first block.
    var newestPlace: Place? {
        lock.withLock { started ? Place(run: run, index: end) : nil }
    }

    /// The next samples from `place` on, at most `limit`, up to the next
    /// retune, gap or seam. Everything is decided and copied under one lock,
    /// so the samples always belong to the tuning they come with.
    ///
    /// - Samples the receiver dropped (zeros in the ring) are passed over:
    ///   the block after them starts at a later index than expected.
    /// - When the ring has started over since, it begins at the oldest sample
    ///   of the new run.
    /// - More than `maximumLag` samples behind, it skips to `resumeLag`
    ///   before the newest.
    ///
    /// Nil when there is nothing new; `place` is then still right to use.
    func stretch(from place: Place, limit: Int, maximumLag: Int, resumeLag: Int, tuner: Int) -> Stretch? {
        let waiting = lock.withLock { place.run == run ? end - place.index : end - start }
        let room = min(max(waiting, 0), limit, Self.chunkLimit)
        guard room > 0 else { return nil }
        var found: (index: Int, count: Int, skipped: Int, segment: Segment, tags: [StreamTag], run: Int)?
        let samples = [Float](unsafeUninitializedCapacity: 2 * room) { out, written in
            guard let base = out.baseAddress else { return }
            lock.withLock {
                var index = place.run == run ? place.index : start
                var skipped = 0
                if index < start {
                    skipped = start - index
                    index = start
                }
                index = Self.pastGap(index, tags: tagList)
                if end - index > maximumLag {
                    let target = max(index, end - resumeLag)
                    skipped += target - index
                    index = Self.pastGap(target, tags: tagList)
                }
                guard index < end, let at = segmentList.lastIndex(where: { $0.startIndex <= index }) else { return }
                var stop = min(end, index + room)
                if at + 1 < segmentList.count { stop = min(stop, segmentList[at + 1].startIndex) }
                var here: [StreamTag] = []
                for tag in tagList.reversed() {
                    if tag.sampleIndex < index { break }
                    if tag.sampleIndex > index {
                        if case .samplesDropped(let lost) = tag.kind { stop = min(stop, max(index + 1, tag.sampleIndex - lost)) }
                        if tag.kind == .streamStart { stop = min(stop, tag.sampleIndex) }
                    }
                    here.append(tag)
                }
                var done = 0
                while done < stop - index {
                    let slot = (index + done) % capacity
                    let part = min(stop - index - done, capacity - slot)
                    Self.load(from: buffer, slot: slot, count: part, storage: storage, into: base + 2 * done)
                    done += part
                }
                written = 2 * done
                found = (index, done, skipped, segmentList[at], here.reversed().filter { $0.sampleIndex < stop }, run)
            }
        }
        guard let found else { return nil }
        return Stretch(block: IQBlock(samples: samples, sampleRate: found.segment.sampleRate, centerFrequency: found.segment.centerFrequency,
                                      startIndex: found.index, channel: tuner, tags: found.tags),
                       next: Place(run: found.run, index: found.index + found.count), skipped: found.skipped)
    }

    /// `index`, or the first sample after the gap it lies in.
    private static func pastGap(_ index: Int, tags: [StreamTag]) -> Int {
        for tag in tags.reversed() {
            if tag.sampleIndex <= index { break }
            if case .samplesDropped(let lost) = tag.kind, tag.sampleIndex - lost <= index { return tag.sampleIndex }
        }
        return index
    }

    // MARK: Conversion

    private static func store(_ source: UnsafePointer<Float>, count: Int, into buffer: UnsafeMutableRawPointer,
                              slot: Int, storage: SampleStorage) {
        let values = 2 * count
        switch storage {
        case .float32:
            let out = (buffer + slot * 8).assumingMemoryBound(to: Float.self)
            out.update(from: source, count: values)
        case .int16:
            let out = (buffer + slot * 4).assumingMemoryBound(to: Int16.self)
            for i in 0 ..< values {
                let v = (source[i] * 32768).rounded()
                out[i] = Int16(min(max(v, -32768), 32767))
            }
        case .int8:
            let out = (buffer + slot * 2).assumingMemoryBound(to: Int8.self)
            for i in 0 ..< values {
                let v = (source[i] * 128).rounded()
                out[i] = Int8(min(max(v, -128), 127))
            }
        }
    }

    private static func load(from buffer: UnsafeMutableRawPointer, slot: Int, count: Int, storage: SampleStorage,
                             into output: UnsafeMutablePointer<Float>) {
        let values = 2 * count
        switch storage {
        case .float32:
            output.update(from: (buffer + slot * 8).assumingMemoryBound(to: Float.self), count: values)
        case .int16:
            let input = (buffer + slot * 4).assumingMemoryBound(to: Int16.self)
            let scale: Float = 1 / 32768
            for i in 0 ..< values { output[i] = Float(input[i]) * scale }
        case .int8:
            let input = (buffer + slot * 2).assumingMemoryBound(to: Int8.self)
            let scale: Float = 1 / 128
            for i in 0 ..< values { output[i] = Float(input[i]) * scale }
        }
    }
}

/// A temporary file that has no name once it is open: nothing else can open
/// it, and the system frees its space when the last use of it ends.
private final class UnnamedFile {
    private let descriptor: Int32
    private let bytes: Int

    init(directory: URL, bytes: Int) throws {
        self.bytes = bytes
        var path = Array(directory.appendingPathComponent("selection-XXXXXX").path.utf8CString)
        descriptor = mkstemp(&path)
        guard descriptor >= 0 else { throw Self.problem() }
        unlink(path)
        guard ftruncate(descriptor, off_t(bytes)) == 0 else { throw Self.problem() }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    func write(_ source: UnsafeRawPointer, bytes count: Int, at offset: Int) throws {
        var done = 0
        while done < count {
            let written = pwrite(descriptor, source + done, count - done, off_t(offset + done))
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw Self.problem() }
            done += written
        }
    }

    /// The contents, readable until they are unmapped.
    func map() throws -> UnsafeMutableRawPointer {
        guard let start = mmap(nil, bytes, PROT_READ, MAP_PRIVATE, descriptor, 0), start != MAP_FAILED else { throw Self.problem() }
        return start
    }

    private static func problem() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
