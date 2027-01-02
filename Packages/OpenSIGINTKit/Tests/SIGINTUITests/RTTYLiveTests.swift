// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
import SIGINTCore
@testable import SIGINTOperations
import SIGINTStation
@testable import SIGINTUI
import XCTest

@MainActor
final class RTTYLiveTests: XCTestCase {
    private let rate = 48_000.0, center = 14.09e6, listen = 14.0975e6
    /// The LSB filter: the signal lies below the Listen frequency.
    private let filter = -2_900.0 ... -200.0

    private func noise(_ seconds: Double) -> [Float] {
        var state: UInt32 = 7
        return (0 ..< 2 * Int(seconds * rate)).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
    }

    private func log(_ texts: [(text: String, start: Double)], seconds: Double, format: RTTYFormat = RTTYFormat(), markFromListen: Double = -2_125,
                     shiftAfterSpace: Bool = true, controller: DecoderController) async -> [DecoderPipelineEvent] {
        var settings = DecoderSettings()
        settings.rttyLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, listenFilter: filter, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.decoderID), [RTTYDecoder.liveID])
        XCTAssertEqual(plan.jobs.first?.upperHz ?? 0, listen - 200, accuracy: 1)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        var iq = noise(seconds)
        for t in texts {
            RTTYModulator.add(RTTYModulator.elements(format.code.codes(t.text, shiftAfterSpace: shiftAfterSpace), format: format), to: &iq,
                              sampleRate: rate, markOffsetHz: listen - center + markFromListen, format: format, startTime: t.start) { _, _ in 0.4 }
        }
        var events: [DecoderPipelineEvent] = []
        let chunk = 2 * Int(1.7 * rate)
        for start in stride(from: 0, to: iq.count, by: chunk) {
            events += pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? []
        }
        events += pipeline.finish()
        controller.runner.apply(events)
        return events
    }

    /// The text spans many decode windows: nothing is lost or repeated, and
    /// each line sent is a line in the log.
    func testLinesAsSent() async throws {
        let controller = DecoderController(directory: nil)
        let lines = ["CQ CQ DE K1ABC K1ABC PSE K", "W9XYZ DE K1ABC UR 599 599 NAME IS TEST", "QTH TEST TOWN, RIG IS 5 W"]
        let events = await log([(lines.joined(separator: "\n"), 9)], seconds: 27, controller: controller)
        XCTAssertEqual(controller.entries.map(\.text), lines)
        let entry = try XCTUnwrap(controller.entries.first)
        XCTAssertEqual(entry.frequencyHz, listen - 2_125, accuracy: 4)
        // The first character follows the letters shift.
        XCTAssertEqual(entry.time.timeIntervalSince1970, 1_009 + 7.5 / 45.45, accuracy: 0.05)
        // The same text again, as a looping recording gives it.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.map(\.text), lines)
    }

    /// Weather stations send long runs of figures with one shift at the start.
    func testFiguresLastAcrossWindows() async {
        let controller = DecoderController(directory: nil)
        let text = (0 ..< 22).map { String(10_384 + 2_917 * $0) }.joined(separator: " ")
        _ = await log([(text, 9)], seconds: 32, format: RTTYFormat(baud: 50, shiftHz: 450, reversed: true), markFromListen: -1_900,
                      shiftAfterSpace: false, controller: controller)
        XCTAssertEqual(controller.entries.map(\.text), [text])
    }

    func testAPauseStartsANewLine() async {
        let controller = DecoderController(directory: nil)
        let events = await log([("W9XYZ DE K1ABC K", 9), ("K1ABC DE W9XYZ TU", 16)], seconds: 27, controller: controller)
        XCTAssertEqual(controller.entries.map(\.text), ["W9XYZ DE K1ABC K", "K1ABC DE W9XYZ TU"])
        let heard = events.compactMap { event -> Bool? in
            if case let .window(_, _, _, heard) = event { return heard }
            return nil
        }
        XCTAssertTrue(heard.contains(true))
        XCTAssertEqual(heard.last, false, "nothing sent for the last 7 s")
    }

    /// While the user tunes by ear, the text goes on: no line is broken up,
    /// nothing is lost or repeated, and the count of lines goes on too.
    func testTuningALittleKeepsTheText() async {
        let seconds = 28.0, lines = ["CQ CQ DE K1ABC K1ABC PSE K", "W9XYZ DE K1ABC UR 599 599 NAME IS TEST"]
        var iq = noise(seconds)
        RTTYModulator.add(RTTYModulator.elements(BaudotCode.american.codes(lines.joined(separator: "\n")), format: RTTYFormat()), to: &iq, sampleRate: rate,
                          markOffsetHz: listen - center - 2_125, format: RTTYFormat(), startTime: 9) { _, _ in 0.4 }
        CWModulator.add(CWModulator.marks("CQ CQ DE N0CALL N0CALL K", keying: .init(wordsPerMinute: 25)), to: &iq, sampleRate: rate,
                        offsetHz: listen - center + 60, amplitude: 0.4, startTime: 10)
        var settings = DecoderSettings()
        (settings.rttyLive, settings.cwLive) = (true, true)
        let controller = DecoderController(directory: nil), capture = SourceEngine(rollingSeconds: 40), engine = DecoderEngine()
        let block = Int(rate / 10)
        var plans = 0
        for i in 0 ..< iq.count / 2 / block {
            capture.ingest(IQBlock(samples: Array(iq[(2 * i * block) ..< (2 * (i + 1) * block)]), sampleRate: rate, centerFrequency: center, startIndex: i * block))
            guard i % 7 == 6 else { continue }
            // Tuned by 20 Hz at a time from second 13 to second 20; the clock is read a little late or early.
            let at = Double(i + 1) / 10, moved = 20 * (min(max(at, 13), 20) - 13).rounded(.down)
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: rate / 2, listenHz: listen + moved, listenFilter: filter,
                                           now: 1_000 + at + 0.1 * sin(5 * at))
            if let plan = result.newPlan {
                plans += 1
                controller.runner.applyPlan(plan, goingOn: result.goingOn)
            }
            controller.runner.apply(result.events)
        }
        XCTAssertEqual(plans, 8)
        XCTAssertEqual(controller.entries.filter { $0.decoderID == RTTYDecoder.liveID }.map(\.text), lines)
        XCTAssertEqual(controller.entries.filter { $0.decoderID == CWDecoder.liveID }.map(\.text), ["CQ CQ DE N0CALL N0CALL K"])
        XCTAssertEqual(controller.jobs.map(\.total), [1, 2])
        XCTAssertEqual(controller.jobs.last?.label, "RTTY " + FrequencyLabel.mhz(listen + 140))
    }

    func testStatusAlwaysSaysSomething() async {
        var job = DecodeJobStatus(id: "rtty@14097500", label: "RTTY 14.0975 MHz")
        func say(_ job: DecodeJobStatus) -> String { job.text { _ in "12:00:00" } }
        XCTAssertEqual(say(job), "listening")
        job.lastWindow = Date()
        XCTAssertEqual(say(job), "listening, no pair of RTTY tones found now")
        job.hearsSignal = true
        XCTAssertEqual(say(job), "two-tone signal, but no RTTY text in it now")
        (job.lastCount, job.total) = (9, 1)
        XCTAssertEqual(say(job), "RTTY signal, reading it, 1 line so far")
    }

    func testBandFollowsTheListenFilter() async {
        XCTAssertEqual(DecoderFrequencies.rttyBand(filter: 200 ... 2_900, shiftHz: nil), 200 ... 2_900)
        XCTAssertEqual(DecoderFrequencies.rttyBand(filter: -250 ... 250, shiftHz: nil), -300 ... 300)
        XCTAssertEqual(DecoderFrequencies.rttyBand(filter: -250 ... 250, shiftHz: 850), -600 ... 600)
        XCTAssertEqual(DecoderFrequencies.rttyBand(filter: -90_000 ... 90_000, shiftHz: nil), -1_500 ... 1_500)
    }

    func testSettingsKeepAndOldOnesLoad() async throws {
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"dstarLive": true}"#.utf8))
        XCTAssertFalse(old.rttyLive)
        XCTAssertEqual(old.rtty, RTTYChoice())
        var new = old
        new.rtty = RTTYChoice(baud: 50, shiftHz: 450, reversed: true)
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(new)), new)
    }

    func testATightBox() async {
        let rate = 8_000.0
        var state: UInt32 = 7
        var iq = (0 ..< 2 * Int(6 * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
        RTTYModulator.add(RTTYModulator.elements(BaudotCode.american.codes("CQ DE K1ABC K1ABC K"), format: RTTYFormat()), to: &iq, sampleRate: rate,
                          markOffsetHz: 900, format: RTTYFormat(), startTime: 1) { _, _ in 1 }
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let (outcome, text) = DecodeOnce.decodeBox(registry: registry, decoderID: "rtty", samples: iq, sampleRate: rate, captureCenter: 14.09e6,
                                                          lowerHz: 14_090_720, upperHz: 14_090_910, startTime: nil)
        XCTAssertEqual(outcome.messages.map(\.text), ["CQ DE K1ABC K1ABC K"])
        XCTAssertEqual(text, "RTTY: read 1 message in this box.")
    }

    /// Two tones 850 Hz apart with bits that are no text, as encrypted traffic looks.
    func testTwoTonesWithoutTextAreSaidToBeThat() async {
        let rate = 8_000.0, format = RTTYFormat(baud: 75, shiftHz: 850)
        var state: UInt32 = 9
        func next() -> UInt32 {
            state = state &* 1_664_525 &+ 1_013_904_223
            return state >> 8
        }
        var iq = (0 ..< 2 * Int(6 * rate)).map { _ in Float(next()) / Float(1 << 24) - 0.5 }
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        func look() -> (DecodeOutcome, String) {
            DecodeOnce.decodeBox(registry: registry, decoderID: "rtty", samples: iq, sampleRate: rate, captureCenter: 7.457e6,
                                        lowerHz: 7_456_400, upperHz: 7_457_600, startTime: nil)
        }
        XCTAssertTrue(look().1.hasPrefix("No RTTY found in this box."), look().1)
        let bits = (0 ..< 400).map { _ in (mark: next() & 0x800 == 0, length: 1.0 / 75) }
        RTTYModulator.add(bits, to: &iq, sampleRate: rate, markOffsetHz: 425, format: format, startTime: 0.3) { _, _ in 0.5 }
        let (outcome, text) = look()
        XCTAssertEqual(outcome.messages.map(\.text), [])
        XCTAssertTrue(text.hasPrefix("There is a two-tone (FSK) signal in this box, its tones about 850 Hz apart"), text)
    }
}
#endif
