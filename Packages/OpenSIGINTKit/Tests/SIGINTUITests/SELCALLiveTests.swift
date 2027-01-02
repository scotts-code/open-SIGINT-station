// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// SELCAL calls while they are received, and in a box. The codes are invented.
@MainActor
final class SELCALLiveTests: XCTestCase {
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    private func plan(_ place: DecoderPlace = .usual, center: Double = 8.9e6, rate: Double = 2e6, listen: Double? = nil,
                      band: ClosedRange<Double>? = nil) -> DecoderPlan {
        var settings = DecoderSettings()
        settings.selcalLive = true
        settings.places["selcal"] = place
        return DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, usableHalfWidth: 0.45 * rate, listenHz: listen,
                                listenFilter: 300 ... 2_700, analysisBand: band, registry: registry)
    }

    private func noise(_ seconds: Double, rate: Double, level: Float) -> [Float] {
        var state: UInt32 = 7
        return (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * level
        }
    }

    private func bands(_ plan: DecoderPlan) -> [[Double]] { plan.jobs.map { [$0.lowerHz.rounded(), $0.upperHz.rounded()] } }

    func testWhereItLooks() async {
        let usual = plan()
        XCTAssertEqual(bands(usual), [[8_815_000, 8_965_000]], "the whole route band, wherever Listen is")
        XCTAssertEqual(usual.jobs[0].label, "SELCAL 8.815-8.965 MHz")
        XCTAssertFalse(usual.jobs[0].followsListen)
        XCTAssertEqual(bands(plan(center: 10.7e6)), [[10_005_000, 10_100_000], [11_275_000, 11_400_000]])
        XCTAssertEqual(bands(plan(center: 8.9e6, rate: 100_000)), [[8_855_000, 8_945_000]], "as much as the capture holds")
        XCTAssertEqual(plan(center: 7.2e6, rate: 250_000).notes, ["SELCAL: no aircraft route band is inside the capture. The nearest is 6.525 to 6.685 MHz."])

        let listen = plan(.listen, center: 124e6, listen: 124.1e6)
        XCTAssertEqual(bands(listen), [[124_099_500, 124_102_200]], "the carrier at the dial and the tones above it")
        XCTAssertEqual(listen.jobs[0].label, "SELCAL 124.100 MHz")
        XCTAssertTrue(listen.jobs[0].followsListen)
        XCTAssertTrue(plan(.listen, listen: 7e6).notes[0].contains("move the Listen frequency"))

        XCTAssertEqual(bands(plan(.analysis, band: 8.84e6 ... 8.9e6)), [[8_840_000, 8_900_000]])
        XCTAssertEqual(bands(plan(.analysis, band: 8.846e6 ... 8.849e6)), [[8_845_700, 8_849_300]], "room for the carrier and the tones")
        XCTAssertTrue(plan(.analysis).notes[0].contains("no analysis band is set"))
        XCTAssertTrue(plan(.analysis, band: 8.5e6 ... 8.9e6).notes[0].contains("250 kHz at most"))
        XCTAssertEqual(PlacedDecoder.all.first { $0.id == "selcal" }?.title(of: .listen), "Listen frequency")
    }

    func testTheSwitchIsSaved() async throws {
        var settings = DecoderSettings()
        settings.selcalLive = true
        let read = try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(read.selcalLive && read.anyLive)
        XCTAssertFalse(try JSONDecoder().decode(DecoderSettings.self, from: Data("{}".utf8)).selcalLive)
    }

    func testListenHereAndStatus() async {
        func tab(_ lower: Double, _ upper: Double) -> DecodePanelTab {
            let job = DecodeJobStatus(id: "selcal@1", label: "SELCAL 8.846 MHz", lowerHz: lower, upperHz: upper)
            return DecodePanelTab(id: "selcal", name: "SELCAL", jobs: [job], status: "")
        }
        XCTAssertNil(tab(8.815e6, 8.965e6).listenHz, "a band has no one frequency")
        XCTAssertEqual(tab(8.8455e6, 8.8482e6).listenHz, 8.846e6)
        var status = DecodeJobStatus(id: "selcal@1", label: "SELCAL 8.846 MHz")
        XCTAssertEqual(status.text { _ in "" }, "listening")
        (status.lastWindow, status.total) = (Date(), 1)
        XCTAssertEqual(status.text { _ in "" }, "listening, no call heard now, 1 call so far")
    }

    /// Calls wherever they fall in the windows, each listed once.
    func testLiveCallsAreListedOnce() async throws {
        let rate = 50_000.0, center = 8.88e6
        var iq = noise(26, rate: rate, level: 0.3)
        let calls = [("AB-CD", 1.3, 9_000.0), ("EG-KP", 4.9, 9_000), ("EG-KP", 8.35, 9_000), ("FJ-Z2", 10.0, -14_000), ("HL-QS", 13.8, 9_000),
                     ("BM-RV", 17.45, 9_000), ("DE-FG", 21.2, 9_000)]
        for (code, time, hz) in calls {
            SELCALModulator.add(code, to: &iq, sampleRate: rate, carrierHz: hz, startTime: time, tone: 0.05, carrier: 0.05)
        }
        let plan = plan(center: center, rate: rate)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        var events: [DecoderPipelineEvent] = []
        let chunk = 2 * Int(0.7 * rate)
        for start in stride(from: 0, to: iq.count, by: chunk) {
            events += try XCTUnwrap(pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2))
        }
        events += pipeline.finish()
        let controller = DecoderController(directory: nil)
        controller.runner.applyPlan(plan)
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.map(\.text), calls.map(\.0))
        for (entry, call) in zip(controller.entries, calls) {
            XCTAssertEqual(entry.time.timeIntervalSince1970, 1_000 + call.1, accuracy: 0.2)
            XCTAssertEqual(entry.frequencyHz, center + call.2, accuracy: 2)
        }
        XCTAssertEqual(controller.jobs.first?.total, calls.count)
        // The same again, as after the searched band moved.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.count, calls.count)
    }

    /// A whole route band runs at a low rate. What lies outside it must not fold into it.
    func testAStrongCallOutsideTheBandStaysOutside() async throws {
        let wide = plan()
        XCTAssertEqual(wide.jobs[0].decimation, 8)
        let rate = 500_000.0, center = 8.98e6
        let plan = plan(center: center, rate: rate)
        XCTAssertEqual(bands(plan), [[8_815_000, 8_965_000]])
        XCTAssertEqual(plan.jobs[0].decimation, 2)
        var iq = noise(5, rate: rate, level: 0.2)
        SELCALModulator.add("AB-CD", to: &iq, sampleRate: rate, carrierHz: 8.817e6 - center, startTime: 1.3, tone: 0.03, carrier: 0.03)
        SELCALModulator.add("EF-GH", to: &iq, sampleRate: rate, carrierHz: 9.15e6 - center, startTime: 1.3, tone: 3, carrier: 3)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        let events = try XCTUnwrap(pipeline.ingest(iq, startIndex: 0)) + pipeline.finish()
        let heard = events.flatMap { event -> [String] in
            if case let .decoded(_, list) = event { return list.map(\.text) } else { return [] }
        }
        XCTAssertEqual(heard, ["AB-CD"])
    }

    /// A box around the tones alone is widened to take in the carrier.
    func testInABox() async {
        let rate = 48_000.0, center = 8.85e6
        var iq = noise(4, rate: rate, level: 0.02)
        SELCALModulator.add("CF-JR", to: &iq, sampleRate: rate, carrierHz: -4_000, startTime: 0.8, tone: 0.1, carrier: 0.1)
        func box(_ lower: Double, _ upper: Double) -> (outcome: DecodeOutcome, text: String) {
            DecodeOnce.decodeBox(registry: registry, decoderID: SELCALDecoder.id, samples: iq, sampleRate: rate, captureCenter: center,
                                        lowerHz: lower, upperHz: upper, startTime: 0)
        }
        let found = box(8.8462e6, 8.8477e6)
        XCTAssertEqual(found.text, "SELCAL: read 1 message in this box.")
        guard case let .decoded(messages) = found.outcome else { return XCTFail() }
        XCTAssertEqual(messages.map(\.text), ["CF-JR"])
        XCTAssertTrue(box(8.86e6, 8.863e6).text.contains("both pairs of tones"))
        XCTAssertTrue(DecoderController(directory: nil).selectionDecoders.contains { $0.name == "SELCAL (Aircraft Calls)" })
    }
}
#endif
