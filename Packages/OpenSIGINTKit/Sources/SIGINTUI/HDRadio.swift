// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation) && (os(macOS) || os(Linux))
import Foundation
import Observation
import SIGINTCore
import SIGINTDecode
import SIGINTOperations
import SIGINTStation

/// Live HD Radio on the FM station at the Listen frequency. The decoding is
/// done by nrsc5, which the user installs; the app includes no HD Radio
/// decoder. Off at every launch.
@MainActor
@Observable
public final class HDRadio {
    public enum State: Equatable, Sendable {
        case off
        /// On, but not looking, because of the Listen mode or frequency.
        case paused(String)
        /// On, but nothing is decoded, and why.
        case waiting(String)
        case decoding(stationHz: Double)
    }

    public private(set) var state = State.off
    public private(set) var info = HDRadioInfo()
    /// Listen is playing the station's digital sound now.
    public private(set) var isPlaying = false
    /// The program decoded: 0 is HD1.
    public var program = 0 {
        didSet {
            guard program != oldValue else { return }
            isPlaying = false
            droppedOut = false
        }
    }
    /// Play the program's sound in Listen in place of the FM sound.
    public var playsInListen = true {
        didSet { updateSound() }
    }
    /// The digital sound of this program was heard and then ran out.
    public private(set) var droppedOut = false
    /// Where nrsc5 was found; nil when it is not installed.
    public private(set) var decoder: URL?
    /// Installs nrsc5 when the user asks.
    let installer = HDRadioInstaller()

    @ObservationIgnored weak var station: StationController? {
        didSet {
            updateSound()
            // The menus say whether the add-in is there.
            findDecoder()
        }
    }
    @ObservationIgnored private var engine: HDRadioEngine?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var stationHz: Double?

    /// The app has no HD Radio decoder in it.
    static let needsAddIn = "HD Radio needs an add-in, a separate free program called nrsc5. It is not set up yet."
    /// The switch in the Decode menu.
    var menuTitle: String { decoder == nil ? "Live HD Radio (Needs an Add-In)" : "Live HD Radio" }

    public init() {}

    public var isOn: Bool { state != .off }

    /// Looks for nrsc5 again, after the user installed or chose it.
    public func findDecoder() {
        let found = HDRadioLocator.find(chosen: station?.decoders.settings.nrsc5Path)
        if found != decoder { decoder = found }
    }

    /// Uses the program at `url` as nrsc5; nil goes back to looking for it.
    public func chooseDecoder(_ url: URL?) {
        station?.decoders.settings.nrsc5Path = url?.path
        findDecoder()
    }

    public func setOn(_ on: Bool) {
        guard on != isOn else { return }
        station?.log("Live HD Radio: \(on ? "on" : "off")")
        guard on else {
            loop?.cancel()
            loop = nil
            if let engine { Task { await engine.stop() } }
            engine = nil
            state = .off
            info = HDRadioInfo()
            stationHz = nil
            updateSound()
            return
        }
        findDecoder()
        engine = HDRadioEngine(audio: station?.hdRadioAudio ?? HDRadioAudio())
        state = .waiting("Starting.")
        updateSound()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// The programs to offer: the station's own, and always HD1 and the one chosen.
    var programs: [HDRadioInfo.Program] {
        var list = info.programs
        for number in Set([0, program]) where !list.contains(where: { $0.number == number }) {
            list.append(HDRadioInfo.Program(number: number, type: ""))
        }
        return list.sorted { $0.number < $1.number }
    }

    /// Whether the Listen section has HD Radio controls: on an FM station.
    static func isOffered(_ audio: AudioSettings) -> Bool {
        audio.digital == nil && audio.demod.mode == .wfm && HDRadioEngine.station(near: audio.demod.vfoFrequency) != nil
    }

    /// Why HD Radio has nothing to look for at these Listen settings; nil
    /// on an FM station in WFM.
    static func pauseReason(_ audio: AudioSettings) -> String? {
        guard HDRadioEngine.station(near: audio.demod.vfoFrequency) != nil else {
            return "Not looking for HD: the Listen frequency is outside the FM broadcast band, 87.9 to 107.9 MHz."
        }
        guard isOffered(audio) else { return "Not looking for HD: it needs the WFM mode. It starts again when you pick WFM." }
        return nil
    }

    /// On, but standing aside until the Listen mode or frequency changes.
    var isPaused: Bool {
        if case .paused = state { return true }
        return false
    }

    /// What is heard in Listen and why, for the Listen section.
    var listenStatus: String {
        let name = "HD\(program + 1)"
        if case let .paused(reason) = state { return reason }
        if isPlaying { return "Playing \(name)" + (info.stationName.map { " of \($0)" } ?? "") + "." }
        guard playsInListen else { return "Playing FM. \"Play it in Listen\" is off in the HD Radio tab." }
        switch state {
        case .off, .paused: return "Playing FM."
        case let .waiting(reason): return "Playing FM. " + reason
        case let .decoding(hz):
            if droppedOut { return "Playing FM: the \(name) signal dropped out. It comes back by itself." }
            if info.synchronized { return "Playing FM until \(name) is ready." }
            let station = FrequencyLabel.mhz(hz)
            return info.notFound ? "Playing FM. No HD signal found on \(station)." : "Playing FM. Looking for HD on \(station)…"
        }
    }

    private func updateSound() {
        station?.hdRadioAudio.enabled = isOn && playsInListen
        if !isOn || !playsInListen {
            if isPlaying { isPlaying = false }
            if droppedOut { droppedOut = false }
        }
    }

    func step() async {
        guard let engine else { return }
        if decoder == nil { findDecoder() }
        var startedProgram = program
        var next: State
        var nextInfo = HDRadioInfo()
        if station?.selfTest.isRunning == true {
            await engine.stop()
            next = .paused(SelfTestController.pausedText)
        } else if decoder != nil, let reason = station.flatMap({ Self.pauseReason($0.audio) }) {
            await engine.stop()
            next = .paused(reason)
        } else if let decoder, let station, station.sourceName != nil {
            let listenHz = station.audio.demod.vfoFrequency
            // Another station: its own HD1 first.
            if let hz = HDRadioEngine.station(near: listenHz), hz != stationHz {
                if stationHz != nil, program != 0 { program = 0 }
                stationHz = hz
                isPlaying = false
                droppedOut = false
            }
            startedProgram = program
            // A recording has no receiver filter to stay inside of.
            let width = station.receiver == nil ? station.captureRate : station.usableWidth
            (next, nextInfo) = await engine.step(capture: station.capture, channel: station.displayedChannel, listenHz: listenHz,
                                                 usableHalfWidth: width / 2, policy: station.privacyPolicy, decoder: decoder, program: program)
        } else {
            await engine.stop()
            next = .waiting(decoder == nil ? Self.needsAddIn : "Waiting for a receiver or a recording.")
        }
        // Turned off, or off and on again, while this ran.
        guard self.engine === engine else { return }
        if next != state { state = next }
        if nextInfo != info { info = nextInfo }
        // A program picked meanwhile starts in the next step.
        guard program == startedProgram else { return }
        let playing = station.map { $0.audio.enabled && $0.audio.digital == nil && $0.hdRadioAudio.isPlaying } ?? false
        // Standing aside is not a dropout.
        let dropped = !playing && !isPaused && playsInListen && (isPlaying || droppedOut)
        if dropped != droppedOut { droppedOut = dropped }
        if playing != isPlaying { isPlaying = playing }
    }
}

/// Cuts the station out of the raw IQ buffer, brings it to the rate nrsc5
/// takes, and runs nrsc5.
actor HDRadioEngine {
    /// The digital signal reaches 198 kHz each side of the station.
    static let bandwidthHz = 420_000.0
    /// The slowest rate the station is cut out at, before the resampler.
    static let minimumRate = 500_000.0
    /// The middle of the resampler's edge.
    static let cutoffHz = 245_000.0
    static let descriptor = DecoderDescriptor(id: "hdradio", name: "HD Radio", modes: ["hdradio"], minimumSampleRate: minimumRate,
                                              summary: "HD Radio stations' names, titles and sound, with nrsc5 installed by the user",
                                              allowedBands: [87.6e6 ... 108.2e6], allowedBandsName: "the FM broadcast band")
    /// How long to wait before starting nrsc5 again after it quit.
    static let retryDelay = Duration.seconds(5)
    /// Seconds of signal without a digital one before saying there is none.
    /// A strong one is found in under a second.
    static let searchSeconds = 5.0

    private struct Plan: Equatable {
        var channel: Int
        var centerHz: Double
        var rate: Double
        var stationHz: Double
    }

    private struct Run: Equatable {
        var decoder: URL
        var stationHz: Double
        var program: Int
    }

    private let audio: HDRadioAudio
    private var tap: NarrowbandTap?
    private var resampler: StreamResampler?
    private var plan: Plan?
    private var follower: RingFollower?
    private var sent = 0
    private var process: HDRadioProcess?
    private var run: Run?
    private var info = HDRadioInfo()
    /// Samples given to nrsc5 since it last had the digital signal.
    private var searched = 0
    private var failure: (run: Run, text: String, retry: ContinuousClock.Instant)?

    private let confined: Bool

    /// - Parameter confined: false only in tests (HDRadioProcess).
    init(audio: HDRadioAudio, confined: Bool = true) {
        self.audio = audio
        self.confined = confined
    }

    /// The US FM channel nearest to a frequency; nil outside the FM band.
    static func station(near hz: Double) -> Double? {
        let n = ((hz - 87.9e6) / 0.2e6).rounded()
        return (0 ... 100).contains(n) ? 87.9e6 + n * 0.2e6 : nil
    }

    static func decimation(sampleRate: Double) -> Int? {
        sampleRate >= minimumRate ? Int(sampleRate / minimumRate) : nil
    }

    func stop() {
        process?.stop()
        process = nil
        run = nil
        tap = nil
        info = HDRadioInfo()
        failure = nil
        _ = audio.begin()
    }

    private func wait(_ reason: String) -> (HDRadio.State, HDRadioInfo) {
        if process != nil { stop() }
        return (.waiting(reason), HDRadioInfo())
    }

    func step(capture: SourceEngine, channel: Int, listenHz: Double, usableHalfWidth: Double, policy: PrivacyPolicy, decoder: URL,
              program: Int) -> (HDRadio.State, HDRadioInfo) {
        guard let tuning = capture.tuning(channel: channel) else { return wait("Waiting for samples.") }
        let fc = tuning.centerFrequency, rate = tuning.sampleRate
        guard let stationHz = Self.station(near: listenHz) else {
            return wait("The Listen frequency is outside the FM broadcast band, 87.9 to 107.9 MHz.")
        }
        let lo = stationHz - Self.bandwidthHz / 2, hi = stationHz + Self.bandwidthHz / 2
        if case let .blocked(reasons) = policy.check(Self.descriptor, lowerHz: lo, upperHz: hi) {
            return wait("Not decoded: " + reasons.joined(separator: "; ") + ".")
        }
        guard let d = Self.decimation(sampleRate: rate) else {
            return wait("HD Radio needs a sample rate of at least 0.5 MS/s; 2 MS/s works well.")
        }
        // The digital signal itself, without the filter's margin.
        guard stationHz - 200_000 >= fc - usableHalfWidth, stationHz + 200_000 <= fc + usableHalfWidth else {
            return wait("The receiver does not hear all of \(FrequencyLabel.mhz(stationHz)): HD Radio needs 200 kHz each side of it.")
        }

        let wanted = Run(decoder: decoder, stationHz: stationHz, program: program)
        if let problem = restart(wanted) { return (.waiting(problem), HDRadioInfo()) }
        guard let process else { return wait("Starting.") }

        let now = Plan(channel: channel, centerHz: fc, rate: rate, stationHz: stationHz)
        if tap == nil || plan != now || follower?.engine !== capture {
            follower = RingFollower(engine: capture, tuner: channel, maximumLag: 2, startLag: 0.1, gaps: .silence)
            tap = nil
            plan = now
        }
        while let block = follower?.next(limit: 1 << 20) {
            guard block.centerFrequency == fc, block.sampleRate == rate else {
                // From before the last retune, or from after one that came
                // meanwhile: the next step checks that tuning first.
                tap = nil
                if block.startIndex + block.count > tuning.range.upperBound { break }
                continue
            }
            // The first samples, or some are missing before these.
            if tap?.append(block.samples, startIndex: block.startIndex) != true {
                tap = NarrowbandTap(inputRate: rate, offsetHz: stationHz - fc, bandwidthHz: Self.bandwidthHz, decimation: d, keepSeconds: 3)
                resampler = StreamResampler(inputRate: rate / Double(d), outputRate: HDRadioProcess.sampleRate, cutoff: Self.cutoffHz)
                sent = 0
                tap?.append(block.samples, startIndex: block.startIndex)
            }
            if let tap, let resampler, let (samples, start) = tap.samples(sent ..< tap.outputEnd) {
                sent = start + samples.count / 2
                let out = resampler.process(samples)
                searched += out.count / 2
                // Mac and PC processors are little-endian, as nrsc5 expects.
                if !process.send(out.withUnsafeBytes { Data($0) }), process.isRunning {
                    fail(wanted, "nrsc5 cannot keep up on this computer.")
                    break
                }
            }
            // Samples that came in meanwhile are for the next step.
            if block.startIndex + block.count >= tuning.range.upperBound { break }
        }
        if process.usesTooMuchMemory { fail(wanted, "nrsc5 used too much memory and was stopped.") }
        for line in process.newLines() { info.read(line) }
        if info.synchronized { searched = 0 }
        if Double(searched) >= Self.searchSeconds * HDRadioProcess.sampleRate { info.notFound = true }
        return (.decoding(stationHz: stationHz), info)
    }

    /// Starts nrsc5, or starts it again for another station or program.
    /// Returns why it is not running.
    private func restart(_ wanted: Run) -> String? {
        if let process, run == wanted, !process.isRunning {
            let line = process.lastLine
            fail(wanted, "nrsc5 quit" + (line.isEmpty ? "." : ": " + line))
        }
        if let failure, failure.run == wanted, ContinuousClock.now < failure.retry { return failure.text }
        failure = nil
        guard process == nil || run != wanted else { return nil }
        process?.stop()
        // Another program of the same station keeps what the station said.
        if let run, run.stationHz == wanted.stationHz, run.decoder == wanted.decoder {
            info.title = nil
            info.artist = nil
            info.album = nil
            info.audioKbps = nil
        } else {
            info = HDRadioInfo()
        }
        info.synchronized = false
        info.notFound = false
        searched = 0
        tap = nil
        let audio = audio
        let number = audio.begin()
        do {
            process = try HDRadioProcess(executable: wanted.decoder, program: wanted.program, confined: confined) { audio.add($0, run: number) }
            run = wanted
            return nil
        } catch {
            fail(wanted, "nrsc5 could not be started: \(error.localizedDescription)")
            return failure?.text
        }
    }

    private func fail(_ run: Run, _ text: String) {
        stop()
        failure = (run, text, .now + Self.retryDelay)
    }
}
#endif
