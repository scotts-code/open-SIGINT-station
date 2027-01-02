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

/// Two-tone signals described while they are received, in a box and in a recording.
@MainActor
final class FSKLiveTests: XCTestCase {
    private let center = 7.45e6, listen = 7.455e6, rate = 24_000.0
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    private func random(_ count: Int) -> [Bool] {
        var state: UInt32 = 99
        return (0 ..< count).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return state >> 31 == 1
        }
    }

    /// An 850 Hz, 75 baud signal from 2 s on, 6.3 kHz above the center.
    private func signal(_ sent: [Bool], seconds: Double) -> [Float] {
        var state: UInt32 = 7
        var iq = (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5
        }
        FSKModulator.add(sent, to: &iq, sampleRate: rate, centerHz: 6_300, shiftHz: 850, baud: 75, startTime: 2) { _, _ in 0.3 }
        return iq
    }

    private func plan(listen: Double, filter: ClosedRange<Double> = 300 ... 2_700, place: DecoderPlace = .usual, band: ClosedRange<Double>? = nil) -> DecoderPlan {
        var settings = DecoderSettings()
        settings.fskLive = true
        settings.places["fsk"] = place
        return DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, listenHz: listen, listenFilter: filter, analysisBand: band, registry: registry)
    }

    private func bits(_ entries: [DecodeLogEntry]) -> String {
        entries.filter { $0.fields["kind"] == "bits" }.map(\.text).joined().filter { "01?".contains($0) }
    }

    func testEveryBitIsListedOnceWhileListenMoves() async throws {
        let sent = random(2_700), iq = signal(sent, seconds: 40), controller = DecoderController(directory: nil)
        let base = DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate)
        var pipeline = DecoderPipeline(plan: plan(listen: listen), registry: registry, centerHz: center, sampleRate: rate, timeBase: base)
        var events: [DecoderPipelineEvent] = [], from = 0
        let chunk = Int(1.7 * rate)
        for start in stride(from: 0, to: iq.count / 2, by: chunk) {
            if from == 0, start > 20 * Int(rate) {
                // Listen moves by 200 Hz. The new pipeline gets the signal held in memory first.
                from = start
                let next = DecoderPipeline(plan: plan(listen: listen + 200), registry: registry, centerHz: center, sampleRate: rate, timeBase: base)
                XCTAssertEqual(next.goOn(from: pipeline), ["fsk@7455200": "fsk@7455000"])
                pipeline = next
                for old in stride(from: 0, to: start, by: chunk) {
                    events += pipeline.ingest(Array(iq[2 * old ..< 2 * min(old + chunk, start)]), startIndex: old) ?? []
                }
            }
            events += pipeline.ingest(Array(iq[2 * start ..< 2 * min(start + chunk, iq.count / 2)]), startIndex: start) ?? []
        }
        events += pipeline.finish()
        controller.runner.apply(events)
        let summaries = controller.entries.filter { $0.fields["kind"] == "summary" }
        XCTAssertEqual(summaries.map(\.text), ["2-tone FSK, 850 Hz shift, 75 baud. No known pattern in its bits, so the system is unknown."])
        XCTAssertEqual(try XCTUnwrap(summaries.first).frequencyHz, center + 6_300, accuracy: 3)
        let read = bits(controller.entries), expected = String(sent.map { $0 ? "1" : "0" })
        XCTAssertGreaterThan(read.count, 2_600)
        // The first and last few bits may hold noise.
        XCTAssertTrue(expected.contains(read.dropFirst(10).dropLast(20)), "the bits as sent, none twice and none missing")
        // The same again, as a looping recording gives it.
        let count = controller.entries.count
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.count, count)
    }

    func testBand() async {
        func band(_ p: DecoderPlan) -> [Double] { p.jobs.flatMap { [$0.lowerHz, $0.upperHz] } }
        XCTAssertEqual(band(plan(listen: listen)), [7_455_300, 7_457_700], "the Listen filter")
        XCTAssertEqual(band(plan(listen: listen, filter: -250 ... 250)), [7_454_250, 7_455_750], "room for both tones")
        XCTAssertEqual(band(plan(listen: center, filter: -10_000 ... 10_000)), [7_442_000, 7_458_000])
        XCTAssertEqual(band(plan(listen: listen, place: .analysis, band: 7.44e6 ... 7.445e6)), [7_440_000, 7_445_000])
        XCTAssertTrue(plan(listen: listen, place: .analysis, band: 7.44e6 ... 7.458e6).notes[0].contains("FSK can search 16 kHz at most"))
    }

    func testBoxes() async {
        var iq = signal(random(1_200), seconds: 18)
        func box(_ id: String, _ lo: Double, _ hi: Double) -> (DecodeOutcome, String) {
            DecodeOnce.decodeBox(registry: registry, decoderID: id, samples: iq, sampleRate: rate, captureCenter: center, lowerHz: center + lo, upperHz: center + hi,
                                        startTime: nil)
        }
        let found = box("fsk", 5_850, 6_750)
        XCTAssertEqual(found.1, "FSK: found 1 two-tone signal in this box.")
        XCTAssertEqual(found.0.messages.first?.fields["shift"].flatMap(Double.init) ?? 0, 850, accuracy: 4)
        XCTAssertTrue(box("rtty", 5_850, 6_750).1.contains("Decode the box with FSK"))
        XCTAssertTrue(box("fsk", -6_000, -4_000).1.hasPrefix("No FSK found in this box. The box must take in both tones"))
        iq = []
        XCTAssertTrue(box("fsk", -60_000, 60_000).1.contains("Draw a narrower one"))
    }

    func testStatusAndSettings() async throws {
        var job = DecodeJobStatus(id: "fsk@7455000", label: "FSK 7.455 MHz")
        XCTAssertEqual(job.text { _ in "" }, "listening")
        job.lastWindow = Date()
        XCTAssertEqual(job.text { _ in "" }, "listening, no two-tone signal found now")
        job.hearsSignal = true
        XCTAssertEqual(job.text { _ in "" }, "two-tone signal found")
        XCTAssertFalse(try JSONDecoder().decode(DecoderSettings.self, from: Data("{}".utf8)).fskLive)
        var on = DecoderSettings()
        on.fskLive = true
        XCTAssertTrue(on.anyLive && on.inListenFilter)
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(on)), on)
    }

    /// Decode Recording takes either file of a recording, and says which one is missing.
    func testRecordingByEitherFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let meta = folder.appendingPathComponent("two.sigmf-meta"), data = folder.appendingPathComponent("two.sigmf-data")
        let json = #"{"global": {"core:datatype": "cf32_le", "core:sample_rate": 24000, "core:version": "1.0.0"}, "#
            + #""captures": [{"core:sample_start": 0, "core:frequency": 7450000, "core:datetime": "2026-01-01T00:00:00Z"}], "annotations": []}"#
        try Data(json.utf8).write(to: meta)
        try signal(random(900), seconds: 14).withUnsafeBytes { Data($0) }.write(to: data)
        func decode(_ url: URL) throws -> [DecodeLogEntry] {
            let (events, _) = try DecodeOnce.decodeRecording(url: url, settings: DecoderSettings(), registry: registry, progress: { _ in }).get()
            return events.flatMap { event -> [DecodeLogEntry] in if case let .decoded(_, list) = event { return list } else { return [] } }
        }
        for url in [meta, data] {
            let found = try decode(url)
            XCTAssertEqual(found.filter { $0.fields["kind"] == "summary" }.count, 1, url.lastPathComponent)
            XCTAssertEqual(found.first?.source, "two")
        }
        let moved = folder.appendingPathComponent("away")
        for (kept, gone) in [(data, meta), (meta, data)] {
            try FileManager.default.moveItem(at: gone, to: moved)
            XCTAssertThrowsError(try decode(kept)) { error in
                XCTAssertTrue(error.localizedDescription.contains("\(gone.lastPathComponent) is missing"), error.localizedDescription)
            }
            try FileManager.default.moveItem(at: moved, to: gone)
        }
    }
}
#endif
