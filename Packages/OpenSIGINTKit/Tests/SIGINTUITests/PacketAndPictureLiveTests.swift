// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
import SIGINTStation
@testable import SIGINTUI
import XCTest

/// APRS packets and SSTV pictures while they are received.
@MainActor
final class PacketAndPictureLiveTests: XCTestCase {
    private func noise(_ seconds: Double, rate: Double, level: Float = 0.2) -> [Float] {
        var state: UInt32 = 7
        return (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * level
        }
    }

    private func plan(_ settings: DecoderSettings, center: Double, rate: Double, listen: Double?, filter: ClosedRange<Double> = -8_000 ... 8_000) -> DecoderPlan {
        DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, listenFilter: filter,
                         registry: .station(keyring: MeshtasticKeyring()))
    }

    private func pipeline(_ plan: DecoderPlan, center: Double, rate: Double) -> DecoderPipeline {
        DecoderPipeline(plan: plan, registry: .station(keyring: MeshtasticKeyring()), centerHz: center, sampleRate: rate,
                        timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
    }

    private func feed(_ iq: [Float], to pipeline: DecoderPipeline, from: Int = 0, rate: Double, piece: Double = 1.1) -> [DecoderPipelineEvent] {
        var events: [DecoderPipelineEvent] = []
        let chunk = 2 * Int(piece * rate)
        for start in stride(from: 2 * from, to: iq.count, by: chunk) {
            events += pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? []
        }
        return events
    }

    // MARK: APRS

    func testAPRSAcrossWindows() async throws {
        let rate = 96_000.0, center = 144.4e6
        var settings = DecoderSettings()
        settings.aprsLive = true
        let plan = plan(settings, center: center, rate: rate, listen: nil)
        XCTAssertEqual(plan.jobs.map(\.label), ["APRS 144.390 MHz"])
        var iq = noise(9, rate: rate)
        func send(_ text: String, at: Double, repeated: Bool = false) {
            let path = [AX25Address(callsign: repeated ? "N0RPT" : "WIDE1", ssid: 1, repeated: repeated)]
            let frame = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), path: path, information: Array(text.utf8))
            APRSModulator.add(frame, to: &iq, sampleRate: rate, offsetHz: -10_000, startTime: at) { _ in 0.5 }
        }
        send(">one", at: 0.8)
        // The same packet from a repeater counts once.
        send(">one", at: 2.0, repeated: true)
        send(">two", at: 3.3)
        send(">three", at: 5.2)
        send(">four", at: 7.9)
        let pipeline = pipeline(plan, center: center, rate: rate)
        let events = feed(iq, to: pipeline, rate: rate) + pipeline.finish()
        let controller = DecoderController(directory: nil)
        controller.runner.applyPlan(plan)
        controller.runner.apply(events)
        let expected = ["one", "two", "three", "four"].map { "N0CALL: status: \"\($0)\"" }
        XCTAssertEqual(controller.entries.map(\.text), expected)
        XCTAssertEqual(controller.jobs.first?.total, 4)
        XCTAssertEqual(try XCTUnwrap(controller.entries.first).time.timeIntervalSince1970, 1_001, accuracy: 0.05)
        // The same again, as a looping recording gives it.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.map(\.text), expected)
    }

    /// Strong or weak, a packet is listed within a second of its end, and once.
    func testPacketIsListedAtOnce() async throws {
        let rate = 48_000.0, center = 144.395e6, seconds = 0.5
        var settings = DecoderSettings()
        settings.aprsLive = true
        for level in [0.5, 0.032] {
            var iq = noise(12, rate: rate)
            for (i, at) in [4.0, 6.6, 9.3].enumerated() {
                let frame = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), path: [], information: Array(">number \(i)".utf8))
                APRSModulator.add(frame, to: &iq, sampleRate: rate, offsetHz: 144.39e6 - center, startTime: at) { _ in level }
            }
            let pipeline = pipeline(plan(settings, center: center, rate: rate, listen: nil), center: center, rate: rate)
            var heard: [String] = []
            for start in stride(from: 0, to: 12, by: seconds) {
                let from = Int(start * rate), to = Int((start + seconds) * rate)
                for case let .decoded(_, list) in try XCTUnwrap(pipeline.ingest(Array(iq[(2 * from) ..< (2 * to)]), startIndex: from)) {
                    for entry in list {
                        let i = heard.count
                        heard.append(entry.text)
                        XCTAssertEqual(entry.fields["weak"] != nil, level < 0.1)
                        XCTAssertLessThan(start + seconds - entry.time.timeIntervalSince1970 + 1_000, 1.8, "packet \(i), level \(level)")
                    }
                }
            }
            heard += pipeline.finish().flatMap { event -> [String] in
                if case let .decoded(_, list) = event { return list.map(\.text) }
                return []
            }
            XCTAssertEqual(heard, (0 ..< 3).map { "N0CALL: status: \"number \($0)\"" }, "level \(level)")
        }
    }

    /// Holds its lane until it is let go.
    private struct StuckDecoder: SignalDecoder {
        let descriptor = DecoderDescriptor(id: RTTYDecoder.liveID, name: "Stuck", modes: ["rtty", "amateur"], minimumSampleRate: 1_000, summary: "")
        let gate: DispatchSemaphore
        func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
            gate.wait()
            gate.signal()
            return []
        }
    }

    private actor Inbox {
        var texts: [String] = []
        func add(_ events: [DecoderPipelineEvent]) {
            for case let .decoded(_, list) in events { texts += list.map(\.text) }
        }
    }

    /// A decoder that takes forever holds up no other one.
    func testSlowDecoderHoldsUpNoOther() async throws {
        let rate = 96_000.0, center = 144.4e6
        var iq = noise(12, rate: rate)
        for (i, at) in [1.0, 9.0].enumerated() {
            let frame = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), path: [], information: Array(">number \(i)".utf8))
            APRSModulator.add(frame, to: &iq, sampleRate: rate, offsetHz: -10_000, startTime: at) { _ in 0.5 }
        }
        let expected = (0 ..< 2).map { "N0CALL: status: \"number \($0)\"" }
        var settings = DecoderSettings()
        (settings.aprsLive, settings.rttyLive) = (true, true)
        let gate = DispatchSemaphore(value: 0), inbox = Inbox()
        let registry = DecoderRegistry(decoders: [APRSDecoder(), StuckDecoder(gate: gate)])
        func step(_ engine: DecoderEngine, _ capture: SourceEngine, _ second: Int, _ deliver: DecoderEngine.Delivery?) async -> DecoderEngine.StepResult {
            await engine.step(capture: capture, channel: 0, settings: settings, registry: registry, usableHalfWidth: rate / 2,
                              listenHz: 144.41e6, listenFilter: 200 ... 2_900, now: 1e9 + Double(second), deliver: deliver)
        }
        func add(_ second: Int, to capture: SourceEngine) {
            let from = second * Int(rate), to = from + Int(rate)
            capture.ingest(IQBlock(samples: Array(iq[(2 * from) ..< (2 * to)]), sampleRate: rate, centerFrequency: center, startIndex: from))
        }
        let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine(maximumBusy: 2)
        for second in 0 ..< 12 {
            add(second, to: capture)
            // By rounds, not by the clock: a few more of them on a slow Mac.
            for _ in 0 ..< 3 {
                let result = await step(engine, capture, second + 1) { await inbox.add($0) }
                if let plan = result.newPlan { XCTAssertEqual(Set(plan.jobs.map(\.decoderID)), [RTTYDecoder.liveID, APRSDecoder.id]) }
            }
        }
        for _ in 0 ..< 3_000 where await inbox.texts.count < 2 {
            _ = await step(engine, capture, 12) { await inbox.add($0) }
            try await Task.sleep(for: .milliseconds(20))
        }
        let texts = await inbox.texts
        XCTAssertEqual(texts, expected)
        gate.signal()

        // One at a time, and waiting for all of them, gives the same.
        let second = SourceEngine(rollingSeconds: 30), single = DecoderEngine(maximumBusy: 1)
        var found: [String] = []
        for i in 0 ..< 12 {
            add(i, to: second)
            for case let .decoded(_, list) in await step(single, second, i + 1, nil).events { found += list.map(\.text) }
        }
        XCTAssertEqual(found, expected)
    }

    /// A recording without clock times that jumps back counts on from the
    /// moment of the jump: what is heard then is listed at the time it is heard.
    func testClockAfterARecordingJumpsBack() async throws {
        let rate = 96_000.0, center = 144.4e6
        var iq = noise(12, rate: rate)
        for (i, at) in [2.0, 9.0].enumerated() {
            let frame = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), path: [], information: Array(">number \(i)".utf8))
            APRSModulator.add(frame, to: &iq, sampleRate: rate, offsetHz: -10_000, startTime: at) { _ in 0.5 }
        }
        var settings = DecoderSettings()
        (settings.aprsLive, settings.cwLive) = (true, true)
        let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine()
        var heard: [Double] = []
        // Ten seconds from second 2, then from second 0 again.
        for (i, second) in (Array(2 ..< 12) + Array(0 ..< 12)).enumerated() {
            let from = second * Int(rate), to = from + Int(rate)
            capture.ingest(IQBlock(samples: Array(iq[(2 * from) ..< (2 * to)]), sampleRate: rate, centerFrequency: center, startIndex: from))
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()), usableHalfWidth: rate / 2,
                                           listenHz: 144.41e6, now: 1_000 + Double(i + 1), isRecording: true)
            for case let .decoded(_, list) in result.events { heard += list.filter { $0.decoderID == APRSDecoder.id }.map { $0.time.timeIntervalSince1970 - 1_000 } }
        }
        // Played 0, 7, 12 and 19 seconds after the start.
        XCTAssertEqual(heard.count, 4, "\(heard)")
        for (time, played) in zip(heard, [0.0, 7, 12, 19]) { XCTAssertEqual(time, played, accuracy: 0.5) }
    }

    func testAPRSChannels() async {
        var settings = DecoderSettings()
        settings.aprsLive = true
        func labels(center: Double, listen: Double?) -> [String] { plan(settings, center: center, rate: 2e6, listen: listen).jobs.map(\.label) }
        XCTAssertEqual(labels(center: 145e6, listen: 145.01e6), ["APRS 144.390 MHz", "APRS 145.825 MHz", "APRS 145.010 MHz"])
        XCTAssertEqual(labels(center: 145e6, listen: 144.391e6), ["APRS 144.390 MHz", "APRS 145.825 MHz"])
        // Not on HF, where packets are sent another way, nor outside the amateur bands.
        XCTAssertEqual(labels(center: 14e6, listen: 14.1e6), [])
        let outside = plan(settings, center: 155e6, rate: 2e6, listen: 155.1e6)
        XCTAssertTrue(outside.jobs.isEmpty)
        XCTAssertEqual(outside.blocked.count, 1)
    }

    // MARK: SSTV

    private func gray(_ value: UInt8) -> DecodedPicture {
        DecodedPicture(width: 320, height: 240, rgb: Data(repeating: value, count: 3 * 320 * 240), rows: 240, isFinished: true)
    }

    func testPictureGrowsAndSurvivesTuning() async throws {
        let rate = 24_000.0, center = 14.245e6, dial = 14.240e6
        var settings = DecoderSettings()
        settings.sstvLive = true
        let first = plan(settings, center: center, rate: rate, listen: dial, filter: 200 ... 2_900)
        XCTAssertEqual(first.jobs.map(\.label), ["SSTV 14.240 MHz"])
        var iq = noise(43, rate: rate)
        SSTVModulator.add(gray(180), mode: "Robot 36", to: &iq, sampleRate: rate, offsetHz: dial - center, path: .upperSideband, startTime: 2) { _ in 0.5 }
        let half = Int(20 * rate), controller = DecoderController(directory: nil)
        let one = pipeline(first, center: center, rate: rate)
        controller.runner.applyPlan(first)
        controller.runner.apply(feed(Array(iq[..<(2 * half)]), to: one, rate: rate))
        XCTAssertEqual(controller.pictures.count, 1)
        let part = try XCTUnwrap(controller.pictures.first)
        XCTAssertFalse(part.picture.isFinished)
        XCTAssertTrue((60 ... 160).contains(part.picture.rows), "\(part.picture.rows)")
        XCTAssertTrue(controller.entries.isEmpty)
        XCTAssertEqual(one.receivingPicture, first.jobs[0])

        // Another decoder turned on: the picture goes on in the new pipeline.
        settings.cwLive = true
        let second = plan(settings, center: center, rate: rate, listen: dial, filter: 200 ... 2_900)
        let two = pipeline(second, center: center, rate: rate)
        controller.runner.applyPlan(second, goingOn: two.goOn(from: one))
        controller.runner.apply(feed(iq, to: two, from: half, rate: rate) + two.finish())
        XCTAssertEqual(controller.pictures.count, 1)
        let whole = try XCTUnwrap(controller.pictures.first)
        XCTAssertTrue(whole.picture.isFinished)
        XCTAssertEqual(whole.picture.rows, 240)
        XCTAssertEqual(whole.mode, "Robot 36")
        XCTAssertEqual(whole.frequencyHz, dial, accuracy: 5)
        XCTAssertEqual(Double(whole.picture.rgb[3 * (120 * 320 + 160)]), 180, accuracy: 12)
        XCTAssertTrue(whole.fileName.hasPrefix("sstv_19700101T0016") && whole.fileName.hasSuffix("_Robot-36.png"), whole.fileName)
        XCTAssertEqual(controller.entries.filter { $0.decoderID == SSTVDecoder.liveID }.map(\.text), [whole.text])
        XCTAssertNil(controller.entries.first?.picture)
        controller.removePicture(whole.id)
        XCTAssertTrue(controller.pictures.isEmpty)
    }

    /// The live loop: Listen moves by 200 Hz in the middle of a picture, and
    /// later the band follows it.
    func testEngineKeepsThePicturesBand() async throws {
        let rate = 24_000.0, center = 14.245e6, dial = 14.240e6
        var iq = noise(48, rate: rate)
        SSTVModulator.add(gray(150), mode: "Robot 36", to: &iq, sampleRate: rate, offsetHz: dial - center, path: .upperSideband, startTime: 2) { _ in 0.5 }
        let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine(), controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.sstvLive = true
        let block = Int(rate)
        for i in 0 ..< iq.count / 2 / block {
            capture.ingest(IQBlock(samples: Array(iq[(2 * i * block) ..< (2 * (i + 1) * block)]), sampleRate: rate, centerFrequency: center, startIndex: i * block))
            if i == 25 {
                settings.cwLive = true
                await engine.planAgain()
            }
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, listenHz: i < 15 ? dial : dial + 200, listenFilter: 200 ... 2_900, now: 1e9 + Double(i + 1))
            if let plan = result.newPlan { controller.runner.applyPlan(plan, goingOn: result.goingOn) }
            controller.runner.apply(result.events)
            if i == 30 { XCTAssertEqual(controller.jobs.map(\.id).sorted(), ["cw@14240200", "sstv@14240000"]) }
        }
        XCTAssertEqual(controller.pictures.map(\.picture.rows), [240])
        XCTAssertEqual(controller.jobs.map(\.id).sorted(), ["cw@14240200", "sstv@14240200"])
    }

    /// A picture on 14.230 MHz is found with Listen beside it, as a real one
    /// was missed once, and is not cut off when Listen moves.
    func testStandardFrequencyIsReadWhereverListenIs() async throws {
        let rate = 24_000.0, center = 14.235e6
        var iq = noise(43, rate: rate)
        SSTVModulator.add(gray(150), mode: "Robot 36", to: &iq, sampleRate: rate, offsetHz: 14.2303e6 - center, path: .upperSideband, startTime: 2) { _ in 0.5 }
        let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine(), controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.sstvLive = true
        let block = Int(rate)
        for i in 0 ..< iq.count / 2 / block {
            capture.ingest(IQBlock(samples: Array(iq[(2 * i * block) ..< (2 * (i + 1) * block)]), sampleRate: rate, centerFrequency: center, startIndex: i * block))
            let listen = i < 10 ? 14.231e6 : i < 20 ? 14.2385e6 : 14.2302e6
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, listenHz: listen, listenFilter: 200 ... 2_900, now: 1e9 + Double(i + 1))
            if let plan = result.newPlan { controller.runner.applyPlan(plan, goingOn: result.goingOn) }
            controller.runner.apply(result.events)
        }
        XCTAssertEqual(controller.pictures.map(\.picture.rows), [240])
        XCTAssertEqual(try XCTUnwrap(controller.pictures.first).frequencyHz, 14.2303e6, accuracy: 10)
    }

    /// A sender 1.2 kHz above 14.230 MHz, with Listen on it: two searches read it, one picture is shown.
    func testPictureInTwoBandsIsShownOnce() async throws {
        let rate = 24_000.0, center = 14.235e6, dial = 14.2312e6
        var settings = DecoderSettings()
        settings.sstvLive = true
        let plan = plan(settings, center: center, rate: rate, listen: dial, filter: 200 ... 2_900)
        XCTAssertEqual(plan.jobs.map(\.id), ["sstv@dial14230000", "sstv@14231200"])
        var iq = noise(43, rate: rate)
        SSTVModulator.add(gray(180), mode: "Robot 36", to: &iq, sampleRate: rate, offsetHz: dial - center, path: .upperSideband, startTime: 2) { _ in 0.5 }
        let pipeline = pipeline(plan, center: center, rate: rate), controller = DecoderController(directory: nil)
        controller.runner.applyPlan(plan)
        let events = feed(iq, to: pipeline, rate: rate) + pipeline.finish()
        let readers = events.compactMap { event -> String? in
            if case let .decoded(id, list) = event, list.first?.picture != nil { return id }
            return nil
        }
        XCTAssertEqual(Set(readers), Set(plan.jobs.map(\.id)))
        controller.runner.apply(events)
        XCTAssertEqual(controller.pictures.map(\.picture.rows), [240])
        XCTAssertEqual(controller.entries.count, 1)
    }

    func testPictureEndsWhenItsJobStops() async throws {
        let controller = DecoderController(directory: nil)
        var part = gray(50)
        (part.rows, part.isFinished) = (80, false)
        let entry = DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: 5), decoderID: SSTVDecoder.liveID, source: "SSTV", frequencyHz: 14.23e6, snrDB: nil,
                                   text: "SSTV picture, Robot 36, 320 x 240, 80 rows so far", fields: ["mode": "Robot 36", "picture": "50"], picture: part)
        controller.runner.apply([.decoded(jobID: "sstv@1", [entry])])
        XCTAssertEqual(controller.pictures.first?.picture.isFinished, false)
        controller.runner.applyPlan(DecoderPlan(jobs: [], blocked: [], notes: []))
        XCTAssertEqual(controller.pictures.first?.picture.isFinished, true)
        XCTAssertEqual(controller.pictures.first?.text, "Part of an SSTV picture, Robot 36, 320 x 240, 80 rows")
    }

    func testPictureInABox() async throws {
        let rate = 24_000.0
        var iq = noise(40, rate: rate)
        SSTVModulator.add(gray(90), mode: "Robot 36", to: &iq, sampleRate: rate, offsetHz: 2_000, path: .upperSideband, startTime: 1) { _ in 0.5 }
        let (outcome, text) = DecodeOnce.decodeBox(registry: .station(keyring: MeshtasticKeyring()), decoderID: SSTVDecoder.id, samples: iq, sampleRate: rate,
                                                          captureCenter: 14.228e6, lowerHz: 14.2312e6, upperHz: 14.2324e6, startTime: nil)
        XCTAssertEqual(outcome.messages.compactMap(\.picture).map(\.rows), [240])
        XCTAssertEqual(text, "SSTV: found 1 picture in this box.")
    }

    func testSSTVChannels() async {
        var settings = DecoderSettings()
        settings.sstvLive = true
        func jobs(_ center: Double, _ listen: Double?, _ filter: ClosedRange<Double>) -> [DecodeJob] {
            plan(settings, center: center, rate: 2e6, listen: listen, filter: filter).jobs
        }
        // On sideband the filter, on FM the whole channel.
        XCTAssertEqual(jobs(14.1e6, 14.1e6, 200 ... 2_900).map { $0.upperHz - $0.lowerHz }, [4_300, 2_700])
        XCTAssertEqual(jobs(144.6e6, 144.5e6, -6_000 ... 6_000).map { $0.upperHz - $0.lowerHz }, [22_000])
        XCTAssertEqual(jobs(146e6, 146.5e6, -6_000 ... 6_000).map(\.label), ["SSTV 145.800 MHz", "SSTV 146.500 MHz"])
        XCTAssertEqual(jobs(146e6, 145.801e6, -6_000 ... 6_000).map(\.label), ["SSTV 145.800 MHz"])
    }

    func testSettingsAndStatus() async throws {
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"cwLive": true}"#.utf8))
        XCTAssertFalse(old.aprsLive || old.sstvLive)
        var new = DecoderSettings()
        new.aprsLive = true
        XCTAssertTrue(new.anyLive && new.onListenFrequency && !new.inListenFilter)
        new.sstvLive = true
        XCTAssertTrue(new.inListenFilter)
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(new)), new)
        var job = DecodeJobStatus(id: "aprs@144390000", label: "APRS 144.390 MHz")
        XCTAssertEqual(job.text { _ in "" }, "listening")
        (job.lastWindow, job.total) = (Date(), 1)
        XCTAssertEqual(job.text { _ in "" }, "listening, no packet heard now, 1 packet so far")
        job = DecodeJobStatus(id: "sstv@space", label: "SSTV 145.800 MHz", lastWindow: Date(), lastCount: 1)
        XCTAssertEqual(job.text { _ in "" }, "receiving a picture")
    }

    func testPicturesBelow28MHzAreLookedForOnSideband() async {
        let fm = -6_250.0 ... 6_250.0
        XCTAssertEqual(DecoderFrequencies.sstvBand(filter: fm, listenHz: 14.230e6), 100 ... 3_000)
        XCTAssertEqual(DecoderFrequencies.sstvBand(filter: fm, listenHz: 3.845e6), -3_000 ... -100)
        XCTAssertEqual(DecoderFrequencies.sstvBand(filter: fm, listenHz: 145.5e6), -11_000 ... 11_000)
        XCTAssertEqual(DecoderFrequencies.sstvBand(filter: 200 ... 2_900, listenHz: 14.230e6), 200 ... 2_900)
    }
}
#endif
