// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
@testable import SIGINTDecode
import SIGINTMeasure
@testable import SIGINTMesh
import SIGINTSources
import SIGINTStation
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

@MainActor
final class NotchControllerTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notches-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func station(_ folder: URL) -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()], profileDirectory: folder.appendingPathComponent("Profiles"),
                          recordingsDirectory: folder.appendingPathComponent("Recordings"), historyRows: 64,
                          sessionURL: folder.appendingPathComponent("session.json"))
    }

    func testNotchesAreKeptForEachReceiver() async throws {
        let folder = try folder(), first = station(folder)
        first.notches.add(at: 7.1e6)
        XCTAssertEqual(first.notches.notches.map(\.frequency), [7.1e6])
        first.scanReceivers()
        first.open(try XCTUnwrap(first.catalog.first?.devices.first))
        XCTAssertEqual(first.notches.notches, [], "the recording's are not the receiver's")
        first.notches.add(at: 432.000002e6, width: 200)
        first.notches.add(at: 10e6)
        first.stop()

        let second = station(folder)
        XCTAssertEqual(second.notches.notches.map(\.frequency), [7.1e6])
        second.scanReceivers()
        second.open(try XCTUnwrap(second.catalog.first?.devices.first))
        XCTAssertEqual(second.notches.notches.map(\.frequency), [10e6, 432.000002e6])
        XCTAssertEqual(second.notches.notches.map(\.width), [120, 200])
        second.stop()
    }

    func testADragIsSavedAtItsEnd() async throws {
        let folder = try folder(), notches = NotchController(directory: folder)
        let id = try XCTUnwrap(notches.add(at: 7.1e6)).id
        notches.drag(id, width: 300)
        notches.drag(id, frequency: 7.1001e6)
        XCTAssertEqual(NotchController(directory: folder).notches.first?.width, 120)
        notches.dragEnded()
        let kept = try XCTUnwrap(NotchController(directory: folder).notches.first)
        XCTAssertEqual(kept.width, 300)
        XCTAssertEqual(kept.frequency, 7.1001e6)
        notches.remove(id)
        XCTAssertEqual(NotchController(directory: folder).notches, [])
    }

    func testTheSwitchesDecideWhoGetsThem() async throws {
        let station = station(try folder())
        let id = try XCTUnwrap(station.notches.add(at: 7.1e6)).id
        let band = NotchBand(frequency: 7.1e6, width: 120)
        XCTAssertEqual(station.notches.bands, [band])
        XCTAssertEqual(station.notches.decoderBands, [band])
        XCTAssertEqual(station.notches.hiddenBands, [])
        station.audio.placedNotches.decoders = false
        station.audio.placedNotches.hidden = true
        XCTAssertEqual(station.notches.decoderBands, [])
        XCTAssertEqual(station.notches.hiddenBands, [band])
        station.notches.setOn(id, false)
        XCTAssertEqual(station.notches.bands, [])
        station.audio.placedNotches.isOn = false
        // The same spike again turns the old one on, and the main switch.
        XCTAssertEqual(station.notches.add(at: 7.10002e6)?.id, id)
        XCTAssertEqual(station.notches.bands, [band])

        let changed = station.changedSettings(in: .listen).map(\.summary)
        XCTAssertTrue(changed.contains { $0.hasPrefix("Hide notches on the display: on") }, "\(changed)")
        station.resetToDefaults(.listen)
        XCTAssertEqual(station.audio.placedNotches, PlacedNotchUse())
        XCTAssertEqual(station.notches.notches.count, 1, "a reset keeps the list")
    }

    func testSettingsSavedBeforeTheyExistedStillOpen() async throws {
        var audio = AudioSettings()
        let old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(audio)) as? [String: Any])
        XCTAssertNil(old["placed"])
        XCTAssertEqual(audio.placedNotches, PlacedNotchUse())
        audio.placedNotches.receiverLines = true
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(audio)), audio)
    }

    func testARightClickTakesTheSpikeOverANotchBesideIt() async throws {
        var levels = [Float](repeating: -100, count: 1_000)
        levels[500] = -50
        levels[510] = -60
        let span = 7.0e6 ... 7.1e6
        func found(_ taken: [NotchBand]) -> Double? {
            NotchController.strongestFree(in: levels, span: span, near: 7.0505e6, reach: 1_000, taken: taken)
        }
        XCTAssertEqual(found([]) ?? 0, 7.05005e6, accuracy: 60)
        XCTAssertEqual(found([NotchBand(frequency: 7.05005e6, width: 120)]) ?? 0, 7.05105e6, accuracy: 60)
        XCTAssertNil(NotchController.strongestFree(in: levels, span: span, near: 7.02e6, reach: 1_000, taken: []))

        let station = station(try folder())
        XCTAssertEqual(station.notches.target(at: 7.2e6, reach: 50, fromZoom: false), .place(7.2e6))
        let notch = station.notches.add(at: 7.2e6)!
        XCTAssertEqual(station.notches.target(at: 7.20004e6, reach: 50, fromZoom: false), .existing(notch))
        XCTAssertEqual(station.notches.target(at: 7.2001e6, reach: 150, fromZoom: false), .existing(notch))
        XCTAssertEqual(station.notches.target(at: 7.2003e6, reach: 150, fromZoom: false), .place(7.2003e6))
    }

    /// A receiver's saved lines follow its tuning, and need the receiver.
    func testReceiversOwnLines() async throws {
        let folder = try folder(), station = station(folder)
        station.audio.placedNotches.receiverLines = true
        XCTAssertEqual(station.notches.bands, [])
        station.scanReceivers()
        station.open(try XCTUnwrap(station.catalog.first?.devices.first))
        for _ in 0 ..< 1_000 where station.captureCenter == nil { try await Task.sleep(for: .milliseconds(20)) }
        let center = try XCTUnwrap(station.captureCenter), receiver = try XCTUnwrap(station.activeProfile?.id)
        var lines = ReceiverOwnLines()
        lines.learn([SpectralLine(frequency: center + 12_000, levelDB: -80, heightDB: 20)], receiver: receiver,
                    tunedTo: center, sampleRate: station.captureRate)
        station.interference.ownLines = lines
        XCTAssertEqual(station.notches.bands, [NotchBand(frequency: center + 12_000, width: 200)])
        // A notch of the user's own on the same line wins.
        station.notches.add(at: center + 12_010)
        XCTAssertEqual(station.notches.bands, [NotchBand(frequency: center + 12_010, width: 120)])
        station.stop()
    }

    func testLiveDecodersLeaveTheNotchedPartOut() async {
        let rate = 48_000.0
        var iq = [Float](repeating: 0, count: 2 * 96_000)
        for n in 0 ..< iq.count / 2 {
            let t = Double(n) / rate
            iq[2 * n] = Float(cos(2 * .pi * 10_500 * t))
            iq[2 * n + 1] = Float(sin(2 * .pi * 10_500 * t))
        }
        func level(_ notches: [NotchBand]) -> Float {
            let tap = NarrowbandTap(inputRate: rate, offsetHz: 10_000, bandwidthHz: 2_500, decimation: 4, keepSeconds: 4)
            tap.notches = notches
            tap.append(iq, startIndex: 0)
            return tap.output.suffix(4_000).map(abs).max() ?? 1
        }
        XCTAssertGreaterThan(level([]), 0.9)
        XCTAssertLessThan(level([NotchBand(frequency: 10_500, width: 120)]), 0.01)
    }

    /// Two FT8 messages, one under a notch: only the other is read.
    func testNotchesReachTheLiveDecoders() async throws {
        let rate = 48_000.0, dial = 7.074e6, center = dial + 5_000
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 16, signals: [
            (text: "CQ K1ABC FN42", rfHz: dial + 1_500, start: 1.5), (text: "CQ W9XYZ EN37", rfHz: dial + 2_200, start: 1.5),
        ])
        var settings = DecoderSettings()
        settings.ft8Live = true
        func read(_ notches: [NotchBand]) async -> [String] {
            let capture = SourceEngine(rollingSeconds: 30), engine = DecoderEngine()
            for at in stride(from: 0, to: iq.count / 2, by: 4_800) {
                let part = Array(iq[(2 * at) ..< min(2 * (at + 4_800), iq.count)])
                capture.ingest(IQBlock(samples: part, sampleRate: rate, centerFrequency: center, startIndex: at))
            }
            let result = await engine.step(capture: capture, channel: 0, settings: settings, registry: .station(keyring: MeshtasticKeyring()),
                                           usableHalfWidth: nil, now: 1_800_000_015, notches: notches)
            var texts: [String] = []
            for case let .decoded(_, list) in result.events { texts += list.map(\.text) }
            return texts.sorted()
        }
        let all = await read([]), left = await read([NotchBand(frequency: dial + 1_525, width: 120)])
        XCTAssertEqual(all, ["CQ K1ABC FN42", "CQ W9XYZ EN37"])
        XCTAssertEqual(left, ["CQ W9XYZ EN37"])
    }
}
#endif
