// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A thread-safe audio FIFO between the demodulator and the sound card.
///
/// The radio's sample clock and the sound card's never agree exactly, so the
/// FIFO slowly fills or drains. It starts playing once `startLevel` samples
/// are queued, plays silence after running dry until it refills, and skips
/// ahead to `startLevel` when more than `maxLevel` are waiting, so the
/// delay stays short.
public final class AudioRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float]
    private var readIndex = 0
    private var count = 0
    private var playing = false
    private var breakCount = 0
    public let startLevel: Int
    public let maxLevel: Int

    public init(capacity: Int = 48_000, startLevel: Int = 4_800, maxLevel: Int = 24_000) {
        storage = [Float](repeating: 0, count: capacity)
        self.startLevel = min(startLevel, capacity)
        self.maxLevel = min(maxLevel, capacity)
    }

    public var level: Int { lock.withLock { count } }

    /// How often the sound broke since launch: the queue ran dry while
    /// playing, or had to skip ahead.
    public var breaks: Int { lock.withLock { breakCount } }

    public func write(_ samples: [Float]) {
        lock.withLock {
            let capacity = storage.count
            for sample in samples {
                if count == capacity {
                    readIndex = (readIndex + 1) % capacity
                    count -= 1
                }
                storage[(readIndex + count) % capacity] = sample
                count += 1
            }
            if count > maxLevel {
                let skip = count - startLevel
                if playing { breakCount += 1 }
                readIndex = (readIndex + skip) % capacity
                count -= skip
            }
        }
    }

    /// Fills `out` with `frames` samples, padding with silence.
    public func read(into out: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        lock.withLock {
            if !playing && count >= startLevel { playing = true }
            var n = 0
            if playing {
                let capacity = storage.count
                let available = min(frames, count)
                while n < available {
                    out[n] = storage[readIndex] * gain
                    readIndex = (readIndex + 1) % capacity
                    n += 1
                }
                count -= available
                if count == 0 && available < frames {
                    playing = false
                    breakCount += 1
                }
            }
            while n < frames {
                out[n] = 0
                n += 1
            }
        }
    }

    public func removeAll() {
        lock.withLock {
            count = 0
            readIndex = 0
            playing = false
        }
    }
}
