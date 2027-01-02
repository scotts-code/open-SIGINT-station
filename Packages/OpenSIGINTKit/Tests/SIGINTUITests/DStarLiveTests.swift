// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
import SIGINTOperations
@testable import SIGINTUI
import XCTest

final class DStarPlanTests: XCTestCase {
    private var settings: DecoderSettings {
        var s = DecoderSettings()
        s.dstarLive = true
        return s
    }

    func testDecodesOnTheListenFrequency() {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: 146e6, sampleRate: 2e6, listenHz: 145.67e6, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.label), ["D-STAR 145.670 MHz"])
        XCTAssertEqual(plan.jobs[0].upperHz - plan.jobs[0].lowerHz, 12_500, accuracy: 1e-3)
        let away = DecoderPlan.make(settings: settings, centerHz: 146e6, sampleRate: 2e6, listenHz: 147.67e6, registry: registry)
        XCTAssertTrue(away.jobs.isEmpty)
        XCTAssertTrue(away.notes.first?.contains("outside the capture") ?? false)
    }

    func testMARSAndCAPBandsNeedTheSwitch() {
        func plan(_ on: Bool) -> DecoderPlan {
            let registry = DecoderRegistry.station(keyring: MeshtasticKeyring(), marsAndCAP: on)
            return DecoderPlan.make(settings: settings, centerHz: 143.5e6, sampleRate: 2e6, listenHz: 143.2e6, registry: registry)
        }
        XCTAssertTrue(plan(false).jobs.isEmpty)
        XCTAssertEqual(plan(false).blocked.first?.reasons, ["D-STAR is decoded only inside the amateur bands"])
        XCTAssertEqual(plan(true).jobs.count, 1)
        XCTAssertFalse(DecoderSettings().marsAndCAP, "off by default")
    }

    func testOldSettingsFilesStillLoad() throws {
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"ft8Live": true}"#.utf8))
        XCTAssertTrue(old.ft8Live)
        XCTAssertFalse(old.dstarLive || old.marsAndCAP)
    }
}

@MainActor
final class DStarLogTests: XCTestCase {
    /// One transmission of 8 s spans several decode windows.
    func testALongTransmissionIsListedOnce() async {
        let rate = 48_000.0, center = 145.68e6, listen = 145.67e6
        var settings = DecoderSettings()
        settings.dstarLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, registry: registry)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        let words = (1 ... 78).map { "word\($0)" }.joined(separator: " ")
        let iq = DStarModulator.waveform(header: DStarHeader(caller: "N0CALL"), message: "HELLO", data: Array(words.utf8), superframes: 16,
                                         offsetHz: listen - center, sampleRate: rate, startTime: 0.5, duration: 8)
        let controller = DecoderController(directory: nil)
        let chunk = 2 * 12_000
        for start in stride(from: 0, to: iq.count, by: chunk) {
            controller.runner.apply(pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? [])
        }
        controller.runner.apply(pipeline.finish())
        XCTAssertEqual(controller.entries.map { $0.fields["kind"] }, ["header", "message", "data"])
        XCTAssertEqual(controller.entries.first?.text, "N0CALL to CQCQCQ, direct")
        XCTAssertEqual(controller.entries.last?.text, words)
    }
}
#endif
