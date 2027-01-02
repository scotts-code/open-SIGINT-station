// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Plays a SigMF recording as a signal source, in real time (or faster or
/// slower), so the rest of the app treats it like a live receiver (D-04).
///
/// A recording that loops counts its samples on: the second time round
/// starts at index `sampleCount`, tagged as a stream start, so what was
/// already played stays in the raw signal buffer. Sample `index` of the
/// stream is always sample `index % sampleCount` of the file.
public final class FileSource: SignalSource, @unchecked Sendable {
    public struct Status: Sendable, Equatable {
        public var isPlaying: Bool
        /// Index of the next sample to be delivered.
        public var position: Int
        public var reachedEnd: Bool
        public var errorMessage: String?
    }

    public let recording: SigMFRecording
    public let info: SignalSourceInfo

    // Everything below is guarded by `lock`. Playback runs on a background
    // task, while the user interface calls the control methods.
    private let lock = NSLock()
    private var playing = false
    private var position = 0
    /// Samples played in earlier times round (a multiple of the length).
    private var loopOffset = 0
    private var reachedEnd = false
    private var errorMessage: String?
    private var loopEnabled = true
    private var speedFactor = 1.0
    private var seekGeneration = 0
    private var task: Task<Void, Never>?
    private var continuation: AsyncStream<IQBlock>.Continuation?

    public init(recording: SigMFRecording) throws {
        guard SampleConverter.canConvert(recording.datatype) else {
            throw SigMFError.unsupportedDatatype(recording.datatype.description)
        }
        self.recording = recording
        info = SignalSourceInfo(
            name: recording.name,
            kind: .file,
            sampleRate: recording.sampleRate,
            centerFrequency: recording.centerFrequency
        )
    }

    public convenience init(url: URL) throws {
        try self.init(recording: SigMFRecording(url: url))
    }

    deinit {
        task?.cancel()
        continuation?.finish()
    }

    // MARK: Control

    public var status: Status {
        lock.withLock { Status(isPlaying: playing, position: position, reachedEnd: reachedEnd, errorMessage: errorMessage) }
    }

    /// Stream index of the file's first sample in the present time round.
    public var streamOffset: Int { lock.withLock { loopOffset } }

    public var loops: Bool {
        get { lock.withLock { loopEnabled } }
        set { lock.withLock { loopEnabled = newValue } }
    }

    /// Playback speed relative to real time, from 1/64 to 64.
    public var speed: Double {
        get { lock.withLock { speedFactor } }
        set { lock.withLock { speedFactor = min(max(newValue, 1.0 / 64), 64) } }
    }

    public func play() {
        lock.withLock {
            if reachedEnd {
                position = 0
                reachedEnd = false
                seekGeneration += 1
            }
            playing = true
        }
    }

    public func pause() {
        lock.withLock { playing = false }
    }

    /// A move by `seek`, in the stream's sample indices.
    public struct Jump: Sendable, Equatable {
        /// The sample that would have come next.
        public var from: Int
        /// The sample that comes next instead.
        public var to: Int

        public init(from: Int, to: Int) {
            self.from = from
            self.to = to
        }
    }

    /// Moves playback to a sample index.
    @discardableResult
    public func seek(toSample index: Int) -> Jump {
        lock.withLock {
            let from = loopOffset + position
            position = max(0, min(index, recording.sampleCount))
            reachedEnd = false
            seekGeneration += 1
            return Jump(from: from, to: loopOffset + position)
        }
    }

    /// Moves playback to a fraction (0 to 1) of the recording.
    @discardableResult
    public func seek(toFraction fraction: Double) -> Jump {
        seek(toSample: Int(Double(recording.sampleCount) * min(max(fraction, 0), 1)))
    }

    // MARK: SignalSource

    public func makeBlockStream() -> AsyncStream<IQBlock> {
        stop()
        let (stream, continuation) = AsyncStream.makeStream(of: IQBlock.self, bufferingPolicy: .bufferingNewest(64))
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.run(continuation: continuation)
            continuation.finish()
        }
        lock.withLock {
            self.continuation = continuation
            self.task = task
        }
        continuation.onTermination = { [weak self] _ in
            task.cancel()
            self?.pause()
        }
        return stream
    }

    public func stop() {
        let (oldTask, oldContinuation) = lock.withLock { () -> (Task<Void, Never>?, AsyncStream<IQBlock>.Continuation?) in
            playing = false
            defer { task = nil; continuation = nil }
            return (task, continuation)
        }
        oldTask?.cancel()
        oldContinuation?.finish()
    }

    // MARK: Playback loop

    /// SigMF's `core:datetime` gives a start time with no uncertainty;
    /// a second is assumed until recordings carry their own.
    static let recordingTimeUncertainty = 1.0

    /// The time anchor a recording's metadata gives: sample 0 at its start
    /// date (or, after looping, the stream's sample `offset`). nil when the
    /// recording has no `core:datetime`.
    public static func recordingAnchor(startDate: Date?, sampleRate: Double, offset: Int = 0) -> TimeAnchor? {
        guard let startDate else { return nil }
        return TimeAnchor(sampleIndex: offset, time: startDate.timeIntervalSince1970, sampleRate: sampleRate,
                          uncertainty: recordingTimeUncertainty, source: .recording)
    }

    /// Samples per block: about 20 ms of signal, within sensible limits.
    private var blockSize: Int {
        min(max(Int(recording.sampleRate / 50), 1024), 1 << 18)
    }

    private func run(continuation: AsyncStream<IQBlock>.Continuation) async {
        let reader: SigMFSampleReader
        do {
            reader = try SigMFSampleReader(recording: recording)
        } catch {
            lock.withLock { errorMessage = error.localizedDescription; playing = false }
            return
        }

        let clock = ContinuousClock()
        var deadline = clock.now
        var expectedStart: Int?
        var lastCenter: Double?

        while !Task.isCancelled {
            let snapshot = lock.withLock { (playing, position, loopEnabled, speedFactor, seekGeneration, loopOffset) }
            let (isPlaying, start, loop, speed, generation, offset) = snapshot

            guard isPlaying else {
                try? await Task.sleep(for: .milliseconds(20))
                deadline = clock.now
                continue
            }

            if start >= recording.sampleCount {
                lock.withLock {
                    guard generation == seekGeneration else { return }
                    if loop && recording.sampleCount > 0 {
                        position = 0
                        loopOffset += recording.sampleCount
                    } else {
                        playing = false
                        reachedEnd = true
                    }
                }
                continue
            }

            let samples: [Float]
            do {
                let raw = try reader.readRaw(at: start, count: blockSize)
                samples = try SampleConverter.complexFloats(from: raw, datatype: recording.datatype)
            } catch {
                lock.withLock { errorMessage = error.localizedDescription; playing = false }
                continue
            }
            let count = samples.count / 2
            guard count > 0 else {
                lock.withLock { if generation == seekGeneration { position = recording.sampleCount } }
                continue
            }

            let center = recording.metadata.centerFrequency(atSample: start)
            var tags: [StreamTag] = []
            let index = offset + start
            if expectedStart != index || start == 0 {
                // The first block, a seek or a loop back to the start.
                tags.append(StreamTag(sampleIndex: index, .streamStart))
                if let anchor = Self.recordingAnchor(startDate: recording.metadata.startDate, sampleRate: recording.sampleRate, offset: offset) {
                    tags.append(StreamTag(sampleIndex: index, .time(anchor)))
                }
            } else if center != lastCenter, let center {
                tags.append(StreamTag(sampleIndex: index, .retune(centerFrequencyHz: center)))
            }
            expectedStart = index + count
            lastCenter = center
            let block = IQBlock(
                samples: samples,
                sampleRate: recording.sampleRate,
                centerFrequency: center,
                startIndex: index,
                tags: tags
            )
            continuation.yield(block)

            // Advance unless the user sought elsewhere while this block was read.
            lock.withLock {
                if generation == seekGeneration { position = start + count }
            }

            // Pace delivery to the sample clock. If playback falls far behind
            // (a slow disk, a paused debugger) resynchronise instead of bursting.
            deadline = deadline.advanced(by: .seconds(Double(count) / recording.sampleRate / speed))
            let now = clock.now
            if deadline < now.advanced(by: .milliseconds(-250)) {
                deadline = now
            }
            try? await Task.sleep(until: deadline, clock: clock)
        }
    }
}
