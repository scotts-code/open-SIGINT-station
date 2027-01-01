// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// How fast to read a queue of sound so that it neither fills nor drains.
///
/// A receiver's clock and the sound card's never agree exactly. This reads
/// the clock difference from how full the queue is, averaged so that sound
/// arriving in pieces doesn't matter, and settles on the rate that matches
/// it within about a minute.
struct QueuePace {
    /// Most the rate may differ from 1: a pitch change of under 2 cents,
    /// which no one hears, and far more than two clocks differ.
    static let limit = 0.001
    /// How quickly it corrects, per second.
    private static let speed = 0.05
    private var average: Double?
    private var learned = 0.0

    /// The rate for the next `seconds`, with `waiting` samples queued where
    /// `target` are wanted.
    mutating func rate(waiting: Int, target: Int, sampleRate: Double, seconds: Double) -> Double {
        let now = Double(waiting - target) / sampleRate
        let before = average ?? 0
        let error = before + (now - before) * min(seconds, 1)
        average = error
        let wanted = 2 * Self.speed * error + learned
        // At the limit there is nothing to learn from being off.
        if abs(wanted) < Self.limit || wanted * error < 0 {
            learned = min(max(learned + Self.speed * Self.speed * error * seconds, -Self.limit), Self.limit)
        }
        return 1 + min(max(wanted, -Self.limit), Self.limit)
    }

    /// The queue jumped (it ran dry, or skipped ahead). The clocks are still
    /// as far apart as they were.
    mutating func jumped() { average = nil }
}

/// Adds up the sound of any number of inputs for the sound card, in stereo.
///
/// Each input is mono and has a left and a right gain. Gains move over 10 ms,
/// a sound that stops short fades, and a limiter keeps the sum from
/// clipping, so nothing clicks. Each input also keeps its own pace with the
/// sound card's clock (`QueuePace`), so two receivers can play together for
/// hours.
public final class SoundMixer: @unchecked Sendable {
    /// Samples over which a gain change, a start and a stop are spread.
    static let ramp = 480
    private static let chunk = 512

    public let sampleRate: Double
    private let lock = NSLock()
    private var inputs: [Input] = []
    /// Used only while rendering.
    private let limiter: OpaquePointer?
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: SoundMixer.chunk)

    public init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        dsp_sound_prepare()
        limiter = dsp_limiter_create(0.2 * sampleRate)
    }

    deinit {
        dsp_limiter_destroy(limiter)
        scratch.deallocate()
    }

    /// Adds an input. Nothing happens if it is already there; one that was
    /// being removed stays.
    public func add(_ input: Input) {
        input.setLeaving(false)
        lock.withLock {
            inputs.removeAll { $0.hasLeft && $0 !== input }
            if !inputs.contains(where: { $0 === input }) { inputs.append(input) }
        }
    }

    /// Fades an input out and lets go of it.
    public func remove(_ input: Input) {
        input.setLeaving(true)
        lock.withLock { inputs.removeAll { $0.hasLeft && $0 !== input } }
    }

    /// The next `frames` of the sum. Called on the sound card's thread.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        left.update(repeating: 0, count: frames)
        right.update(repeating: 0, count: frames)
        let inputs = lock.withLock { self.inputs }
        var done = 0
        while done < frames {
            let n = min(frames - done, Self.chunk)
            for input in inputs { input.add(to: left + done, right + done, frames: n, sampleRate: sampleRate, scratch: scratch) }
            done += n
        }
        dsp_limiter_process(limiter, left, right, frames)
    }

    /// One sound the mixer plays: a queue written by whatever makes the
    /// sound, at its own clock, and read at the sound card's.
    ///
    /// It starts once `startLevel` samples wait, is silent after running dry
    /// until they do again, and skips ahead to that when more than
    /// `maxLevel` wait, so the delay stays short.
    public final class Input: @unchecked Sendable {
        public let startLevel: Int
        public let maxLevel: Int
        private let lock = NSLock()
        private let capacity: Int
        private let storage: UnsafeMutablePointer<Float>
        private var start = 0
        private var count = 0
        private var phase = 0.0
        private var pace = QueuePace()
        private var playing = false
        private var breakCount = 0
        /// Samples of the fade-in still to come.
        private var fadeIn = 0
        /// A sound that stopped short: its last value, fading.
        private var tail: Float = 0
        private var tailLeft = 0
        private var last: Float = 0

        private var wanted = StereoGain(left: 1, right: 1)
        private var rampTarget = StereoGain(left: 1, right: 1)
        private var now = StereoGain(left: 1, right: 1)
        private var step = StereoGain.silent
        private var rampLeft = 0
        private var leaving = false
        private var left = false

        public init(startLevel: Int = 4_800, maxLevel: Int = 24_000, capacity: Int = 48_000) {
            self.capacity = max(capacity, 256)
            self.startLevel = min(max(startLevel, 32), self.capacity / 2)
            self.maxLevel = min(max(maxLevel, self.startLevel), self.capacity - 64)
            storage = .allocate(capacity: self.capacity)
            storage.initialize(repeating: 0, count: self.capacity)
        }

        deinit { storage.deallocate() }

        /// What it plays on each side. A change takes 10 ms.
        public var gain: StereoGain {
            get { lock.withLock { wanted } }
            set { lock.withLock { wanted = StereoGain(left: max(0, newValue.left), right: max(0, newValue.right)) } }
        }

        /// Samples waiting.
        public var level: Int { lock.withLock { count } }

        /// How often the sound broke since launch: the queue ran dry while
        /// playing, or had to skip ahead.
        public var breaks: Int { lock.withLock { breakCount } }

        /// Puts sound in the queue, in -1...1.
        public func write(_ samples: [Float]) {
            lock.withLock {
                for sample in samples {
                    // The samples just played stay: the next ones are read
                    // with them.
                    if count == capacity - 32 {
                        start = (start + 1) % capacity
                        count -= 1
                    }
                    storage[(start + count) % capacity] = sample.isFinite ? sample : 0
                    count += 1
                }
                guard count > maxLevel else { return }
                if playing {
                    breakCount += 1
                    stopShort()
                }
                let skip = count - startLevel
                start = (start + skip) % capacity
                count = startLevel
            }
        }

        /// Drops what waits; what plays fades.
        public func removeAll() {
            lock.withLock {
                if playing { stopShort() }
                count = 0
                pace = QueuePace()
            }
        }

        func setLeaving(_ value: Bool) {
            lock.withLock {
                leaving = value
                if !value { left = false }
            }
        }

        /// Removed and faded out.
        var hasLeft: Bool { lock.withLock { left } }

        /// The sound ends here without having come to an end.
        private func stopShort() {
            playing = false
            tail = last
            tailLeft = SoundMixer.ramp
            last = 0
        }

        private func begin() {
            playing = true
            fadeIn = SoundMixer.ramp
            phase = 0
            pace.jumped()
            // Nothing from before the gap is read.
            for k in 1 ... Int(DSP_SOUND_BEFORE) { storage[(start + capacity - k) % capacity] = 0 }
        }

        /// Adds its next samples to the sum.
        func add(to leftSide: UnsafeMutablePointer<Float>, _ rightSide: UnsafeMutablePointer<Float>, frames: Int, sampleRate: Double,
                 scratch: UnsafeMutablePointer<Float>) {
            lock.withLock {
                if left { return }
                if !playing && count >= startLevel { begin() }
                var got = 0
                if playing {
                    let rate = pace.rate(waiting: count, target: startLevel, sampleRate: sampleRate, seconds: Double(frames) / sampleRate)
                    var used = 0
                    got = dsp_sound_read(storage, capacity, start, count, &phase, rate, scratch, frames, &used)
                    start = (start + used) % capacity
                    count -= used
                    for n in 0 ..< got where fadeIn > 0 {
                        scratch[n] *= 1 - Float(fadeIn) / Float(SoundMixer.ramp)
                        fadeIn -= 1
                    }
                    if got > 0 { last = scratch[got - 1] }
                }
                let silentBefore = got == 0 && tailLeft == 0
                if got < frames {
                    (scratch + got).update(repeating: 0, count: frames - got)
                    if playing {
                        breakCount += 1
                        fadeTail(scratch, frames: got)
                        stopShort()
                        fadeTail(scratch + got, frames: frames - got)
                        mix(scratch, to: leftSide, rightSide, frames: frames)
                        return
                    }
                }
                fadeTail(scratch, frames: frames)
                if silentBefore && !playing {
                    // Nothing sounds: a gain change needs no ramp.
                    now = leaving ? .silent : wanted
                    rampTarget = now
                    rampLeft = 0
                    if leaving { left = true }
                    return
                }
                mix(scratch, to: leftSide, rightSide, frames: frames)
            }
        }

        private func fadeTail(_ samples: UnsafeMutablePointer<Float>, frames: Int) {
            for n in 0 ..< min(frames, tailLeft) {
                samples[n] += tail * Float(tailLeft - 1) / Float(SoundMixer.ramp)
                tailLeft -= 1
            }
        }

        private func mix(_ samples: UnsafeMutablePointer<Float>, to leftSide: UnsafeMutablePointer<Float>,
                         _ rightSide: UnsafeMutablePointer<Float>, frames: Int) {
            let target = leaving ? .silent : wanted
            if target != rampTarget {
                rampTarget = target
                rampLeft = SoundMixer.ramp
                step = StereoGain(left: (target.left - now.left) / Float(rampLeft), right: (target.right - now.right) / Float(rampLeft))
            }
            for n in 0 ..< frames {
                if rampLeft > 0 {
                    rampLeft -= 1
                    if rampLeft == 0 {
                        now = rampTarget
                    } else {
                        now.left += step.left
                        now.right += step.right
                    }
                }
                leftSide[n] += samples[n] * now.left
                rightSide[n] += samples[n] * now.right
            }
            if leaving && rampLeft == 0 { left = true }
        }
    }
}
