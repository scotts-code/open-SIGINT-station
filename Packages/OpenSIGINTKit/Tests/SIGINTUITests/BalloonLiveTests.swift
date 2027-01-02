// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

final class BalloonPlanTests: XCTestCase {
    private func plan(centerHz: Double, rate: Double, usable: Double?) -> DecoderPlan {
        var settings = DecoderSettings()
        settings.sondeLive = true
        return DecoderPlan.make(settings: settings, centerHz: centerHz, sampleRate: rate, usableHalfWidth: usable.map { $0 / 2 },
                                registry: .station(keyring: MeshtasticKeyring()))
    }

    func testWatchesThePartOfTheBandThatIsReceived() throws {
        let part = plan(centerHz: 403e6, rate: 2e6, usable: 1.536e6)
        let job = try XCTUnwrap(part.jobs.first)
        XCTAssertEqual(job.label, "Weather balloons 402.23-403.77 MHz")
        XCTAssertEqual(part.jobs.count, 1)
        XCTAssertTrue(part.notes.isEmpty)
        // No further than the band's own edges.
        let all = try XCTUnwrap(plan(centerHz: 403e6, rate: 10e6, usable: 8e6).jobs.first)
        XCTAssertEqual(all.lowerHz, 400e6)
        XCTAssertEqual(all.upperHz, 406e6)
        let away = plan(centerHz: 433e6, rate: 2e6, usable: 1.5e6)
        XCTAssertTrue(away.jobs.isEmpty)
        XCTAssertTrue(away.notes.first?.contains("tune to 400-406 MHz") ?? false)
        XCTAssertEqual(DecoderController.notes(away.notes, about: "Weather balloons"), away.notes)
        XCTAssertTrue(plan(centerHz: 14e6, rate: 2e6, usable: nil).notes.isEmpty, "nothing said about a recording of something else")
    }

    func testOffByDefaultAndOldSettingsLoad() throws {
        XCTAssertFalse(DecoderSettings().sondeLive)
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"ft8Live": true}"#.utf8))
        XCTAssertFalse(old.sondeLive)
        var on = DecoderSettings()
        on.sondeLive = true
        XCTAssertTrue(on.anyLive)
        XCTAssertTrue(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(on)).sondeLive)
    }
}

@MainActor
final class BalloonListTests: XCTestCase {
    private let center = 403.5e6, rate = 250_000.0

    /// An RS41 that sends a frame a second, and a DFM that never stops.
    private func signal(seconds: Int) -> [Float] {
        var state: UInt64 = 7
        var iq: [Float] = (0 ..< 2 * seconds * Int(rate)).map { _ in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(Double(state >> 11) / 9_007_199_254_740_992 - 0.5) * 0.02
        }
        let sonde = SondeModulator.RS41()
        for n in 0 ..< seconds {
            SondeModulator.add(sonde.bits(number: n), baud: 4_800, to: &iq, sampleRate: rate, start: Double(n) + 0.2, amplitude: 0.02, offsetHz: 60_000)
        }
        SondeModulator.add(SondeModulator.DFM().chips(frames: Int(Double(seconds) / 0.224)), baud: 2_500, to: &iq, sampleRate: rate, start: 0,
                           amplitude: 0.02, offsetHz: -70_000)
        return iq
    }

    func testListsBalloonsAndLeavesTheLogAlone() async throws {
        var settings = DecoderSettings()
        settings.sondeLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, usableHalfWidth: 100_000, registry: registry)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        let controller = DecoderController(directory: nil)
        let iq = signal(seconds: 8), chunk = 2 * 30_001
        var vaisala = 0, graw = 0
        func take(_ events: [DecoderPipelineEvent]) {
            for case let .decoded(_, list) in events {
                vaisala += list.filter { $0.fields["type"] == "RS41" }.count
                graw += list.filter { $0.fields["type"] == "DFM" }.count
            }
            controller.runner.apply(events)
        }
        for start in stride(from: 0, to: iq.count, by: chunk) {
            take(pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? [])
        }
        take(pipeline.finish())
        XCTAssertEqual(vaisala, 8, "every frame once")
        XCTAssertGreaterThanOrEqual(graw, 33)
        XCTAssertLessThanOrEqual(graw, 35)
        XCTAssertTrue(controller.entries.isEmpty)
        XCTAssertEqual(controller.balloons.count, 2)
        let first = try XCTUnwrap(controller.balloons.first { $0.maker == .vaisala }), second = try XCTUnwrap(controller.balloons.first { $0.maker == .graw })
        XCTAssertEqual(first.serial, "T0000001")
        XCTAssertEqual(first.latitude ?? 0, 10, accuracy: 1e-5)
        XCTAssertEqual(first.lastHeard.timeIntervalSince1970, 1_007.2 + 320 / 4_800, accuracy: 0.002)
        XCTAssertEqual(second.heightMeters ?? 0, 5_000, accuracy: 0.1)

        let row = BalloonRow(first, now: first.lastHeard.addingTimeInterval(61))
        XCTAssertTrue(row.isOld)
        XCTAssertEqual(row.frequencyText, "403.560 MHz")
        XCTAssertEqual(row.climbText, "rising 5.0 m/s")
        XCTAssertEqual(row.positionText, "10.0000, 20.0000")
        XCTAssertEqual(BalloonRow(second, now: Date()).humidityText, "not read")

        let csv = controller.balloonsCSV(timeZone: TimeZone(secondsFromGMT: -5 * 3600)!).split(separator: "\n")
        XCTAssertEqual(csv.count, 3)
        XCTAssertEqual(Set(csv.map { $0.split(separator: ",", omittingEmptySubsequences: false).count }), [22], "a value or a blank for every column")
        let tab = DecodePanelTab(id: "radiosonde", name: "Weather balloons", status: "")
        XCTAssertEqual(tab.windowTab, "balloons")
        XCTAssertEqual(controller.panelLines(tab).map(\.text).sorted(), [first.summary, second.summary].sorted())
        controller.clearBalloons()
        XCTAssertTrue(controller.balloons.isEmpty)
    }

    /// A recording is handed over in pieces of up to 5 s: nothing in them may be passed over.
    func testLongPiecesAreReadWhole() async throws {
        var settings = DecoderSettings()
        settings.sondeLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, registry: registry)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        let iq = signal(seconds: 10), piece = 2 * DecoderPlan.pieceLength(sampleRate: rate, atMost: 1 << 21)
        XCTAssertEqual(piece, iq.count / 2)
        var events = pipeline.ingest(Array(iq[..<piece]), startIndex: 0) ?? []
        events += pipeline.ingest(Array(iq[piece...]), startIndex: piece / 2) ?? []
        events += pipeline.finish()
        var times: [Int] = []
        for case let .decoded(_, list) in events {
            times += list.filter { $0.fields["type"] == "RS41" }.map { Int($0.time.timeIntervalSince1970) }
        }
        XCTAssertEqual(times.sorted(), Array(1_000 ..< 1_010))
    }

    func testABoxGivesOneLinePerBalloon() async {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        // Drawn on the upper tone only.
        let (outcome, text) = DecodeOnce.decodeBox(registry: registry, decoderID: "radiosonde", samples: signal(seconds: 2), sampleRate: rate,
                                                          captureCenter: center, lowerHz: center + 60_000, upperHz: center + 64_000, startTime: 1_000)
        XCTAssertEqual(text, "Weather balloon: read 2 messages in this box.")
        let list = outcome.messages.map { m in
            DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: 1_000 + m.timeOffset), decoderID: m.decoderID, source: "Box", frequencyHz: m.frequencyHz,
                           snrDB: m.snrDB, text: m.text, fields: m.fields)
        }
        XCTAssertEqual(FrameLists.perBalloon(list).map(\.text),
                       ["Weather balloon Vaisala RS41 T0000001, 10.0000, 20.0000, height 5000 m, rising 5.0 m/s, calibration 2 of 51, 2 frames"])
        let elsewhere = DecodeOnce.decodeBox(registry: registry, decoderID: "radiosonde", samples: [Float](repeating: 0, count: 500_000), sampleRate: rate,
                                                    captureCenter: 433e6, lowerHz: 433e6, upperHz: 433.02e6, startTime: 1_000)
        XCTAssertTrue(elsewhere.text.contains("not allowed here"), elsewhere.text)
    }

    func testStatusAlwaysSaysSomething() async {
        var status = DecodeJobStatus(id: "radiosonde@400000000", label: "Weather balloons 400.00-406.00 MHz")
        func text() -> String { status.text { _ in "" } }
        XCTAssertEqual(text(), "listening")
        status.lastWindow = Date()
        XCTAssertEqual(text(), "listening, no balloon heard now")
        status.lastCount = 1
        status.balloons = 1
        XCTAssertEqual(text(), "reading a balloon, 1 balloon on the list")
        status.lastCount = 0
        XCTAssertEqual(text(), "listening, no balloon heard now, 1 balloon on the list")
    }
}
#endif
