// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTIdentify
@testable import SIGINTMeasure
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// ALE and MIL-STD-188-110A in a wide HF capture: boxed, measured, checked
/// and named as the inspector does it.
@MainActor
final class SignalCheckTests: XCTestCase {
    private let rate = 48_000.0
    private let center = 13.93e6
    /// Dial frequency of the test signals (upper sideband).
    private let dial = 13.927e6
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A box 4 kHz wide and `seconds` long with the signal in the middle of
    /// it, measured in an inspector. SNR in 2500 Hz.
    private func inspect(_ wave: [Float], snr: Double, seconds: Double, station: StationController) async throws -> InspectorController {
        var generator = SystemRandomNumberGenerator()
        let n = Int(seconds * rate), first = max(0, (n - wave.count / 2) / 2)
        let noise = 0.001, amplitude = Float(noise * (2_500 / rate).squareRoot() * pow(10, snr / 20))
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< n {
            let r = noise * (-log(Double.random(in: 1e-12 ..< 1, using: &generator))).squareRoot()
            let a = Double.random(in: 0 ..< 2 * Double.pi, using: &generator)
            iq[2 * i] = Float(r * cos(a))
            iq[2 * i + 1] = Float(r * sin(a))
        }
        for i in 0 ..< min(wave.count, 2 * (n - first)) { iq[2 * first + i] += amplitude * wave[i] }
        let slice = RollingIQBuffer.Slice(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0, channel: 0,
                                          missingSamples: 0, tooOldSamples: 0, retuned: false)
        let region = WaterfallRegion(channel: 0, frequency: (dial - 300) ... (dial + 3_700), lines: 0 ... 10, time: 0 ... seconds,
                                     samples: 0 ..< n, sampleRate: rate)
        let extracted = try XCTUnwrap(ExtractedRegion(region: region, slice: slice) { Double($0) })
        let inspector = InspectorController(id: 1, station: station, region: region)
        inspector.use(extracted)
        await inspector.measure()
        return inspector
    }

    private func makeStation() -> StationController {
        StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 16,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func strongest(_ inspector: InspectorController) throws -> SignalMatches {
        let id = try XCTUnwrap(inspector.signalList.first?.signalID)
        return try XCTUnwrap(inspector.matches[id])
    }

    func testABoxedSoundingIsNamed() async throws {
        var rng = SystemRandomNumberGenerator()
        let station = makeStation()
        let wave = HFModemTestSignal.ale(words: 3, rate: rate, offset: dial + 1_625 - center, rng: &rng)
        let match = try strongest(await inspect(wave, snr: 12, seconds: 3, station: station))
        XCTAssertEqual(match.headline, "ALE")
        let details = try XCTUnwrap(match.confirmed).details
        XCTAssertTrue(details.contains { $0.contains("USB) on 13927.0") || $0.contains("USB) on 13926.9") }, "\(details)")
        XCTAssertTrue(details.contains { $0.contains("No message or address was read") })
    }

    func testABoxedModemIsNamed() async throws {
        var rng = SystemRandomNumberGenerator()
        let station = makeStation()
        let symbols = HFModemTestSignal.serialTone(.slow, seconds: 2, rng: &rng)
        let wave = HFModemTestSignal.psk(symbols, rate: rate, offset: dial + 1_800 - center)
        let match = try strongest(await inspect(wave, snr: 12, seconds: 3, station: station))
        XCTAssertEqual(match.headline, "MIL-STD-188-110A modem, 150 to 1200 bit/s")
    }

    /// As wide as a voice or a modem, but neither ALE nor 110A.
    func testAnotherSignalOfThatWidthKeepsNoName() async throws {
        let station = makeStation()
        let symbols = (0 ..< 5_000).map { _ in UInt8.random(in: 0 ..< 8) }
        let wave = HFModemTestSignal.psk(symbols, rate: rate, offset: dial + 1_800 - center)
        let match = try strongest(await inspect(wave, snr: 20, seconds: 3, station: station))
        XCTAssertNil(match.confirmed)
        XCTAssertFalse(match.headline.contains("ALE") || match.headline.contains("110A"), match.headline)
        XCTAssertTrue(match.checks.contains { $0.headline.hasPrefix("Not MIL-STD-188-110A modem") }, "\(match.checks.map(\.headline))")
    }

    /// Frequency and width alone never name either, before or without a check.
    func testAVoiceWideSignalIsOnlyACandidate() throws {
        let missing = Parameter.notMeasured(reason: "test")
        func hz(_ value: Double, _ uncertainty: Double) -> Parameter { .measured(MeasuredValue(value, uncertainty: uncertainty, unit: .hertz)) }
        for width in [2_100.0, 2_700] {
            let bandwidth = BandwidthMeasurement(minus3dB: missing, minus26dB: missing, occupied99: hz(width, 30), centroid: hz(14.25e6, 20),
                                                 peakSNRDB: 20)
            let report = SignalReport(id: 1, family: .continuous, familyReason: "test", firstSeen: 0, lastSeen: 1,
                                      centerFrequency: hz(14.25e6, 20), bandwidth: bandwidth, power: missing, snr: missing)
            let match = try XCTUnwrap(SignalMatching.matches(for: [report], centerKnown: true)[1])
            XCTAssertEqual(match.headline, "Unknown")
            XCTAssertFalse(match.identification.unconfirmed.isEmpty)
        }
    }

    func testAMissIsNotWordedAsANo() {
        var result = Recognition(recognizerID: "ale-2g", verdict: .cannotTell(.tooWeak), snrDB: 1, neededSNRDB: 6, heardSeconds: 0.5,
                                 neededSeconds: 0.784)
        func words() -> String { SignalCheck(id: "ale-2g", name: "ALE", outcome: .checked(result)).headline }
        XCTAssertEqual(words(), "Can't tell if it is ALE: its SNR is 1 dB in 2500 Hz, and about 6 dB is needed to be sure.")
        result.verdict = .cannotTell(.tooShort)
        XCTAssertEqual(words(), "Can't tell if it is ALE: the box holds 0.5 s, and at least 0.8 s is needed.")
    }
}
#endif
