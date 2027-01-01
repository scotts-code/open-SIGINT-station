// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore

/// What one listener hears, and where the sound goes.
public struct SoundSettings: Equatable, Sendable {
    /// The tuner listened to, whichever one is on screen.
    public var tuner: Int
    public var demod: DemodSettings
    public var toSpeakers: Bool
    /// Silence in place of the sound, with its level still measured.
    public var muted: Bool
    /// Bands where nothing may be heard.
    public var policy: PrivacyPolicy

    public init(tuner: Int, demod: DemodSettings, toSpeakers: Bool, muted: Bool = false, policy: PrivacyPolicy = .usDefault) {
        self.tuner = tuner
        self.demod = demod
        self.toSpeakers = toSpeakers
        self.muted = muted
        self.policy = policy
    }
}

/// Makes Listen's sound on a thread of its own, straight from the sample
/// ring. The display may skip samples when it is busy; the sound doesn't
/// depend on it, and only skips when this thread itself falls more than
/// `maximumLag` behind (a Mac that is far too slow, or a recording played
/// faster than real time).
public final class SoundPath: @unchecked Sendable {
    /// Seconds of samples the sound may be behind before it skips ahead.
    static let maximumLag = 2.0

    private let engine: SourceEngine
    private let sink: AudioSink
    private let sources: [any ListenSoundSource]
    private let lock = NSLock()
    private var worker: Worker?

    /// - Parameter sources: other makers of sound, asked in order.
    public init(engine: SourceEngine, sink: AudioSink, sources: [any ListenSoundSource] = []) {
        self.engine = engine
        self.sink = sink
        self.sources = sources
    }

    deinit { worker?.stop() }

    /// Starts, changes or (nil) stops the sound. Returns at once.
    public func update(_ settings: SoundSettings?) {
        lock.withLock {
            guard let settings else {
                worker?.stop()
                worker = nil
                return
            }
            if let worker {
                worker.settings = settings
            } else {
                // Its place in the ring is taken now, not when the thread
                // gets going.
                let new = Worker(settings: settings, follower: follower(settings.tuner))
                worker = new
                start(new)
            }
        }
    }

    /// The access tone (CTCSS) heard on narrowband FM, Hz.
    public var accessTone: Double? { lock.withLock { worker }?.report.tone }

    /// What the S meter shows: the strongest level in the listening filter
    /// since the last call, and the noise in it, judged from the spectrum
    /// beside it (nil while it can't tell). dBFS; nil with nothing new.
    public func takeMeterLevels() -> (level: Double, noise: Double?)? { lock.withLock { worker }?.takeMeterLevels() }

    /// Samples the sound had to pass over because it fell behind, since
    /// listening was turned on.
    public var skippedSamples: Int { lock.withLock { worker }?.report.skipped ?? 0 }

    private func follower(_ tuner: Int) -> RingFollower {
        RingFollower(engine: engine, tuner: tuner, maximumLag: Self.maximumLag)
    }

    private func start(_ worker: Worker) {
        let engine = engine, sink = sink, sources = sources
        let thread = Thread { worker.run(engine: engine, sink: sink, sources: sources) }
        thread.name = "Listen sound"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// What the thread and its owner share.
    private final class Worker: @unchecked Sendable {
        private let lock = NSLock()
        private var wanted: SoundSettings?
        private var reported: (tone: Double?, skipped: Int) = (nil, 0)
        private var meter: (level: Double, noise: Double?)?

        /// Used by the thread alone once it runs.
        private var follower: RingFollower

        init(settings: SoundSettings, follower: RingFollower) {
            wanted = settings
            self.follower = follower
        }

        /// Nil once stopped.
        var settings: SoundSettings? {
            get { lock.withLock { wanted } }
            set { lock.withLock { if wanted != nil { wanted = newValue } } }
        }

        var report: (tone: Double?, skipped: Int) { lock.withLock { reported } }

        func takeMeterLevels() -> (level: Double, noise: Double?)? {
            lock.withLock {
                defer { meter = nil }
                return meter
            }
        }

        func stop() { lock.withLock { wanted = nil } }

        func run(engine: SourceEngine, sink: AudioSink, sources: [any ListenSoundSource]) {
            sink.clearSpeakers()
            var listener = Listener(policy: .usDefault)
            var skippedBefore = 0
            while let start = settings {
                let seen = engine.blocksTaken
                if follower.tuner != start.tuner {
                    skippedBefore += follower.skipped
                    follower = RingFollower(engine: engine, tuner: start.tuner, maximumLag: SoundPath.maximumLag)
                }
                while let now = settings, now.tuner == start.tuner, let block = follower.next() {
                    if listener.policy != now.policy { listener = Listener(policy: now.policy) }
                    guard var sound = listener.process(block, settings: now.demod) else { continue }
                    for source in sources { sound.audio = source.replace(sound.audio) }
                    if now.muted { sound.audio = [Float](repeating: 0, count: sound.audio.count) }
                    let tone = listener.readTone(sound.audio, settings: now.demod)
                    let skipped = skippedBefore + follower.skipped
                    lock.withLock {
                        reported = (tone, skipped)
                        meter = (max(meter?.level ?? -.infinity, sound.levelDB), sound.noiseDB)
                    }
                    // Turned off while this block was worked on.
                    guard settings != nil else { return }
                    sink.receive(sound.audio, toSpeakers: now.toSpeakers, levelDB: sound.levelDB, squelchOpen: sound.squelchOpen)
                }
                engine.waitForBlocks(after: seen, seconds: 0.25)
                // Some receivers send over a thousand small blocks a second:
                // take a few at a time.
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }
}

/// One listener's signal processing: cuts the channel around its frequency
/// from the capture and demodulates it. Not thread-safe.
final class Listener {
    struct Sound {
        var audio: [Float]
        var levelDB: Double
        var squelchOpen: Bool
        /// The noise in the same filter, dBFS, when it can be told.
        var noiseDB: Double?
    }

    let policy: PrivacyPolicy
    private var tap: ChannelTap?
    private var demodulator: AudioDemodulator?
    private let noise = ChannelNoise()
    private var toneReader: CTCSSReader?
    private var toneFrequency: Double?

    init(policy: PrivacyPolicy) { self.policy = policy }

    func process(_ block: IQBlock, settings: DemodSettings) -> Sound? {
        let shape = ListenChannelShape(mode: settings.mode, zoomSpan: nil, captureRate: block.sampleRate)
        guard let chunk = ChannelTap.follow(&tap, block: block, frequency: settings.vfoFrequency, shape: shape) else { return nil }
        let demod = demodulator ?? AudioDemodulator(settings: settings, policy: policy)
        demodulator = demod
        demod.update(settings)
        var audio = demod.process(chunk.block)
        // Outside the capture there is nothing to hear.
        if !chunk.insideCapture { audio = [Float](repeating: 0, count: audio.count) }
        let passband = settings.mode.passband(bandwidth: settings.bandwidth)
        let noiseDB = noise.process(block, low: settings.vfoFrequency + passband.low, high: settings.vfoFrequency + passband.high)
        return Sound(audio: audio, levelDB: demod.levelDB, squelchOpen: demod.squelchOpen, noiseDB: noiseDB)
    }

    /// Reads the access tone on narrowband FM from the sound; starts again
    /// when the frequency or mode changes.
    func readTone(_ audio: [Float], settings: DemodSettings) -> Double? {
        guard settings.mode == .nfm, let demodulator else {
            toneReader = nil
            toneFrequency = nil
            return nil
        }
        let reader = toneReader ?? CTCSSReader(inputRate: demodulator.audioRate)
        toneReader = reader
        if toneFrequency.map({ abs($0 - settings.vfoFrequency) < 1_000 }) != true { reader.reset() }
        toneFrequency = settings.vfoFrequency
        return reader.process(audio)
    }
}

/// The channel cut around a listening frequency: wide enough for the
/// demodulator's working rate and, for Listen Zoom, its span; at least the
/// rates both need (the zoom draws 1.25 times its span).
public struct ListenChannelShape: Equatable, Sendable {
    public var bandwidth: Double
    public var minimumRate: Double

    public init(mode: DemodMode, zoomSpan: Double?, captureRate: Double) {
        bandwidth = min(max(0.9 * mode.ifRate, zoomSpan ?? 0), captureRate)
        minimumRate = min(max(mode.ifRate, 1.25 * (zoomSpan ?? 0)), captureRate)
    }
}

extension ChannelTap {
    /// The samples around `frequency` from a block: moves `tap` there when
    /// its shape still fits, else opens a new one.
    public static func follow(_ tap: inout ChannelTap?, block: IQBlock, frequency: Double, shape: ListenChannelShape) -> ChannelBlock? {
        if let tap, tap.tuner == block.channel, tap.bandwidth == shape.bandwidth, tap.minimumRate == shape.minimumRate {
            tap.move(to: frequency)
        } else {
            tap = ChannelTap(tuner: block.channel, centerFrequency: frequency, bandwidth: shape.bandwidth, minimumRate: shape.minimumRate)
        }
        return tap?.process(block)
    }
}
