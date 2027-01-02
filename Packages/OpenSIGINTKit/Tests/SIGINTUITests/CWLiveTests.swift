// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

@MainActor
final class CWLiveTests: XCTestCase {
    private let rate = 48_000.0, center = 7.04e6, listen = 7.03e6

    /// Text keyed on the Listen frequency, through the live pipeline into the log.
    private func log(_ texts: [(text: String, wpm: Double, start: Double)], seconds: Double, offsetHz: Double = 60,
                     controller: DecoderController) async -> [DecoderPipelineEvent] {
        var settings = DecoderSettings()
        settings.cwLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.label), ["CW 7.030 MHz"])
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        var state: UInt32 = 7
        var iq = (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
        for t in texts {
            CWModulator.add(CWModulator.marks(t.text, keying: .init(wordsPerMinute: t.wpm)), to: &iq, sampleRate: rate,
                            offsetHz: listen - center + offsetHz, amplitude: 0.4, startTime: t.start)
        }
        var events: [DecoderPipelineEvent] = []
        let chunk = 2 * Int(2.6 * rate)
        for start in stride(from: 0, to: iq.count, by: chunk) {
            events += pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? []
        }
        events += pipeline.finish()
        controller.runner.jobs = plan.jobs.map { DecodeJobStatus(id: $0.id, label: $0.label) }
        controller.runner.apply(events)
        return events
    }

    /// The text spans many decode windows: nothing is lost or repeated.
    func testLongTextGrowsOnOneLine() async throws {
        let controller = DecoderController(directory: nil)
        let text = "CQ CQ CQ DE K1ABC K1ABC PSE K QTH IS TEST TOWN ES RIG HR IS QRP 5 W"
        _ = await log([(text, 20, 9.5)], seconds: 46, controller: controller)
        XCTAssertEqual(controller.entries.map(\.text), [text])
        let entry = try XCTUnwrap(controller.entries.first)
        XCTAssertEqual(entry.time.timeIntervalSince1970, 1_009.5, accuracy: 0.1)
        XCTAssertEqual(entry.frequencyHz, listen + 60, accuracy: 2)
        XCTAssertEqual(controller.jobs.first?.total, 1, "counts lines, not characters")
    }

    func testAPauseStartsANewLineAndSpeedsMayDiffer() async {
        let controller = DecoderController(directory: nil)
        let events = await log([("W9XYZ DE K1ABC KN", 15, 9.5), ("K1ABC DE W9XYZ R TU", 28, 32)], seconds: 62, controller: controller)
        XCTAssertEqual(controller.entries.map(\.text), ["W9XYZ DE K1ABC KN", "K1ABC DE W9XYZ R TU"])
        // The same text again, as a looping recording gives it.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.count, 2)
        XCTAssertEqual(controller.entries.last?.text, "K1ABC DE W9XYZ R TU")
        let heard = events.compactMap { event -> Bool? in
            if case let .window(_, _, _, heard) = event { return heard }
            return nil
        }
        XCTAssertTrue(heard.contains(true))
        XCTAssertEqual(heard.last, false, "nothing sent for the last 15 s")
    }

    func testStatusAlwaysSaysSomething() async {
        var job = DecodeJobStatus(id: "cw@7030000", label: "CW 7.030 MHz")
        func say(_ job: DecodeJobStatus) -> String { job.text { _ in "12:00:00" } }
        XCTAssertEqual(say(job), "listening")
        job.lastWindow = Date()
        XCTAssertEqual(say(job), "listening, no Morse found now")
        (job.hearsSignal, job.total) = (true, 12)
        XCTAssertEqual(say(job), "Morse signal, reading it, 12 lines so far")
    }

    func testOffUntilTurnedOnAndOldSettingsLoad() async throws {
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"dstarLive": true}"#.utf8))
        XCTAssertFalse(old.cwLive)
        XCTAssertTrue(old.onListenFrequency)
    }

    func testATightBoxAroundOneSignal() async {
        let rate = 8_000.0
        var iq = [Float](repeating: 0, count: 2 * Int(16 * rate))
        for i in iq.indices { iq[i] = Float((i * 7_919 + i / 3) % 101) / 101 - 0.5 }
        CWModulator.add(CWModulator.marks("CQ DE K1ABC", keying: .init()), to: &iq, sampleRate: rate, offsetHz: 900, amplitude: 1, startTime: 1)
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let (outcome, text) = DecodeOnce.decodeBox(registry: registry, decoderID: "cw", samples: iq, sampleRate: rate, captureCenter: 7.03e6,
                                                          lowerHz: 7_030_880, upperHz: 7_030_920, startTime: nil)
        XCTAssertEqual(outcome.messages.map(\.text), ["CQ DE K1ABC"])
        XCTAssertEqual(text, "CW (Morse): read 1 message in this box.")
    }
}
#endif
