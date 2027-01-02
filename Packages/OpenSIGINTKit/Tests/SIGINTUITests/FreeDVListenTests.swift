// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTFreeDV
import SIGINTOperations
import SIGINTStation
@testable import SIGINTUI
import XCTest

@MainActor
final class FreeDVListenTests: XCTestCase {
    private var folder: URL!
    private var station: StationController!
    private static let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("freedv-\(UUID().uuidString)")
        station = StationController(drivers: [], profileDirectory: folder.appendingPathComponent("Profiles"),
                                    recordingsDirectory: folder.appendingPathComponent("Recordings"), historyRows: 16,
                                    sessionURL: folder.appendingPathComponent("session.json"))
    }

    override func tearDown() async throws {
        station.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// The made-up V2 signal (SIGINTFreeDVTests/Resources), a second of
    /// silence each side, at 96 kS/s, its dial `offset` Hz above the center.
    private func capture(offset: Double) throws -> [Float] {
        let url = Self.package.appendingPathComponent("Tests/SIGINTFreeDVTests/Resources/rade-v2.s8")
        let bytes = try Data(contentsOf: url).map { Float(Int8(bitPattern: $0)) / 256 }
        let quiet = [Float](repeating: 0, count: 2 * 8_000)
        let whole: [Float] = quiet + bytes + quiet + quiet
        var out = try XCTUnwrap(StreamResampler(inputRate: 8_000, outputRate: 96_000, cutoff: 3_600)).process(whole)
        let step = 2 * Double.pi * offset / 96_000
        for k in 0 ..< out.count / 2 {
            let i = out[2 * k], q = out[2 * k + 1], a = (step * Double(k)).remainder(dividingBy: 2 * .pi)
            let c = Float(cos(a)), s = Float(sin(a))
            out[2 * k] = i * c - q * s
            out[2 * k + 1] = i * s + q * c
        }
        return out
    }

    func testVoiceAndCallSignComeOutOfAReceiversSignal() async throws {
        let samples = try capture(offset: 21_000)
        let ring = SourceEngine(rollingSeconds: 2)
        let audio = FreeDVAudio()
        audio.enabled = true
        let engine = FreeDVEngine(audio: audio)
        var log: [DecodeLogEntry] = [], sound: [Float] = [], heardCall = false
        let block = 5_760   // 60 ms
        for b in 0 ..< samples.count / 2 / block {
            ring.ingest(IQBlock(samples: Array(samples[2 * b * block ..< 2 * (b + 1) * block]), sampleRate: 96_000,
                                centerFrequency: 14.215e6, startIndex: b * block))
            let (state, entries) = await engine.step(capture: ring, channel: 0, dialHz: 14.236e6, usableHalfWidth: 40_000, policy: .usDefault)
            guard case let .listening(status) = state else { return XCTFail("\(state)") }
            if status.callSign == "N0CALL" { heardCall = true }
            log += entries
            sound += audio.replace([Float](repeating: 0.5, count: 2_880))
        }
        XCTAssertTrue(heardCall)
        let entry = try XCTUnwrap(log.last)
        XCTAssertEqual(entry.fields["callsign"], "N0CALL")
        XCTAssertEqual(entry.source, "FreeDV V2")
        XCTAssertEqual(entry.frequencyHz, 14.2375e6, accuracy: 40)
        XCTAssertNotNil(entry.fields["seconds"])
        XCTAssertEqual(sound.first, 0, "silent before the voice, not the 0.5 of the sideband sound")
        let voiced = sound.filter { abs($0) > 0.01 }.count
        XCTAssertGreaterThan(voiced, 48_000, "more than a second of voice")
        XCTAssertFalse(audio.isPlaying, "it ended")

        // One line in the log: the call sign first, its length later.
        for one in log { station.decoders.runner.addListened(one) }
        XCTAssertEqual(station.decoders.entries.filter { $0.decoderID == "freedv" }.count, 1)
        XCTAssertNotNil(station.decoders.entries.last?.fields["seconds"])
        station.setListenMode(.digital(.freedv))
        station.setVFO(14.236e6)
        XCTAssertEqual(station.decoders.freeDVListenEntries.count, 1)
    }

    func testReasonsItWaits() async throws {
        let engine = FreeDVEngine(audio: FreeDVAudio())
        func state(dial: Double, center: Double, rate: Double = 96_000) async -> FreeDVListener.State {
            let ring = SourceEngine(rollingSeconds: 2)
            ring.ingest(IQBlock(samples: [Float](repeating: 0, count: 20_000), sampleRate: rate, centerFrequency: center, startIndex: 0))
            return await engine.step(capture: ring, channel: 0, dialHz: dial, usableHalfWidth: 0.4 * rate, policy: .usDefault).0
        }
        let empty = await engine.step(capture: SourceEngine(rollingSeconds: 2), channel: 0, dialHz: 14.236e6, usableHalfWidth: 1e5, policy: .usDefault).0
        XCTAssertEqual(empty, .waiting("Waiting for samples."))
        guard case let .waiting(edge) = await state(dial: 14.236e6, center: 14.2e6) else { return XCTFail() }
        XCTAssertTrue(edge.hasPrefix("The receiver does not hear all"), edge)
        guard case let .waiting(slow) = await state(dial: 14.236e6, center: 14.236e6, rate: 12_000) else { return XCTFail() }
        XCTAssertTrue(slow.contains("20 kS/s"), slow)
        guard case let .waiting(blocked) = await state(dial: 880e6, center: 880e6) else { return XCTFail() }
        XCTAssertTrue(blocked.hasPrefix("Not decoded"), blocked)
    }

    func testItIsAListenModeWithSound() async {
        station.setListenMode(.digital(.freedv))
        XCTAssertEqual(station.audio.mode.name, "FreeDV")
        XCTAssertEqual(station.audio.demod.mode, .usb)
        XCTAssertEqual(station.audio.demod.bandwidth, 2_700)
        XCTAssertEqual(station.decoders.freeDV.state, .off, "Listen is off")
        station.setAudioEnabled(true)
        XCTAssertTrue(station.decoders.freeDV.audio.enabled)
        XCTAssertFalse(DigitalMode.freedv.isSilent)
        station.startAudioRecording()
        XCTAssertTrue(station.isRecordingAudio, station.errorMessage ?? "")
        station.stopAudioRecording()
        XCTAssertNotEqual(station.decoders.freeDV.state, .off)
        await station.decoders.freeDV.step()
        XCTAssertEqual(station.decoders.freeDV.statusText, "Waiting for a receiver or a recording.")
        XCTAssertFalse(station.decoders.isDStarLive)
        station.setListenMode(.analog(.usb))
        XCTAssertFalse(station.decoders.freeDV.audio.enabled)
        XCTAssertEqual(station.decoders.freeDV.state, .off)
    }

    /// FreeDV measures as data or sideband, so clicking it must not end FreeDV.
    func testListeningToASidebandSignalKeepsFreeDV() async {
        station.pickListenMode(.digital(.freedv))
        station.applyListenSuggestion(ListenSuggestion(mode: .usb, reason: "test", maybeDigital: false), at: 14.236e6)
        XCTAssertEqual(station.audio.mode, .digital(.freedv))
        XCTAssertEqual(station.listenModeNote, "Kept FreeDV: this signal could be FreeDV")
        station.applyListenSuggestion(ListenSuggestion(mode: .am, reason: "test", maybeDigital: false), at: 14.286e6)
        XCTAssertEqual(station.audio.mode, .analog(.am))
    }

    func testSoundBetweenVoices() async {
        let audio = FreeDVAudio()
        let analog = [Float](repeating: 0.25, count: 480)
        XCTAssertEqual(audio.replace(analog), analog, "FreeDV is not the mode")
        audio.enabled = true
        XCTAssertEqual(audio.replace(analog), [Float](repeating: 0, count: 480))
        audio.playsOrdinarySound = true
        XCTAssertEqual(audio.replace(analog), analog)
        // Held until 0.3 s is there; a short last word plays when it ends.
        audio.add([Float](repeating: 0.8, count: 1_600))
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(audio.replace(analog), analog)
        audio.finish()
        _ = audio.replace(analog)
        XCTAssertTrue(audio.isPlaying)
        XCTAssertEqual(audio.replace(analog)[240], 0.8, accuracy: 0.1)
        for _ in 0 ..< 20 { _ = audio.replace(analog) }
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(audio.replace(analog), analog)
    }

    /// The app shows every license kept next to code from other projects.
    func testTheNoticesHaveEveryLicense() async throws {
        let notices = try XCTUnwrap(ThirdPartyNotices.text)
        let sources = Self.package.appendingPathComponent("Sources")
        for path in ["CFreeDV/ThirdParty/rade_c/LICENSE", "CFreeDV/ThirdParty/opus/COPYING", "CFreeDV/ThirdParty/freedv-backend/LICENSE",
                     "SIGINTDecode/FT8/ThirdParty/ft8_lib-LICENSE.txt"] {
            let text = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertTrue(notices.contains(text), path)
        }
    }

    /// Its frequencies are in the band plan, where FreeDV may be decoded.
    func testTheFrequenciesAreInTheBandPlan() async {
        for dial in FreeDVListener.dials {
            XCTAssertTrue(station.decoders.canRead(.freedv, at: dial), "\(dial)")
        }
    }
}
#endif
