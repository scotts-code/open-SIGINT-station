// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTStation
@testable import SIGINTUI
import XCTest

@MainActor
final class ListenModeTests: XCTestCase {
    private var folder: URL!
    private var station: StationController!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("listen-\(UUID().uuidString)")
        station = StationController(drivers: [], profileDirectory: folder.appendingPathComponent("Profiles"),
                                    recordingsDirectory: folder.appendingPathComponent("Recordings"), historyRows: 16,
                                    sessionURL: folder.appendingPathComponent("session.json"))
    }

    override func tearDown() async throws {
        station.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func testDStarIsPickedLikeAnyMode() async {
        XCTAssertEqual(ListenMode.allCases.map(\.name), ["AM", "USB", "LSB", "CW", "NFM", "WFM", "D-STAR", "FreeDV"])
        station.setListenMode(.analog(.nfm))
        station.setFilterWidth(9_000)
        station.setListenMode(.digital(.dstar))
        XCTAssertEqual(station.audio.mode.name, "D-STAR")
        XCTAssertEqual(station.audio.demod.bandwidth, 12_500)
        station.setFilterWidth(5_000)
        XCTAssertEqual(station.audio.demod.bandwidth, 12_500, "the decoder's channel is fixed")
        XCTAssertTrue(station.isFilterAtDefault)
        // NFM is the demodulator underneath, so this must still change the mode.
        station.setDemodMode(.nfm)
        XCTAssertEqual(station.audio.mode, .analog(.nfm))
        XCTAssertEqual(station.audio.demod.bandwidth, 9_000, "its own width came back")
    }

    func testTheDecoderRunsWhileDStarIsHeard() async {
        let decoders = station.decoders
        XCTAssertFalse(decoders.isDStarLive)
        station.setListenMode(.digital(.dstar))
        XCTAssertFalse(decoders.isDStarLive, "Listen is off")
        station.setAudioEnabled(true)
        XCTAssertTrue(decoders.isDStarLive)
        XCTAssertFalse(decoders.settings.dstarLive, "the switch in the Decode menu is left alone")
        XCTAssertEqual(decoders.dstarListenStatus, "Waiting for a receiver or a recording.")
        station.startAudioRecording()
        XCTAssertFalse(station.isRecordingAudio, "there is no sound to record")
        XCTAssertNotNil(station.errorMessage)
        station.setListenMode(.analog(.am))
        XCTAssertFalse(decoders.isDStarLive)
        decoders.settings.dstarLive = true
        XCTAssertTrue(decoders.isDStarLive)
    }

    /// Listening to a carrier picks a mode for it, but D-STAR looks like
    /// narrow FM or data, so that must not end a D-STAR session.
    func testListeningToACarrierKeepsDStarWhereItCouldBeDStar() async {
        func listen(to modulation: ModulationClass, width: Double, at hertz: Double) {
            station.pickListenMode(.digital(.dstar))
            XCTAssertNil(station.listenModeNote, "a mode picked by hand has no note")
            let estimate = ModulationEstimate(modulation: modulation, reason: "test")
            station.applyListenSuggestion(StationController.suggestListening(estimate: estimate, width: width, at: hertz,
                                                                             usual: station.usualListening(at: hertz)), at: hertz)
        }
        for modulation in [ModulationClass.fm, .fsk, .other] {
            listen(to: modulation, width: 7_000, at: 145.45e6)
            XCTAssertEqual(station.audio.mode, .digital(.dstar), "\(modulation)")
            XCTAssertEqual(station.audio.demod.bandwidth, 12_500)
            XCTAssertEqual(station.listenModeNote, "Kept D-STAR: this signal could be D-STAR")
        }
        listen(to: .am, width: 8_000, at: 145.45e6)
        XCTAssertEqual(station.audio.mode, .analog(.am), "measured as something else")
        listen(to: .fm, width: 180_000, at: 98.1e6)
        XCTAssertEqual(station.audio.mode, .analog(.wfm))
        listen(to: .fm, width: 11_000, at: 162.4e6)
        XCTAssertEqual(station.audio.mode, .analog(.nfm), "D-STAR is not decoded there")
        // Without D-STAR picked, nothing changes: a carrier sets the mode.
        station.pickListenMode(.analog(.am))
        station.applyListenSuggestion(ListenSuggestion(mode: .nfm, reason: "measured as FM", maybeDigital: true), at: 145.45e6)
        XCTAssertEqual(station.audio.mode, .analog(.nfm))
        XCTAssertEqual(station.listenModeNote, "Set to NFM automatically: measured as FM")
    }

    func testTheModeIsSaved() async throws {
        var audio = AudioSettings()
        audio.setMode(.digital(.dstar))
        let back = try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(audio))
        XCTAssertEqual(back.mode, .digital(.dstar))
        // Settings from before digital modes.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AudioSettings())) as? [String: Any])
        old["digital"] = nil
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONSerialization.data(withJSONObject: old)).mode, .analog(.am))
        for mode in ListenMode.allCases { XCTAssertEqual(ListenMode(id: mode.id), mode) }
        XCTAssertNil(ListenMode(id: "dmr"))
    }

    func testDStarIsSilent() async throws {
        // A plain FM tone, which NFM turns into sound and D-STAR must not.
        let rate = 48_000.0, center = 145.6e6
        var iq = [Float](), phase = 0.0
        for k in 0 ..< Int(rate) {
            phase += 2 * .pi * 2_000 * sin(2 * .pi * 1_000 * Double(k) / rate) / rate
            iq += [Float(0.5 * cos(phase)), Float(0.5 * sin(phase))]
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writer = try SigMFWriter(baseURL: folder.appendingPathComponent("tone"), sampleRate: rate, centerFrequency: center, startDate: Date())
        try writer.append(iq)
        _ = try writer.finish()
        station.openRecording(url: folder.appendingPathComponent("tone.sigmf-meta"))
        station.fileSource?.loops = true
        func audible() async throws -> Bool {
            station.setVFO(center)
            station.setAudioEnabled(true)
            // Blocks under way still have the mode before.
            try await Task.sleep(for: .milliseconds(400))
            let before = station.audioTotals.audible
            try await Task.sleep(for: .milliseconds(800))
            return station.audioTotals.audible > before
        }
        station.setListenMode(.analog(.nfm))
        let fm = try await audible()
        XCTAssertTrue(fm)
        station.setListenMode(.digital(.dstar))
        let dstar = try await audible()
        XCTAssertFalse(dstar)
    }

    #if os(macOS) || os(Linux)
    func testWhereHDRadioIsOffered() async {
        var audio = AudioSettings()
        audio.setMode(.analog(.wfm))
        audio.demod.vfoFrequency = 90.9e6
        XCTAssertTrue(HDRadio.isOffered(audio))
        audio.demod.vfoFrequency = 162.4e6
        XCTAssertFalse(HDRadio.isOffered(audio))
        audio.demod.vfoFrequency = 90.9e6
        audio.setMode(.analog(.nfm))
        XCTAssertFalse(HDRadio.isOffered(audio))
        let hd = station.decoders.hdRadio
        XCTAssertEqual(hd.listenStatus, "Playing FM.")
        XCTAssertEqual(hd.programs.map(\.name), ["HD1"])
        hd.program = 2
        XCTAssertEqual(hd.programs.map(\.name), ["HD1", "HD3"])
    }

    func testTheInstallScript() async throws {
        // A stand-in for Homebrew, in a folder whose name needs quoting.
        let bin = folder.appendingPathComponent("it's a bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let repository = folder.appendingPathComponent("repository"), brew = bin.appendingPathComponent("brew")
        func fakeBrew(exit code: Int) throws {
            let text = "#!/bin/bash\nif [ \"$1\" = --repository ]; then echo '\(repository.path)'; exit 0; fi\necho \"$@\" >> '\(folder.path)/calls'\nexit \(code)\n"
            try text.write(to: brew, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
        }
        XCTAssertNil(HDRadioInstaller.brewFolder([bin.path]))
        try fakeBrew(exit: 0)
        XCTAssertEqual(HDRadioInstaller.brewFolder([bin.path]), bin.path)
        let installer = HDRadioInstaller()
        var installed = false, scripts: [URL] = []
        func run() async throws {
            installer.start(brewFolder: bin.path, open: { file in
                scripts.append(file)
                let process = Process()
                process.executableURL = file
                process.standardOutput = FileHandle.nullDevice
                return (try? process.run()) != nil
            }, installed: { installed = true })
            XCTAssertEqual(installer.state, .running)
            let deadline = Date().addingTimeInterval(20)
            while installer.state == .running, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await run()
        XCTAssertEqual(installer.state, .idle)
        XCTAssertTrue(installed)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8), "install local/nrsc5/nrsc5\n")
        let recipe = repository.appendingPathComponent("Library/Taps/local/homebrew-nrsc5/Formula/nrsc5.rb")
        XCTAssertTrue(try String(contentsOf: recipe, encoding: .utf8).hasPrefix("class Nrsc5 < Formula\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scripts[0].path), "nothing is left behind")

        installed = false
        try fakeBrew(exit: 1)
        try await run()
        XCTAssertFalse(installed)
        guard case .failed = installer.state else { return XCTFail("\(installer.state)") }
        installer.start(brewFolder: bin.path, open: { _ in false }, installed: {})
        guard case .failed = installer.state else { return XCTFail("\(installer.state)") }
    }
    #endif
}
#endif
