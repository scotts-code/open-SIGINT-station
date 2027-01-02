// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTOperations
import SIGINTSources
import SIGINTStation
@testable import SIGINTDecode
@testable import SIGINTMesh
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

/// Synthetic FT8 IQ: transmissions at given RF frequencies and start
/// times (seconds from the start of the buffer), in white noise.
enum FT8Scene {
    static func samples(rate: Double, centerHz: Double, duration: Double, signals: [(text: String, rfHz: Double, start: Double)],
                        snrDB: Double = 0) throws -> [Float] {
        var state: UInt64 = 7
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        let n = Int(duration * rate)
        let sigma = (rate / 2500 / 2).squareRoot()
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< 2 * n {
            let u1 = max(uniform(), 1e-12), u2 = uniform()
            iq[i] = Float(sigma * (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2))
        }
        let amplitude = pow(10, snrDB / 20)
        for s in signals {
            let tones = FT8Codec.tones(for: try FT8Message.pack(s.text))
            let w = FT8Modulator.waveform(tones: tones, baseHz: s.rfHz - centerHz, sampleRate: rate, amplitude: amplitude,
                                          startTime: s.start, duration: duration, phase: 1.3)
            for i in 0 ..< 2 * n { iq[i] += w[i] }
        }
        return iq
    }
}

final class DecoderPlanTests: XCTestCase {
    let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    func testStandardFrequenciesInsideTheCapture() {
        var settings = DecoderSettings()
        settings.ft8Live = true
        settings.wsprLive = true
        let plan = DecoderPlan.make(settings: settings, centerHz: 14.1e6, sampleRate: 2e6, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.label), ["FT8 14.074 MHz", "WSPR 14.0956 MHz"])
        let ft8 = plan.jobs[0]
        XCTAssertEqual(ft8.lowerHz, 14.0741e6, accuracy: 1e-3)
        XCTAssertEqual(ft8.upperHz, 14.0771e6, accuracy: 1e-3)
        XCTAssertGreaterThanOrEqual(2e6 / Double(ft8.decimation), 6_400, "FT8 needs 6400 S/s")
        XCTAssertGreaterThanOrEqual(2e6 / Double(plan.jobs[1].decimation), 375)
        XCTAssertTrue(DecoderPlan.make(settings: DecoderSettings(), centerHz: 14.1e6, sampleRate: 2e6, registry: registry).jobs.isEmpty,
                      "everything is off by default")
    }

    func testMeshtasticNeedsAWholeMultipleOfTheBandwidth() {
        var settings = DecoderSettings()
        settings.meshLive = true
        let plan = DecoderPlan.make(settings: settings, centerHz: 906.5e6, sampleRate: 2e6, registry: registry)
        XCTAssertEqual(plan.jobs.count, 1)
        XCTAssertEqual(plan.jobs[0].tapCenterHz, 906.875e6, accuracy: 1, "LongFast default slot 20")
        XCTAssertEqual(plan.jobs[0].decimation, 4)
        let odd = DecoderPlan.make(settings: settings, centerHz: 906.5e6, sampleRate: 2.048e6, registry: registry)
        XCTAssertTrue(odd.jobs.isEmpty)
        XCTAssertTrue(odd.notes.first?.contains("whole multiple") ?? false)
        let away = DecoderPlan.make(settings: settings, centerHz: 915e6, sampleRate: 2e6, registry: registry)
        XCTAssertTrue(away.notes.first?.contains("outside the capture") ?? false)
        XCTAssertEqual(DecoderPlan.meshDecimation(sampleRate: 1e6, bandwidthHz: 250e3), 2)
        XCTAssertEqual(DecoderPlan.meshDecimation(sampleRate: 6e6, bandwidthHz: 250e3), 12)
    }

    func testPrivacyPolicyRefusesBandsBeforeAnyTap() {
        var policy = PrivacyPolicy.usDefault
        policy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 14.0e6, upperHz: 14.08e6, reason: "test"))
        var settings = DecoderSettings()
        settings.ft8Live = true
        settings.wsprLive = true
        let plan = DecoderPlan.make(settings: settings, centerHz: 14.1e6, sampleRate: 2e6,
                                    registry: .station(policy: policy, keyring: MeshtasticKeyring()))
        XCTAssertEqual(plan.jobs.map(\.label), ["WSPR 14.0956 MHz"])
        XCTAssertEqual(plan.blocked.map(\.label), ["FT8 14.074 MHz"])
        var amateur = PrivacyPolicy.usDefault
        amateur.blockedModes.append(BlockedMode(mode: "meshtastic", reason: "test"))
        settings.meshLive = true
        let mesh = DecoderPlan.make(settings: settings, centerHz: 906.5e6, sampleRate: 2e6,
                                    registry: .station(policy: amateur, keyring: MeshtasticKeyring()))
        XCTAssertTrue(mesh.jobs.isEmpty)
        XCTAssertEqual(mesh.blocked.count, 1)
    }

    func testTapIsSeamlessAcrossChunks() throws {
        // A tone 3 kHz above the band center: chunked output must match
        // one pass over everything.
        let rate = 96_000.0, n = 200_000
        var iq = [Float](repeating: 0, count: 2 * n)
        for k in 0 ..< n {
            let p = 2 * Double.pi * 13_000 * Double(k) / rate
            iq[2 * k] = Float(cos(p))
            iq[2 * k + 1] = Float(sin(p))
        }
        func run(_ sizes: [Int]) -> [Float] {
            let tap = NarrowbandTap(inputRate: rate, offsetHz: 10_000, bandwidthHz: 8_000, decimation: 4, keepSeconds: 10)
            var at = 0, i = 0
            while at < n {
                let size = min(sizes[i % sizes.count], n - at)
                XCTAssertTrue(tap.append(Array(iq[(2 * at) ..< (2 * (at + size))]), startIndex: at))
                at += size
                i += 1
            }
            return tap.samples(tap.outputStart ..< tap.outputEnd)?.samples ?? []
        }
        let whole = run([n])
        let chunked = run([1_001, 37_777, 5, 20_000])
        XCTAssertFalse(whole.isEmpty)
        XCTAssertEqual(whole.count, chunked.count)
        var worst: Float = 0
        for i in 0 ..< min(whole.count, chunked.count) { worst = max(worst, abs(whole[i] - chunked[i])) }
        XCTAssertLessThan(worst, 1e-4)
        // The tone is at +3 kHz in the narrowband signal, amplitude ~1.
        let mid = whole.count / 4
        XCTAssertEqual(Double(hypot(whole[mid], whole[mid + 1])), 1, accuracy: 0.02)
    }

    func testFT8SlotsAreDecodedWithUTCTimes() throws {
        let rate = 48_000.0, dial = 14.074e6, center = dial + 10_000
        // Slot boundaries at 15 s and 30 s; signals start 0.5 s into each.
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 32, signals: [
            ("CQ K1ABC FN42", dial + 1_000, 15.5), ("K1ABC W9XYZ -11", dial + 1_800, 15.5), ("W9XYZ K1ABC RR73", dial + 1_000, 30.5),
        ].map { (text: $0.0, rfHz: $0.1, start: $0.2) }) // last one is cut short by the buffer end
        var settings = DecoderSettings()
        settings.ft8Live = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, registry: registry)
        XCTAssertEqual(plan.jobs.count, 1)
        let epoch = 1_800_000_000.0  // a multiple of 15 s
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: epoch, sampleRate: rate))
        var events: [DecoderPipelineEvent] = []
        var at = 0
        let total = iq.count / 2
        while at < total {
            let size = min(48_000 * 3 + 17, total - at)
            events += try XCTUnwrap(pipeline.ingest(Array(iq[(2 * at) ..< (2 * (at + size))]), startIndex: at))
            at += size
        }
        let entries = events.flatMap { e -> [DecodeLogEntry] in if case let .decoded(_, list) = e { return list } else { return [] } }
        XCTAssertEqual(Set(entries.map(\.text)), ["CQ K1ABC FN42", "K1ABC W9XYZ -11"], "the second slot is not complete yet")
        let cq = try XCTUnwrap(entries.first { $0.text == "CQ K1ABC FN42" })
        XCTAssertEqual(cq.time.timeIntervalSince1970, epoch + 15.5, accuracy: 0.2)
        XCTAssertEqual(cq.frequencyHz, dial + 1_000, accuracy: 3.2)
        XCTAssertEqual(cq.source, "FT8 14.074 MHz")
        // The first slot (0-15 s) held only noise: decoded, nothing found.
        let windows = events.filter { if case .window = $0 { return true } else { return false } }
        XCTAssertEqual(windows.count, 2)
    }
}

final class MeshtasticDecoderPipelineTests: XCTestCase {
    func scene() throws -> RenderedScene {
        // Same frames as MeshtasticEndToEndTests: node info and a text on
        // the default LongFast channel, one on a private channel.
        let channel = MeshtasticChannel.defaultChannel(for: .longFast)
        let user = MeshtasticUser(id: "!0000a1b2", longName: "Test Station", shortName: "TST", hardwareModel: 43)
        let nodeInfo = MeshtasticDecoder.encode(
            header: .init(destination: .broadcast, sender: MeshtasticNodeID(0x0000_A1B2), packetID: 0x0001_0001, hopLimit: 3, hopStart: 3,
                          channelHash: channel.hash),
            data: MeshtasticData(port: .nodeInfo, payload: user.protobuf), channel: channel)
        let text = MeshtasticDecoder.encode(
            header: .init(destination: .broadcast, sender: MeshtasticNodeID(0x0000_C3D4), packetID: 0x0001_0002, hopLimit: 1, hopStart: 3,
                          channelHash: channel.hash),
            data: MeshtasticData(port: .textMessage, payload: Array("synthetic hello".utf8)), channel: channel)
        let frames = [nodeInfo, text].map { $0.map { String(format: "%02x", $0) }.joined() }
        let preset = MeshtasticPreset.longFast
        let scene = SynthScene(sampleRate: 1_000_000, centerFrequencyHz: 906_750_000, duration: 4.0, seed: 21, noisePowerDBFS: -40, emitters: [
            .lora(LoRaSpec(id: "mesh", label: "Meshtastic LongFast", offsetHz: 125_000 + 1_200, level: .snr(-3),
                           bandwidthHz: preset.bandwidthHz, spreadingFactor: preset.spreadingFactor, preambleSymbols: 16,
                           syncWord: Int(MeshtasticPreset.syncWord), frames: frames, codingRate: 5,
                           packetInterval: 1.6, firstPacketTime: 0.3)),
        ])
        return try SynthRenderer.render(scene)
    }

    func decode(keyring: MeshtasticKeyring, chunk: Int) throws -> [DecodeLogEntry] {
        let rendered = try scene()
        var settings = DecoderSettings()
        settings.meshLive = true
        let registry = DecoderRegistry.station(keyring: keyring)
        let plan = DecoderPlan.make(settings: settings, centerHz: 906_750_000, sampleRate: 1e6, registry: registry)
        XCTAssertEqual(plan.jobs.count, 1)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: 906_750_000, sampleRate: 1e6,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 0, sampleRate: 1e6))
        var events: [DecoderPipelineEvent] = []
        let samples = rendered.samples, total = samples.count / 2
        var at = 0
        while at < total {
            let size = min(chunk, total - at)
            events += try XCTUnwrap(pipeline.ingest(Array(samples[(2 * at) ..< (2 * (at + size))]), startIndex: at))
            at += size
        }
        events += pipeline.finish()
        return events.flatMap { e -> [DecodeLogEntry] in if case let .decoded(_, list) = e { return list } else { return [] } }
    }

    func testMemberChannelIsReadOnceEach() throws {
        let entries = try decode(keyring: MeshtasticKeyring(channels: [.defaultChannel(for: .longFast)]), chunk: 250_000)
        XCTAssertEqual(entries.count, 2, "each packet once, despite overlapping windows: \(entries.map(\.text))")
        XCTAssertEqual(Set(entries.compactMap { $0.fields["sender"] }), ["!0000a1b2", "!0000c3d4"])
        XCTAssertTrue(entries.contains { $0.fields["message"] == "synthetic hello" })
        XCTAssertTrue(entries.contains { $0.fields["longName"] == "Test Station" })
        for e in entries { XCTAssertEqual(e.frequencyHz, 906_876_200, accuracy: 80) }
    }

    func testEmptyKeyringReadsHeadersOnly() throws {
        let entries = try decode(keyring: MeshtasticKeyring(), chunk: 333_333)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy { $0.fields["status"] == "notMember" })
        XCTAssertFalse(entries.contains { $0.text.contains("synthetic hello") })
    }
}

/// The controller: settings, channel keys, the live loop over the raw IQ
/// buffer, recordings and Flipper imports. All tests are async: Linux test
/// discovery needs a @MainActor class to be all sync or all async.
@MainActor
final class DecoderControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSettingsAndChannelsAreSaved() async throws {
        let controller = DecoderController(directory: directory)
        XCTAssertFalse(controller.settings.anyLive)
        XCTAssertTrue(controller.meshChannels.isEmpty, "nothing is decrypted until the user adds a channel")
        XCTAssertNotNil(controller.addMeshChannel(name: "Bad", psk: "not base64!"))
        controller.addDefaultMeshChannel(.longFast)
        controller.settings.meshPresets = [.longFast, .mediumFast]
        controller.settings.meshLive = true
        controller.settings.meshLive = false
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("mesh-channels.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let again = DecoderController(directory: directory)
        XCTAssertEqual(again.meshChannels, [MeshChannelSetting(name: "LongFast", psk: "AQ==")])
        XCTAssertEqual(again.keyring.channels.first?.hash, MeshtasticChannel.defaultChannel(for: .longFast).hash)
        XCTAssertEqual(again.settings.meshPresets, [.longFast, .mediumFast])
        again.removeMeshChannel(again.meshChannels[0])
        XCTAssertTrue(DecoderController(directory: directory).meshChannels.isEmpty)
    }

    func testLiveEngineDecodesFromTheRawBuffer() async throws {
        let rate = 48_000.0, dial = 7.074e6, center = dial + 5_000
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 16, signals: [
            (text: "CQ K1ABC FN42", rfHz: dial + 1_500, start: 1.5),
        ])
        let capture = SourceEngine(rollingSeconds: 30)
        let block = 4_800
        var at = 0
        while at < iq.count / 2 {
            let size = min(block, iq.count / 2 - at)
            capture.ingest(IQBlock(samples: Array(iq[(2 * at) ..< (2 * (at + size))]), sampleRate: rate, centerFrequency: center, startIndex: at))
            at += size
        }
        var settings = DecoderSettings()
        settings.ft8Live = true
        let engine = DecoderEngine()
        // The newest sample is 15.0 s after a slot start at index 1 s.
        let slot = 1_800_000_000.0
        let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                       usableHalfWidth: nil, now: slot + 15)
        XCTAssertEqual(result.newPlan?.jobs.map(\.label), ["FT8 7.074 MHz"])
        let controller = DecoderController(directory: nil)
        controller.runner.apply(result.events)
        XCTAssertEqual(controller.entries.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(controller.entries.first?.time.timeIntervalSince1970 ?? 0, slot + 0.5, accuracy: 0.2)
        XCTAssertTrue(controller.csv().contains("\"CQ K1ABC FN42\""))
    }

    /// FT8 has nothing to do with the Listen frequency, but the decoders that
    /// follow it share the live loop: every move read the last slot again.
    func testMovingListenDoesNotRepeatFT8() async throws {
        let rate = 48_000.0, dial = 7.074e6, center = dial + 5_000, slot = 1_800_000_000.0
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 36, signals: [
            (text: "CQ K1ABC FN42", rfHz: dial + 1_500, start: 1.5), (text: "K1ABC W9XYZ EN37", rfHz: dial + 900, start: 16.5),
        ])
        let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine(), controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        (settings.ft8Live, settings.cwLive) = (true, true)
        let block = Int(rate / 2)
        var read: [String] = []
        for i in 0 ..< iq.count / 2 / block {
            capture.ingest(IQBlock(samples: Array(iq[(2 * i * block) ..< (2 * (i + 1) * block)]), sampleRate: rate, centerFrequency: center, startIndex: i * block))
            // Listen moves by 1 kHz every 2 s; a slot starts at second 1.
            // Turning another decoder on starts all of them again, but nothing is listed twice.
            if i == 62 {
                XCTAssertEqual(controller.jobs.first { $0.label.hasPrefix("FT8") }?.total, 2, "moving Listen keeps the count")
                await engine.reset()
            }
            let at = Double(i + 1) / 2, listen = center + 1_000 * (at / 2).rounded(.down)
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, listenHz: listen, now: slot - 1 + at)
            if let plan = result.newPlan { controller.runner.applyPlan(plan, goingOn: result.goingOn) }
            controller.runner.apply(result.events)
            for case let .decoded(_, list) in result.events { read += list.filter { $0.decoderID == "ft8" }.map(\.text) }
        }
        XCTAssertEqual(read, ["CQ K1ABC FN42", "K1ABC W9XYZ EN37", "K1ABC W9XYZ EN37"], "once, and once more after the reset")
        let ft8 = controller.entries.filter { $0.decoderID == "ft8" }
        XCTAssertEqual(ft8.map(\.text), ["CQ K1ABC FN42", "K1ABC W9XYZ EN37"])
    }

    /// FT8 looks back a slot. Right after a retune that lies on the old
    /// tuning, and the decoders were planned again at every step until it
    /// no longer did.
    func testARetuneStartsTheDecodersOnce() async throws {
        let rate = 48_000.0, dial = 7.074e6, center = dial + 5_000, slot = 1_800_000_000.0
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 17, signals: [(text: "CQ K1ABC FN42", rfHz: dial + 1_500, start: 1.5)])
        let capture = SourceEngine(rollingSeconds: 60), engine = DecoderEngine(), controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.ft8Live = true
        let block = Int(rate), before = 20
        var plans = 0
        for i in 0 ..< before + 17 {
            let old = i < before, from = 2 * block * (i - before)
            capture.ingest(IQBlock(samples: old ? [Float](repeating: 0, count: 2 * block) : Array(iq[from ..< from + 2 * block]), sampleRate: rate,
                                   centerFrequency: old ? center + 10_000 : center, startIndex: i * block))
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, now: slot - 1 + Double(i - before + 1))
            if result.newPlan != nil { plans += 1 }
            controller.runner.apply(result.events)
        }
        XCTAssertEqual(plans, 2, "one for each tuning")
        XCTAssertEqual(controller.entries.map(\.text), ["CQ K1ABC FN42"])
    }

    /// WSPR looks back two minutes, further than the live loop may lag.
    func testALongBufferDoesNotStopTheLiveLoop() async throws {
        let rate = 48_000.0, dial = 7.074e6, center = dial - 17_000, slot = 1_800_000_000.0
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 40, signals: [(text: "CQ K1ABC FN42", rfHz: dial + 1_500, start: 25.5)])
        let capture = SourceEngine(rollingSeconds: 60), engine = DecoderEngine(), controller = DecoderController(directory: nil)
        capture.ingest(IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0))
        var settings = DecoderSettings()
        (settings.ft8Live, settings.wsprLive) = (true, true)
        let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                       usableHalfWidth: rate / 2, now: slot + 15)
        XCTAssertEqual(result.newPlan?.jobs.map(\.decoderID), ["ft8", "wspr"])
        controller.runner.apply(result.events)
        XCTAssertEqual(controller.entries.map(\.text), ["CQ K1ABC FN42"])
    }

    /// Plays `iq` round and round into the live engine, as a looping recording does.
    private func play(_ iq: [Float], rate: Double, center: Double, listenHz: Double, seconds: Double, startTime: Double,
                      into controller: DecoderController) async -> [DecoderPipelineEvent] {
        let capture = SourceEngine(rollingSeconds: 30)
        let engine = DecoderEngine()
        var settings = DecoderSettings()
        settings.dstarLive = true
        let block = Int(rate / 50), length = iq.count / 2
        var all: [DecoderPipelineEvent] = [], at = 0
        while Double(at) < seconds * rate {
            let inFile = at % length
            let size = min(block, length - inFile)
            var piece = IQBlock(samples: Array(iq[(2 * inFile) ..< (2 * (inFile + size))]), sampleRate: rate, centerFrequency: center, startIndex: at)
            if inFile == 0, let anchor = FileSource.recordingAnchor(startDate: Date(timeIntervalSince1970: startTime), sampleRate: rate, offset: at) {
                piece.tags = [StreamTag(sampleIndex: at, .streamStart), StreamTag(sampleIndex: at, .time(anchor))]
            }
            capture.ingest(piece)
            at += size
            guard at / Int(rate) != (at - size) / Int(rate) else { continue }
            // Wall clock at a standstill: only the recording's own time counts.
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, listenHz: listenHz, now: 2_000_000_000, isRecording: true)
            controller.runner.apply(result.events)
            all += result.events
        }
        return all
    }

    func testLiveDStarReadsAPlayedRecordingOnceAtItsOwnTime() async throws {
        let rate = 48_000.0, center = 145.6e6
        let header = DStarHeader(caller: "N0CALL", callerNote: "TEST", called: "CQCQCQ")
        let iq = DStarModulator.waveform(header: header, message: "HELLO FROM THE TEST", superframes: 1, offsetHz: 10_000, sampleRate: rate, startTime: 0.5,
                                         duration: 4)
        let controller = DecoderController(directory: nil)
        let events = await play(iq, rate: rate, center: center, listenHz: center + 10_500, seconds: 10, startTime: 1_800_000_000, into: controller)
        XCTAssertEqual(controller.entries.map(\.text), ["N0CALL/TEST to CQCQCQ, direct", "N0CALL: \"HELLO FROM THE TEST\""])
        XCTAssertEqual(controller.entries.first?.time.timeIntervalSince1970 ?? 0, 1_800_000_000.5, accuracy: 0.05)
        let heard = events.compactMap { event -> Bool? in
            if case let .window(_, _, _, heard) = event { return heard }
            return nil
        }
        XCTAssertTrue(heard.contains(true))
        XCTAssertTrue(heard.contains(false), "the gap between two rounds")
    }

    func testTheSecondRoundOfARecordingHasTheSameTimes() {
        let anchor = TimeAnchor(sampleIndex: 5_000, time: 1_800_000_000, sampleRate: 1_000, uncertainty: 1, source: .recording)
        func time(_ index: Int, _ length: Int?) -> Double {
            anchor.recordedTime(ofSample: index, length: length) - 1_800_000_000
        }
        XCTAssertEqual(time(5_700, 5_000), 0.7, accuracy: 1e-6)
        XCTAssertEqual(time(10_700, 5_000), 0.7, accuracy: 1e-6)
        XCTAssertEqual(time(10_700, nil), 5.7, accuracy: 1e-6)
    }

    /// A box drawn over the point where a looping recording starts again.
    func testABoxOverTwoRoundsOfARecordingCountsATransmissionOnce() async throws {
        let rate = 48_000.0, center = 145.6e6
        let iq = DStarModulator.waveform(header: DStarHeader(caller: "N0CALL"), superframes: 1, repeatsHeader: false, sampleRate: rate,
                                         startTime: 0.3, duration: 1.2)
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        let writer = try SigMFWriter(baseURL: directory.appendingPathComponent("loop"), sampleRate: rate, centerFrequency: center, startDate: started)
        try writer.append(iq)
        _ = try writer.finish()
        let controller = StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 512,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        defer { controller.close() }
        controller.openRecording(url: directory.appendingPathComponent("loop.sigmf-meta"))
        controller.fileSource?.loops = true
        let deadline = Date().addingTimeInterval(30)
        while (controller.displayHistory.newest?.sampleIndex ?? 0) < 2 * iq.count / 2 {
            guard Date() < deadline else { return XCTFail("the recording did not loop") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let oldest = try XCTUnwrap(controller.displayHistory.oldestNumber), newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        controller.selectRegion(fromLine: newest, toLine: oldest, frequencies: center - 6_250, center + 6_250)
        let decoders = controller.decoders
        await decoders.decodeSelection(decoderID: "dstar")
        XCTAssertEqual(decoders.entries.map(\.text), ["N0CALL to CQCQCQ, direct"], decoders.lastResult ?? "")
        XCTAssertEqual(decoders.entries.first?.time.timeIntervalSince(started) ?? 0, 0.31, accuracy: 0.05)
        XCTAssertTrue(decoders.lastResult?.hasPrefix("D-STAR: read 1 message in this box. The recording starts again") ?? false,
                      decoders.lastResult ?? "")
        // The same beside the box, until the box goes.
        let box = try XCTUnwrap(controller.activeSelection?.id), result = try XCTUnwrap(decoders.boxResults[box])
        XCTAssertFalse(result.isRunning)
        XCTAssertEqual(result.summary, decoders.lastResult)
        XCTAssertEqual(result.lines.map(\.text), ["N0CALL to CQCQCQ, direct"])
        controller.removeSelection(id: box)
        XCTAssertTrue(decoders.boxResults.isEmpty)
        // What can run on a recording: not the ones that go by the clock.
        controller.audio.demod.vfoFrequency = center
        XCTAssertEqual(decoders.offers.first { $0.id == "dstar" }?.place, "at the Listen frequency")
        XCTAssertNil(decoders.offers.first { $0.id == "ft8" }?.place)
    }

    func testEveryDecodeSaysHowItWent() async {
        func text(_ outcome: DecodeOutcome, _ id: String = "dstar", _ name: String = "D-STAR", hears: Bool = false) -> String {
            DecodeOnce.resultText(outcome, decoderID: id, name: name, hearsSignal: hears)
        }
        XCTAssertTrue(text(.decoded([])).hasPrefix("No D-STAR found in this box."))
        XCTAssertTrue(text(.decoded([]), hears: true).contains("too weak"))
        XCTAssertTrue(text(.decoded([]), "ft8", "FT8").contains("15-second"))
        // An inspector's cut can have too low a rate for a decoder.
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        for (id, name) in [("dstar", "D-STAR"), ("meshtastic-LongFast", "Meshtastic LongFast")] {
            let low = DecodeOnce.decodeBox(registry: registry, decoderID: id, samples: [Float](repeating: 0, count: 16_000), sampleRate: 8_000,
                                                  captureCenter: 145.6e6, lowerHz: 145.598e6, upperHz: 145.602e6, startTime: nil)
            XCTAssertTrue(low.text.hasPrefix("\(name) could not look: it needs a sample rate"), low.text)
        }
        XCTAssertTrue(text(.blocked(reasons: ["test"])).contains("not allowed here: test"))

        var job = DecodeJobStatus(id: "dstar@1", label: "D-STAR")
        func say(_ job: DecodeJobStatus) -> String { job.text { _ in "12:00:00" } }
        XCTAssertEqual(say(job), "listening")
        job.lastWindow = Date()
        XCTAssertEqual(say(job), "listening, no D-STAR signal now")
        job.hearsSignal = true
        XCTAssertEqual(say(job), "D-STAR signal, nothing readable in it yet")
        (job.lastCount, job.total) = (1, 1)
        XCTAssertEqual(say(job), "D-STAR signal, reading it, 1 listed")
    }

    func testRecordingDecode() async throws {
        let rate = 48_000.0, dial = 10.136e6, center = dial + 3_000
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 15, signals: [
            (text: "CQ W9XYZ EN52", rfHz: dial + 900, start: 0.5),
        ])
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let writer = try SigMFWriter(baseURL: directory.appendingPathComponent("ft8"), sampleRate: rate, centerFrequency: center, startDate: start)
        try writer.append(iq)
        _ = try writer.finish()
        let controller = DecoderController(directory: nil)
        controller.decodeRecording(url: directory.appendingPathComponent("ft8.sigmf-meta"))
        for _ in 0 ..< 600 where controller.isDecodingRecording { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(controller.isDecodingRecording)
        XCTAssertEqual(controller.entries.map(\.text), ["CQ W9XYZ EN52"], controller.lastResult ?? "")
        XCTAssertEqual(controller.entries.first?.source, "ft8")
        XCTAssertEqual(controller.entries.first?.time.timeIntervalSince1970 ?? 0, 1_800_000_000.5, accuracy: 0.2)
        XCTAssertTrue(controller.lastResult?.contains("FT8 10.136 MHz") ?? false)
    }

    func testFlipperImportListsAccessPointsOnly() async throws {
        let log = """
        -48 Ch: 6 02:00:00:00:00:01 ESSID: TestNet
        -70 Ch: 11 02:00:00:00:00:02 ESSID: Other
        """
        let url = directory.appendingPathComponent("marauder.log")
        try log.write(to: url, atomically: true, encoding: .utf8)
        let controller = DecoderController(directory: nil)
        controller.importFlipper(url: url)
        XCTAssertEqual(controller.tab, "wifi")
        XCTAssertEqual(controller.wifi?.fileName, "marauder.log")
        XCTAssertEqual(controller.wifi?.survey.accessPoints.count ?? 0, 2, controller.lastResult ?? "")
    }
}
#endif
