// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTFreeDV
import SIGINTOperations
import SIGINTStation

/// FreeDV digital voice on the Listen frequency, while FreeDV is the Listen
/// mode: speech into Listen, call signs into the Decoders log.
@MainActor
@Observable
public final class FreeDVListener {
    enum State: Equatable, Sendable {
        case off
        /// On, but nothing is decoded, and why.
        case waiting(String)
        case listening(FreeDVStatus)
    }

    private(set) var state = State.off
    /// Play the sideband sound while there is no FreeDV speech.
    public var playsOrdinarySound = false {
        didSet { audio.playsOrdinarySound = playsOrdinarySound }
    }

    /// Where FreeDV is usually heard: dial frequencies, Hz, upper sideband,
    /// from the list in FreeDV 3.0.
    public static let dials: [Double] = [1.867e6, 3.622e6, 3.640e6, 3.690e6, 3.694e6, 3.800e6, 5.3685e6, 5.4035e6, 7.174e6, 7.194e6,
                                         14.236e6, 14.240e6, 18.118e6, 21.313e6, 24.933e6, 28.330e6, 28.720e6]

    /// The sound's way into Listen.
    @ObservationIgnored let audio = FreeDVAudio()
    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private var engine: FreeDVEngine?
    @ObservationIgnored private var loop: Task<Void, Never>?

    init() {}

    /// Starts or stops with the Listen mode.
    func listenChanged() {
        let on = station?.audio.playsFreeDV == true
        guard on != (engine != nil) else { return }
        audio.enabled = on
        guard on else {
            loop?.cancel()
            loop = nil
            engine = nil
            state = .off
            return
        }
        engine = FreeDVEngine(audio: audio)
        state = .waiting("Starting.")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    func step() async {
        guard let engine else { return }
        if station?.selfTest.isRunning == true { return await pauseForSelfTest(engine) }
        guard let station, station.sourceName != nil else {
            if state != .waiting(Self.noSource) { state = .waiting(Self.noSource) }
            await engine.stop()
            return
        }
        // A recording has no receiver filter to stay inside of.
        let width = station.receiver == nil ? station.captureRate : station.usableWidth
        let (next, heard) = await engine.step(capture: station.capture, channel: station.displayedChannel,
                                              dialHz: station.audio.demod.vfoFrequency, usableHalfWidth: width / 2,
                                              policy: station.privacyPolicy, recordingLength: station.fileSource?.recording.sampleCount,
                                              notches: station.notches.decoderBands)
        // Turned off, or off and on again, while this ran.
        guard self.engine === engine else { return }
        if station.selfTest.isRunning { return await pauseForSelfTest(engine) }
        if next != state { state = next }
        for entry in heard { station.decoders.runner.addListened(entry) }
    }

    private func pauseForSelfTest(_ engine: FreeDVEngine) async {
        let paused = State.waiting(SelfTestController.pausedText)
        if state != paused { state = paused }
        await engine.stop()
    }

    private static let noSource = "Waiting for a receiver or a recording."

    /// What is heard now, for the Listen section.
    var statusText: String {
        switch state {
        case .off: return "Off."
        case let .waiting(reason): return reason
        case let .listening(status):
            guard let version = status.version else { return "Listening for a FreeDV signal." }
            let snr = status.snrDB.map { String(format: ", signal to noise %.0f dB", $0) } ?? ""
            let name = "FreeDV \(version == .v2 ? "V2" : "V1")"
            if let call = status.callSign { return "Hearing \(call): \(name)\(snr)." }
            return "Hearing a \(name) signal\(snr). "
                + (version == .v2 ? "Its call sign takes 5 to 15 seconds." : "V1 call signs are not read.")
        }
    }

    /// Where the signal is, once it is locked: "Signal at 14.237500 MHz".
    var placeText: String? {
        guard case let .listening(status) = state, let center = status.centerHz, let dial = station?.audio.demod.vfoFrequency else { return nil }
        return String(format: "Signal centered on %.4f MHz, found by itself.", (dial + center) / 1e6)
    }
}

/// Cuts the FreeDV channel out of the raw I/Q buffer, brings it to the
/// decoder's rate and runs the decoder.
actor FreeDVEngine {
    /// The channel cut out of the capture, Hz: 4 kHz each side of the dial.
    static let bandwidthHz = 8_000.0
    /// The slowest rate it is cut out at, before the resampler.
    static let minimumRate = 20_000.0
    /// The middle of the resampler's edge.
    static let cutoffHz = 3_500.0

    private struct Plan: Equatable {
        var channel: Int
        var centerHz: Double
        var rate: Double
        var dialHz: Double
    }

    private let audio: FreeDVAudio
    private var tap: NarrowbandTap?
    private var resampler: StreamResampler?
    private var decoder: FreeDVDecoder?
    private var plan: Plan?
    /// A plan seen once: a VFO on the move does not restart the decoder at
    /// every step.
    private var next: Plan?
    private var follower: RingFollower?
    /// The sample after the last one read.
    private var read = 0
    private var sent = 0
    /// Start of the decoder's clock on the capture's own count of samples.
    private var origin = 0
    /// The transmission reported last.
    private var told: (start: Double, time: Date)?

    init(audio: FreeDVAudio) { self.audio = audio }

    func stop() {
        tap = nil
        decoder = nil
        plan = nil
        next = nil
        audio.begin()
    }

    private func wait(_ reason: String) -> (FreeDVListener.State, [DecodeLogEntry]) {
        if plan != nil { stop() }
        return (.waiting(reason), [])
    }

    func step(capture: SourceEngine, channel: Int, dialHz: Double, usableHalfWidth: Double,
              policy: PrivacyPolicy, recordingLength: Int? = nil, notches: [NotchBand] = []) -> (FreeDVListener.State, [DecodeLogEntry]) {
        guard let tuning = capture.tuning(channel: channel) else { return wait("Waiting for samples.") }
        let fc = tuning.centerFrequency, rate = tuning.sampleRate
        let lo = dialHz - FreeDVDecoder.halfWidthHz, hi = dialHz + FreeDVDecoder.halfWidthHz
        if case let .blocked(reasons) = policy.check(FreeDVDecoder.descriptor, lowerHz: lo, upperHz: hi) {
            return wait("Not decoded: " + reasons.joined(separator: "; ") + ".")
        }
        guard rate >= Self.minimumRate else { return wait("FreeDV needs a sample rate of at least 20 kS/s.") }
        guard lo >= fc - usableHalfWidth, hi <= fc + usableHalfWidth else {
            return wait("The receiver does not hear all of the channel: FreeDV needs 3 kHz each side of the Listen frequency.")
        }

        var heard: [DecodeLogEntry] = []
        let now = Plan(channel: channel, centerHz: fc, rate: rate, dialHz: dialHz)
        if plan != now {
            guard next == now || plan == nil else {
                next = now
                return (.listening(FreeDVStatus()), [])
            }
            guard start(now) else { return wait("The FreeDV decoder's files are missing from this copy of the app.") }
            follower = nil
        }
        if follower == nil || follower?.engine !== capture {
            follower = RingFollower(engine: capture, tuner: channel, maximumLag: 2, startLag: 0.1, gaps: .silence)
        }
        let placed = notches.map { (band: NotchBand) -> NotchBand in NotchBand(frequency: band.frequency - fc, width: band.width) }
        while let block = follower?.next(limit: 1 << 20) {
            guard block.centerFrequency == fc, block.sampleRate == rate else {
                // From before the last retune, or from after one that came
                // meanwhile: the next step checks that tuning first.
                if block.startIndex + block.count > tuning.range.upperBound { break }
                continue
            }
            if tap?.nextInput.map({ $0 == block.startIndex }) == false {
                // Samples are missing before these: start again.
                guard start(now) else { return wait("The FreeDV decoder could not be started.") }
            }
            tap?.notches = placed
            guard let tap, let resampler, let decoder else { break }
            if tap.nextInput == nil { origin = block.startIndex }
            tap.append(block.samples, startIndex: block.startIndex)
            read = block.startIndex + block.count
            if let (samples, first) = tap.samples(sent ..< tap.outputEnd) {
                sent = first + samples.count / 2
                let output = decoder.process(resampler.process(samples))
                audio.add(output.speech)
                for one in output.transmissions {
                    if one.length != nil { audio.finish() }
                    heard.append(entry(one, dialHz: dialHz, rate: rate, anchor: capture.timeAnchor(channel: channel, near: read),
                                       recordingLength: recordingLength))
                }
            }
            // Samples that came in meanwhile are for the next step.
            if read >= tuning.range.upperBound { break }
        }
        return (.listening(decoder?.status ?? FreeDVStatus()), heard)
    }

    /// Starts afresh with the next samples.
    private func start(_ wanted: Plan) -> Bool {
        audio.begin()
        next = nil
        guard let fresh = FreeDVDecoder(dialHz: wanted.dialHz) else { return false }
        decoder = fresh
        let d = ChannelTap.preferredDecimation(inputRate: wanted.rate, bandwidth: Self.bandwidthHz, minimumRate: Self.minimumRate)
        tap = NarrowbandTap(inputRate: wanted.rate, offsetHz: wanted.dialHz - wanted.centerHz, bandwidthHz: Self.bandwidthHz,
                            decimation: d, keepSeconds: 3)
        resampler = StreamResampler(inputRate: wanted.rate / Double(max(1, d)), outputRate: FreeDVDecoder.inputRate, cutoff: Self.cutoffHz)
        plan = wanted
        told = nil
        sent = 0
        return true
    }

    private func entry(_ one: FreeDVTransmission, dialHz: Double, rate: Double, anchor: TimeAnchor?,
                       recordingLength: Int?) -> DecodeLogEntry {
        let name = "FreeDV \(one.version == .v2 ? "V2" : "V1")"
        var text = one.callSign ?? "Voice, no call sign read"
        if let length = one.length { text += String(format: ", %.0f s", length) }
        var fields = ["version": one.version == .v2 ? "V2" : "V1"]
        fields["callsign"] = one.callSign
        fields["seconds"] = one.length.map { String(format: "%.1f", $0) }
        let began = origin + Int(one.start * rate)
        var time = Date(timeIntervalSinceNow: -Double(read - began) / rate)
        // A recording's signals have the time they were recorded.
        if let anchor, anchor.source == .recording {
            time = Date(timeIntervalSince1970: anchor.recordedTime(ofSample: began, length: recordingLength))
        }
        // The same transmission, told again with its length, keeps its time.
        if let told, told.start == one.start { time = told.time }
        told = (one.start, time)
        return DecodeLogEntry(id: 0, time: time, decoderID: FreeDVDecoder.descriptor.id, source: name,
                              frequencyHz: dialHz + one.centerHz, snrDB: one.snrDB, text: text, fields: fields)
    }
}
#endif
