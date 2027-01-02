// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// PSK31 and MFSK16 as text while they are received.
@MainActor
final class KeyboardTextLiveTests: XCTestCase {
    private let rate = 48_000.0, center = 14.06e6, listen = 14.0715e6
    private let filter = -2_900.0 ... -200.0

    private func noise(_ seconds: Double, rate: Double) -> [Float] {
        var state: UInt32 = 7
        return (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
    }

    private func log(_ settings: DecoderSettings, seconds: Double, controller: DecoderController,
                     add: (inout [Float]) -> Void) -> [DecoderPipelineEvent] {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, listenFilter: filter, registry: registry)
        XCTAssertEqual(plan.jobs.count, 1)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        var iq = noise(seconds, rate: rate)
        add(&iq)
        var events: [DecoderPipelineEvent] = []
        let chunk = 2 * Int(1.7 * rate)
        for start in stride(from: 0, to: iq.count, by: chunk) {
            events += pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? []
        }
        events += pipeline.finish()
        controller.runner.apply(events)
        return events
    }

    private let lines = ["This is a test bulletin from K1ABC,", "sent in two lines."]

    func testPSK31AcrossWindows() async throws {
        let controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.psk31Live = true
        let typed = lines[0] + "\nsentt\u{8} in two lines."
        let events = log(settings, seconds: 30, controller: controller) {
            PSK31Modulator.add(typed, to: &$0, sampleRate: rate, offsetHz: listen - center - 1_500, startTime: 9) { _ in 0.4 }
        }
        XCTAssertEqual(controller.entries.map(\.text), lines)
        XCTAssertEqual(try XCTUnwrap(controller.entries.first).frequencyHz, listen - 1_500, accuracy: 1)
        // The same again, as a looping recording gives it.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.map(\.text), lines)
    }

    func testMFSK16AcrossWindows() async throws {
        let controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.mfsk16Live = true
        _ = log(settings, seconds: 38, controller: controller) {
            MFSK16Modulator.add(lines.joined(separator: "\n"), to: &$0, sampleRate: rate, lowestToneHz: listen - center - 1_500, startTime: 9) { _ in 0.4 }
        }
        XCTAssertEqual(controller.entries.map(\.text), lines)
        XCTAssertEqual(try XCTUnwrap(controller.entries.first).frequencyHz, listen - 1_500, accuracy: 3)
    }

    func testTightBoxes() async {
        let rate = 8_000.0, registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        var iq = noise(20, rate: rate)
        PSK31Modulator.add("CQ CQ de K1ABC K1ABC k", to: &iq, sampleRate: rate, offsetHz: 900, startTime: 1) { _ in 0.4 }
        MFSK16Modulator.add("CQ de K1ABC k", to: &iq, sampleRate: rate, lowestToneHz: -900, startTime: 1) { _ in 0.4 }
        func box(_ id: String, _ lo: Double, _ hi: Double) -> (DecodeOutcome, String) {
            DecodeOnce.decodeBox(registry: registry, decoderID: id, samples: iq, sampleRate: rate, captureCenter: 14.07e6,
                                        lowerHz: 14.07e6 + lo, upperHz: 14.07e6 + hi, startTime: nil)
        }
        XCTAssertEqual(box("psk31", 870, 930).0.messages.map(\.text), ["CQ CQ de K1ABC K1ABC k"])
        XCTAssertEqual(box("mfsk16", -910, -650).0.messages.map(\.text), ["CQ de K1ABC k"])
        XCTAssertTrue(box("psk31", -200, 200).1.hasPrefix("No PSK31 found in this box."))
        XCTAssertTrue(box("mfsk16", 0, 300).1.hasPrefix("No MFSK16 found in this box."))
    }

    func testStatusSettingsAndBand() async throws {
        var job = DecodeJobStatus(id: "mfsk16@14071500", label: "MFSK16 14.0715 MHz")
        XCTAssertEqual(job.text { _ in "" }, "listening")
        job.lastWindow = Date()
        XCTAssertEqual(job.text { _ in "" }, "listening, no MFSK16 text found now")
        (job.lastCount, job.total) = (9, 2)
        XCTAssertEqual(job.text { _ in "" }, "MFSK16 signal, reading it, 2 lines so far")

        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"rttyLive": true}"#.utf8))
        XCTAssertFalse(old.psk31Live || old.mfsk16Live)
        var new = old
        (new.psk31Live, new.mfsk16Live) = (true, true)
        XCTAssertTrue(new.anyLive && new.onListenFrequency && new.inListenFilter)
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(new)), new)

        XCTAssertEqual(DecoderFrequencies.textBand(filter: 200 ... 2_900, least: 200), 200 ... 2_900)
        XCTAssertEqual(DecoderFrequencies.textBand(filter: 1_000 ... 1_050, least: 200), 925 ... 1_125)
    }
}
#endif
