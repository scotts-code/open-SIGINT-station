// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore
import SIGINTProfiles

/// A transmitter in the simulated receiver's world, at an absolute radio
/// frequency. The simulation is for exercising the app without hardware
/// (the waterfall, tuning, recording); scored test scenes with exact ground
/// truth come from SIGINTSynthesis instead.
public struct SimulatedEmitter: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// An unmodulated carrier.
        case carrier
        /// A carrier keyed on for `onSeconds` in every `periodSeconds`, like
        /// Morse code or a slow beacon.
        case keyed(periodSeconds: Double, onSeconds: Double)
        /// Pulses of `widthSeconds` every `periodSeconds`, like a radar.
        case pulsed(periodSeconds: Double, widthSeconds: Double)
        /// A linear sweep across `spanHz`, centered on the emitter frequency,
        /// repeated every `periodSeconds`, like an ionosonde or an FMCW
        /// over-the-horizon radar.
        case sweep(spanHz: Double, periodSeconds: Double)
    }

    public var name: String
    public var frequencyHz: Double
    /// Peak power relative to full scale, in dB.
    public var levelDBFS: Double
    public var kind: Kind
    /// Nil for a real signal. A number makes it a false copy: the receiver
    /// puts it at that many times its center, less `frequencyHz`, from the
    /// center. 1 is a mirror image, 7 the copy by the seventh multiple of
    /// the tuning oscillator, and 0 a line that doesn't move with the tuning.
    public var falseMultiple: Int?

    public init(name: String, frequencyHz: Double, levelDBFS: Double, kind: Kind = .carrier, falseMultiple: Int? = nil) {
        self.falseMultiple = falseMultiple
        self.name = name
        self.frequencyHz = frequencyHz
        self.levelDBFS = levelDBFS
        self.kind = kind
    }

    /// Where it shows, relative to the receiver's center, hertz.
    public func offset(center: Double) -> Double {
        falseMultiple.map { Double($0) * center - frequencyHz } ?? (frequencyHz - center)
    }

    /// A few HF signals around 10 MHz, where the Phase 1 test gate tunes
    /// (WWV): a standard-frequency carrier, a keyed beacon, a pulsed signal
    /// and a sweep. Names are generic; levels are arbitrary.
    public static let hfScene: [SimulatedEmitter] = [
        SimulatedEmitter(name: "Standard-frequency carrier", frequencyHz: 10_000_000, levelDBFS: -30),
        SimulatedEmitter(name: "Broadcast carrier", frequencyHz: 9_650_000, levelDBFS: -40),
        SimulatedEmitter(name: "Keyed beacon", frequencyHz: 10_120_000, levelDBFS: -50,
                         kind: .keyed(periodSeconds: 0.6, onSeconds: 0.2)),
        SimulatedEmitter(name: "Pulsed signal", frequencyHz: 10_450_000, levelDBFS: -35,
                         kind: .pulsed(periodSeconds: 0.02, widthSeconds: 0.001)),
        SimulatedEmitter(name: "Sweep", frequencyHz: 9_800_000, levelDBFS: -45,
                         kind: .sweep(spanHz: 600_000, periodSeconds: 2)),
    ]

    /// Strong broadcast carriers in the medium-wave and FM bands, so the
    /// notch filters have something to take out.
    public static let broadcastScene: [SimulatedEmitter] = [
        SimulatedEmitter(name: "Medium-wave carrier", frequencyHz: 1_250_000, levelDBFS: -35),
        SimulatedEmitter(name: "FM broadcast carrier", frequencyHz: 98_100_000, levelDBFS: -30),
    ]

    /// What an RSPduo was seen to make from its own 24 MHz clock (the 7th
    /// multiple of its tuning against the 65th and 66th of the clock), and a
    /// real carrier beside each, to try Check Signal on at 222.8 and 226.3 MHz.
    public static let clockScene: [SimulatedEmitter] = [
        SimulatedEmitter(name: "Clock line, 65 × 24 MHz", frequencyHz: 1_560_000_000, levelDBFS: -40, falseMultiple: 7),
        SimulatedEmitter(name: "Clock line, 66 × 24 MHz", frequencyHz: 1_584_000_000, levelDBFS: -40, falseMultiple: 7),
        SimulatedEmitter(name: "Carrier", frequencyHz: 223_100_000, levelDBFS: -45),
        SimulatedEmitter(name: "Carrier", frequencyHz: 226_150_000, levelDBFS: -45),
    ]

    /// What the app's simulated receiver hears.
    public static let defaultScene: [SimulatedEmitter] = hfScene + broadcastScene
}

/// The simulated receiver's front end: how its gain setting and switchable
/// filters change the level of what comes in. Levels in a scene are as heard
/// at `nominalGainDB` with every filter off.
public struct SimulatedFrontEnd: Sendable, Equatable {
    public var filters: [ReceiverFilter]
    public var nominalGainDB: Double
    /// The gain setting counts dB taken away, as on the RSPduo.
    public var gainIsReduction: Bool

    public init(filters: [ReceiverFilter] = [], nominalGainDB: Double = 0, gainIsReduction: Bool = false) {
        self.filters = filters
        self.nominalGainDB = nominalGainDB
        self.gainIsReduction = gainIsReduction
    }

    /// The front end of `profile`, nominal at the gain the app starts with.
    public init(profile: ReceiverProfile) {
        let range = profile.gainControl.manualGainRangeDB
        let middle = range.map { (($0.minimum + $0.maximum) / 2).rounded() } ?? 0
        self.init(filters: profile.switchableFilters ?? [],
                  nominalGainDB: profile.id == ReceiverProfile.hackrfOne.id ? 32 : middle,
                  gainIsReduction: profile.gainIsReduction)
    }

    /// Change in dB from the gain setting. AGC counts as nominal.
    public func gainChangeDB(_ settings: ReceiverSettings) -> Double {
        guard case .fixed(let gain) = settings.gain, nominalGainDB != 0 else { return 0 }
        return gainIsReduction ? nominalGainDB - gain : gain - nominalGainDB
    }

    /// Change in dB for a signal at `frequency`: the gain and every filter
    /// that is on.
    public func changeDB(_ settings: ReceiverSettings, atHz frequency: Double) -> Double {
        var change = gainChangeDB(settings)
        for filter in filters where filter.isOn(in: settings) { change += filter.asComponent.gainDB(atHz: frequency) }
        return change
    }
}

/// Makes the simulated receiver's samples: deterministic for a seed, one
/// block per channel per call. Kept separate from the paced source so tests
/// can check its output directly.
public struct SimulatedSignalGenerator: Sendable {
    public var emitters: [SimulatedEmitter] {
        didSet { phases = Array(repeating: Array(repeating: 0, count: emitters.count), count: channelSettings.count) }
    }
    /// Total noise power across the sampled band, relative to full scale.
    public var noiseDBFS: Double
    /// Gain and filters; nil keeps every level as given.
    public var frontEnd: SimulatedFrontEnd?
    public private(set) var channelSettings: [ReceiverSettings]

    /// State of the noise generator.
    private var noiseState: UInt64
    /// Samples produced so far, per channel.
    private var produced: [Int]
    /// Carrier phase of each emitter on each channel, in cycles.
    private var phases: [[Double]]

    public init(emitters: [SimulatedEmitter], channelSettings: [ReceiverSettings], noiseDBFS: Double = -60, seed: UInt64 = 1,
                frontEnd: SimulatedFrontEnd? = nil) {
        self.frontEnd = frontEnd
        self.emitters = emitters
        self.noiseDBFS = noiseDBFS
        self.channelSettings = channelSettings
        noiseState = seed
        produced = Array(repeating: 0, count: channelSettings.count)
        phases = Array(repeating: Array(repeating: 0, count: emitters.count), count: channelSettings.count)
    }

    /// Takes new settings. Sample counters carry on, as on a real receiver
    /// that is retuned while streaming; a change in channel count restarts
    /// them.
    public mutating func update(_ settings: [ReceiverSettings]) {
        if settings.count != channelSettings.count {
            produced = Array(repeating: 0, count: settings.count)
            phases = Array(repeating: Array(repeating: 0, count: emitters.count), count: settings.count)
        }
        channelSettings = settings
    }

    /// The next `count` samples of every channel.
    public mutating func nextBlocks(count: Int) -> [IQBlock] {
        var blocks: [IQBlock] = []
        blocks.reserveCapacity(channelSettings.count)
        for channel in channelSettings.indices {
            blocks.append(nextBlock(channel: channel, count: count))
        }
        return blocks
    }

    private mutating func nextBlock(channel: Int, count: Int) -> IQBlock {
        let settings = channelSettings[channel]
        let rate = settings.sampleRate
        let start = produced[channel]
        var samples = [Float](repeating: 0, count: 2 * count)

        // Complex Gaussian noise: each of I and Q carries half the power.
        let noise = noiseDBFS + (frontEnd?.gainChangeDB(settings) ?? 0)
        let sigma = (pow(10, noise / 10) / 2).squareRoot()
        dsp_synth_noise(&noiseState, sigma, &samples, count)

        for (index, emitter) in emitters.enumerated() {
            let offset = emitter.offset(center: settings.centerFrequencyHz)
            var heard = dsp_synth_emitter()
            heard.offset_hz = offset
            heard.amplitude = pow(10, (emitter.levelDBFS + (frontEnd?.changeDB(settings, atHz: emitter.frequencyHz) ?? 0)) / 20)
            switch emitter.kind {
            case .carrier:
                break
            case .keyed(let period, let onTime), .pulsed(let period, let onTime):
                heard.period_seconds = period
                heard.on_seconds = onTime
            case .sweep(let width, let period):
                heard.period_seconds = period
                heard.sweep_hz = width
            }
            // The anti-alias filter removes anything outside the sampled band.
            guard abs(offset) - heard.sweep_hz / 2 < rate / 2 else { continue }
            dsp_synth_add(&heard, rate, Int64(start), &phases[channel][index], &samples, count)
        }

        produced[channel] = start + count
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: settings.centerFrequencyHz,
                       startIndex: start, channel: channel)
    }
}

/// A receiver made of software: it behaves like the RSPduo (or any profile
/// it is given), including dual-tuner mode, so the whole app can be run and
/// tested on a machine with no radio, on Linux and in CI.
public final class SimulatedReceiver: ReceiverSource, @unchecked Sendable {
    public enum Pacing: Sendable, Equatable {
        /// Blocks arrive at the sample rate, like a real receiver.
        case realTime
        /// Real time sped up by a factor, for tests.
        case accelerated(Double)
    }

    public let profile: ReceiverProfile
    public let deviceName: String
    public let pacing: Pacing

    // Guarded by `lock`: the stream runs on a background task while the
    // interface calls `apply`.
    private let lock = NSLock()
    private var generator: SimulatedSignalGenerator
    private var currentState: ReceiverState = .idle
    private var task: Task<Void, Never>?
    private var outlet: (any BlockOutlet)?
    private let tagger = StreamTagger()
    /// Blocks that wait for a slow reader before the oldest is lost: 5 s in
    /// real time. Making the samples loads the same processor that reads
    /// them, so a busy computer falls further behind here than with a
    /// real receiver.
    static let backlog = 256
    /// It makes no more samples while this many seconds of them wait to be
    /// taken. So on a computer too slow for the rate its signal runs slow,
    /// where a real receiver would lose samples.
    static let mostWaiting = 0.25

    public init(
        profile: ReceiverProfile = .rspduo, deviceName: String = "Simulated receiver",
        settings: [ReceiverSettings], emitters: [SimulatedEmitter] = SimulatedEmitter.defaultScene,
        noiseDBFS: Double = -60, seed: UInt64 = 1, pacing: Pacing = .realTime
    ) throws {
        try profile.validate(settings)
        self.profile = profile
        self.deviceName = deviceName
        self.pacing = pacing
        generator = SimulatedSignalGenerator(emitters: emitters, channelSettings: settings, noiseDBFS: noiseDBFS, seed: seed,
                                             frontEnd: SimulatedFrontEnd(profile: profile))
        tagger.noteSettings(settings)
    }

    deinit {
        task?.cancel()
        outlet?.finish()
    }

    public var info: SignalSourceInfo {
        let settings = channelSettings.first
        return SignalSourceInfo(name: deviceName, kind: .receiver, sampleRate: settings?.sampleRate ?? 0,
                                centerFrequency: settings?.centerFrequencyHz)
    }

    public var channelSettings: [ReceiverSettings] { lock.withLock { generator.channelSettings } }
    public var state: ReceiverState { lock.withLock { currentState } }

    /// The simulated world, which can be changed while streaming.
    public var emitters: [SimulatedEmitter] {
        get { lock.withLock { generator.emitters } }
        set { lock.withLock { generator.emitters = newValue } }
    }

    public func apply(_ channelSettings: [ReceiverSettings]) throws {
        try profile.validate(channelSettings)
        try lock.withLock {
            if currentState == .closed { throw ReceiverError.closed }
            generator.update(channelSettings)
        }
        tagger.noteSettings(channelSettings)
    }

    public func makeBlockStream() -> AsyncStream<IQBlock> { blockStream(backlog: Self.backlog) }

    public func deliver(to outlet: any BlockOutlet) {
        stop()
        tagger.reset()
        let closed = lock.withLock { currentState == .closed }
        if closed {
            outlet.finish()
            return
        }
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.run(outlet: outlet)
            outlet.finish()
        }
        lock.withLock {
            self.outlet = outlet
            self.task = task
            currentState = .streaming
        }
        outlet.onTermination { task.cancel() }
    }

    public func stop() {
        let (oldTask, oldOutlet) = lock.withLock { () -> (Task<Void, Never>?, (any BlockOutlet)?) in
            if currentState == .streaming { currentState = .idle }
            defer { task = nil; outlet = nil }
            return (task, outlet)
        }
        oldTask?.cancel()
        oldOutlet?.finish()
    }

    public func close() {
        stop()
        lock.withLock { currentState = .closed }
    }

    private func run(outlet: any BlockOutlet) async {
        let speed: Double
        switch pacing {
        case .realTime: speed = 1
        case .accelerated(let factor): speed = max(factor, 1e-3)
        }
        let clock = ContinuousClock()
        var deadline = clock.now
        while !Task.isCancelled {
            // About 20 ms of signal per block, as from the RSPduo driver.
            let (blocks, rate) = lock.withLock { () -> ([IQBlock], Double) in
                let rate = generator.channelSettings.first?.sampleRate ?? 1
                let count = min(max(Int(rate / 50), 256), 1 << 18)
                return (generator.nextBlocks(count: count), rate)
            }
            for var block in blocks {
                block.tags = tagger.tags(channel: block.channel, startIndex: block.startIndex, count: block.count,
                                         centerFrequency: block.centerFrequency, sampleRate: block.sampleRate)
                outlet.yield(block)
            }
            let count = blocks.first?.count ?? 0
            deadline = deadline.advanced(by: .seconds(Double(count) / rate / speed))
            while outlet.secondsWaiting > Self.mostWaiting, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let now = clock.now
            if deadline < now.advanced(by: .milliseconds(-250)) { deadline = now }
            try? await Task.sleep(until: deadline, clock: clock)
        }
    }
}

/// Offers one simulated receiver, always available.
public struct SimulatedReceiverDriver: ReceiverDriver {
    public let name = "Simulated"
    public var profile: ReceiverProfile
    public var emitters: [SimulatedEmitter]

    public init(profile: ReceiverProfile = .rspduo, emitters: [SimulatedEmitter] = SimulatedEmitter.defaultScene) {
        self.profile = profile
        self.emitters = emitters
    }

    public var unavailableReason: String? { nil }

    public func devices() throws -> [ReceiverDeviceInfo] {
        [ReceiverDeviceInfo(id: "simulated-0", driverName: name, name: "Simulated \(profile.name)", profileID: profile.id)]
    }

    public func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        guard device.driverName == name else { throw ReceiverError.deviceNotFound(device.name) }
        return try SimulatedReceiver(profile: profile ?? self.profile, deviceName: device.name, settings: settings, emitters: emitters)
    }
}
