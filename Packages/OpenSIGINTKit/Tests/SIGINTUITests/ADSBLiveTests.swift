// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

final class ADSBPlanTests: XCTestCase {
    private func plan(centerHz: Double, rate: Double, usable: Double?) -> DecoderPlan {
        var settings = DecoderSettings()
        settings.adsbLive = true
        return DecoderPlan.make(settings: settings, centerHz: centerHz, sampleRate: rate, usableHalfWidth: usable.map { $0 / 2 },
                                registry: .station(keyring: MeshtasticKeyring()))
    }

    func testRunsWherever1090IsReceived() {
        let wide = plan(centerHz: 1_090e6, rate: 6e6, usable: 6e6)
        XCTAssertEqual(wide.jobs.map(\.id), ["adsb@1090"])
        XCTAssertEqual(wide.jobs.first?.decimation, 2)
        XCTAssertTrue(wide.notes.isEmpty)
        // An RSPduo at 2 MS/s has a 1.5 MHz filter.
        let narrow = plan(centerHz: 1_090e6, rate: 2e6, usable: 1.536e6)
        XCTAssertEqual(narrow.jobs.count, 1)
        XCTAssertTrue(narrow.notes.first?.contains("5 MS/s") ?? false)
        let away = plan(centerHz: 1_100e6, rate: 6e6, usable: 6e6)
        XCTAssertTrue(away.jobs.isEmpty)
        XCTAssertTrue(away.notes.first?.contains("outside the capture") ?? false)
        for note in narrow.notes + away.notes {
            XCTAssertTrue(note.hasSuffix("at 5 MS/s or more (8 MS/s or more with a HackRF)."), note)
        }
        // The Aircraft tab leaves out what concerns other decoders.
        let others = ["CW 90.9 MHz is outside the capture.", "Only the first 8 of 9 bands are decoded."]
        XCTAssertEqual(DecoderController.notes(others + away.notes, about: "ADS-B"), [others[1]] + away.notes)
        XCTAssertEqual(DecoderController.notes(others, about: nil), others)
        XCTAssertTrue(plan(centerHz: 14e6, rate: 2e6, usable: nil).notes.isEmpty, "nothing said about a recording of something else")
    }

    func testOffByDefaultAndOldSettingsLoad() throws {
        XCTAssertFalse(DecoderSettings().adsbLive)
        let old = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"ft8Live": true}"#.utf8))
        XCTAssertFalse(old.adsbLive)
    }
}

@MainActor
final class ADSBListTests: XCTestCase {
    private let center = 1_091.5e6, rate = 6e6

    /// Three aircraft, each sending ten times a second.
    private func signal(seconds: Double) -> [Float] {
        // One stretch of noise, over and over: quick to make, and no match for a message.
        var state: UInt64 = 7
        let noise: [Float] = (0 ..< 131_072).map { _ in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(Double(state >> 11) / 9_007_199_254_740_992 - 0.5) * 0.004
        }
        let total = 2 * Int(seconds * rate)
        var iq: [Float] = []
        iq.reserveCapacity(total + noise.count)
        while iq.count < total { iq += noise }
        iq.removeLast(iq.count - total)
        for i in 0 ..< Int(seconds * 10) {
            for (k, address) in [UInt32(0xA061D9), 0xA12345, 0xC01234].enumerated() {
                let here = AircraftPosition(latitude: 38.9 + 0.1 * Double(k), longitude: -77.4)
                let frame = ModeSModulator.airborne(address: address, position: here, odd: i % 2 == 1, altitudeFeet: 5_000 + 1_000 * k)!
                ModeSModulator.add(frame, to: &iq, sampleRate: rate, start: 0.1 * Double(i) + 0.011 + 0.02 * Double(k), amplitude: 0.05,
                                   offsetHz: 1_090e6 - center)
            }
        }
        return iq
    }

    func testListsAircraftAndLeavesTheLogAlone() async {
        var settings = DecoderSettings()
        settings.adsbLive = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, usableHalfWidth: 3e6, registry: registry)
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
        let controller = DecoderController(directory: nil)
        let iq = signal(seconds: 3)
        let chunk = 2 * 700_001
        var counted = 0
        for start in stride(from: 0, to: iq.count, by: chunk) {
            let events = pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? []
            for case let .window(_, _, count, _) in events { counted += count }
            controller.runner.apply(events)
        }
        let rest = pipeline.finish()
        for case let .window(_, _, count, _) in rest { counted += count }
        controller.runner.apply(rest)
        XCTAssertEqual(counted, 90, "every message once")
        XCTAssertTrue(controller.entries.isEmpty)
        XCTAssertEqual(controller.aircraft.map(\.id), ["A061D9", "A12345", "C01234"])
        XCTAssertEqual(controller.aircraft.map(\.altitudeFeet), [5_000, 6_000, 7_000])
        XCTAssertEqual(controller.aircraft[1].position?.latitude ?? 0, 39.0, accuracy: 0.001)
        XCTAssertEqual(controller.aircraft[0].lastHeard.timeIntervalSince1970, 1_002.911, accuracy: 0.001)
        let csv = controller.aircraftCSV(timeZone: TimeZone(secondsFromGMT: -5 * 3600)!).split(separator: "\n")
        XCTAssertEqual(csv.count, 4)
        XCTAssertTrue(csv[0].hasSuffix(",last_heard_utc,last_heard_local"))
        XCTAssertEqual(Set(csv.map { $0.split(separator: ",", omittingEmptySubsequences: false).count }), [23], "a value or a blank for every column")
        XCTAssertTrue(csv[1].hasSuffix(",1970-01-01T00:16:42Z,1969-12-31T19:16:42-05:00"), String(csv[1]))
        controller.clearAircraft()
        XCTAssertTrue(controller.aircraft.isEmpty)
    }

    func testABoxGivesOneLinePerAircraft() async {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let iq = signal(seconds: 0.5)
        // Narrower than the signal: only its time counts.
        let (outcome, text) = DecodeOnce.decodeBox(registry: registry, decoderID: "adsb", samples: iq, sampleRate: rate, captureCenter: center,
                                                          lowerHz: 1_089.8e6, upperHz: 1_090.3e6, startTime: 1_000)
        XCTAssertEqual(outcome.messages.count, 15)
        XCTAssertEqual(text, "ADS-B: read 15 messages in this box.")
        let list = outcome.messages.map { m in
            DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: 1_000 + m.timeOffset), decoderID: m.decoderID, source: "Box", frequencyHz: m.frequencyHz,
                           snrDB: m.snrDB, text: m.text, fields: m.fields)
        }
        let lines = FrameLists.perAircraft(list)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines.first?.text, "Aircraft A061D9: N12345, 5000 ft, 38.9000, -77.4000, 5 messages")
        // The box must still touch the channel.
        let elsewhere = DecodeOnce.decodeBox(registry: registry, decoderID: "adsb", samples: iq, sampleRate: rate, captureCenter: center,
                                                    lowerHz: 1_092e6, upperHz: 1_093e6, startTime: 1_000)
        XCTAssertTrue(elsewhere.text.contains("not allowed here"), elsewhere.text)
    }

    func testStatusAlwaysSaysSomething() async {
        var status = DecodeJobStatus(id: "adsb@1090", label: "ADS-B 1090 MHz")
        func text() -> String { status.text { _ in "" } }
        XCTAssertEqual(text(), "listening")
        status.lastWindow = Date()
        XCTAssertEqual(text(), "listening, no aircraft heard now")
        status.lastCount = 12
        status.total = 40
        status.aircraft = 1
        XCTAssertEqual(text(), "reading aircraft, 1 aircraft on the list, 40 messages so far")
        status.lastCount = 0
        XCTAssertEqual(text(), "listening, no aircraft heard now, 1 aircraft on the list")
    }
}
#endif
