// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTIdentify
@testable import SIGINTMeasure
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

/// Measured signals compared with the signature library, as the inspector
/// shows them.
@MainActor
final class SignalMatchingTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStation() -> StationController {
        StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 16,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func hz(_ value: Double, _ uncertainty: Double) -> Parameter {
        .measured(MeasuredValue(value, uncertainty: uncertainty, unit: .hertz))
    }

    private func report(id: Int = 1, center: Parameter, occupied: Parameter) -> SignalReport {
        let missing = Parameter.notMeasured(reason: "test")
        let width = BandwidthMeasurement(minus3dB: missing, minus26dB: missing, occupied99: occupied, centroid: center, peakSNRDB: 20)
        return SignalReport(id: id, family: .continuous, familyReason: "test", firstSeen: 0, lastSeen: 1, centerFrequency: center,
                            bandwidth: width, power: missing, snr: missing)
    }

    /// Two over-the-horizon style sweeps, one of them in the library, cut
    /// to a box around `offset`.
    private func sweep(startOffset: Double, stopOffset: Double, repetition: Double) throws -> (WaterfallRegion, ExtractedRegion) {
        let scene = SynthScene(
            sampleRate: 500_000, centerFrequencyHz: 12_000_000, duration: 1, seed: 4, noisePowerDBFS: -60,
            emitters: [.sweep(SweepSpec(id: "sweep", label: "sweep", startOffsetHz: startOffset, stopOffsetHz: stopOffset,
                                        repetitionHz: repetition, level: .snr(20)))],
            description: "One sweep")
        let rendered = try SynthRenderer.render(scene)
        let offset = (startOffset + stopOffset) / 2
        let width = 3 * abs(stopOffset - startOffset)
        let channel = try XCTUnwrap(Channel(from: rendered.samples, sampleRate: 500_000, offset: offset, bandwidth: width))
        let center = 12_000_000 + offset
        let region = WaterfallRegion(channel: 0, frequency: (center - width / 2) ... (center + width / 2), lines: 0 ... 10, time: 0 ... 1,
                                     samples: 0 ..< 500_000, sampleRate: 500_000)
        return (region, ExtractedRegion(region: region, samples: channel.samples, sampleRate: channel.sampleRate,
                                        centerFrequency: center, centerKnown: true, bandwidth: width))
    }

    func testMeasuringASweepNamesIt() async throws {
        let (region, extracted) = try sweep(startOffset: -10_000, stopOffset: 10_000, repetition: 50)
        let station = makeStation()
        let inspector = InspectorController(id: 1, station: station, region: region)
        inspector.use(extracted)
        await inspector.measure()
        let swept = try XCTUnwrap(inspector.matches.values.first { $0.identification.report.family == .swept })
        XCTAssertEqual(swept.identification.candidates.first?.signatureID, "pluto-ii-oth", swept.headline)
        XCTAssertTrue(swept.headline.contains("PLUTO II"), swept.headline)
        // The measurements stay, and every match belongs to a measured signal.
        XCTAssertFalse(inspector.measurements.isEmpty)
        let measured = Set(inspector.measurements.compactMap(\.signalID))
        XCTAssertTrue(Set(inspector.matches.keys).isSubset(of: measured))
        let evidence = try XCTUnwrap(swept.identification.candidates.first?.evidence)
        XCTAssertTrue(evidence.contains { $0.parameter == "sweepSpan" && $0.outcome == .consistent })
    }

    /// The Mac checklist (A5) names what these two sweeps should be called.
    func testTheOverTheHorizonSceneReadsAsTheChecklistSays() async throws {
        let scene = try XCTUnwrap(ScenePresets.scene(named: "oth"))
        let rendered = try SynthRenderer.render(scene)
        let station = makeStation()
        for (offset, width, expected) in [(-160_000.0, 70_000.0, "Unknown"), (-20_000.0, 120_000.0, "Likely Chinese OTH-SW")] {
            let channel = try XCTUnwrap(Channel(from: rendered.samples, sampleRate: 500_000, offset: offset, bandwidth: width))
            let center = 14_000_000 + offset
            let region = WaterfallRegion(channel: 0, frequency: (center - width / 2) ... (center + width / 2), lines: 0 ... 10, time: 0 ... 1,
                                         samples: 0 ..< 500_000, sampleRate: 500_000)
            let inspector = InspectorController(id: 1, station: station, region: region)
            inspector.use(ExtractedRegion(region: region, samples: channel.samples, sampleRate: channel.sampleRate,
                                          centerFrequency: center, centerKnown: true, bandwidth: width))
            await inspector.measure()
            let swept = try XCTUnwrap(inspector.matches.values.first { $0.identification.report.family == .swept })
            XCTAssertTrue(swept.headline.hasPrefix(expected), swept.headline)
        }
    }

    func testAnOddSweepIsUnknown() async throws {
        let (region, extracted) = try sweep(startOffset: -12_500, stopOffset: 12_500, repetition: 30)
        // The inspector does not keep its station alive.
        let station = makeStation()
        let inspector = InspectorController(id: 1, station: station, region: region)
        inspector.use(extracted)
        await inspector.measure()
        let swept = try XCTUnwrap(inspector.matches.values.first { $0.identification.report.family == .swept })
        XCTAssertEqual(swept.headline, "Unknown")
        XCTAssertEqual(swept.libraryCoversFrequency, true)
        XCTAssertFalse(swept.identification.rejected.isEmpty)
    }

    func testUnknownSaysWhenTheLibraryHasNothingThere() async throws {
        let found = try SignalMatching.matches(for: [report(center: hz(225.1e6, 50), occupied: hz(180_000, 500))], centerKnown: true)
        let match = try XCTUnwrap(found[1])
        XCTAssertEqual(match.headline, "Unknown")
        XCTAssertEqual(match.libraryCoversFrequency, false)
        XCTAssertTrue(match.summary.contains("no entry at this frequency"), match.summary)
    }

    /// A run of bursts is named as in the Detections list; one or two, or a
    /// rare one, are not a run.
    func testARunOfBurstsIsABurstySignal() async throws {
        let none = Parameter.notMeasured(reason: "test")
        for (count, seconds, bursty) in [(6, 8.0, true), (5, 8.0, false), (6, 60.0, false), (60, 60.0, true)] {
            var bursts = report(center: hz(225.1e6, 50), occupied: hz(180_000, 500))
            bursts.family = .burst
            bursts.firstSeen = 0
            bursts.lastSeen = seconds
            bursts.pulses = PulseTrainReport(pulseCount: count, pulseWidth: .measured(MeasuredValue(0.2, uncertainty: 0.01, unit: .seconds)),
                                             riseTime: none, amplitude: none, intrapulseChirpRate: none, pulseToPulseFrequencySpread: none,
                                             pri: PRIAnalysis(pattern: .irregular, pulseCount: count, missedPulses: 0, silences: 0, outliers: 0,
                                                              meanPRI: none, meanPRF: none, jitterPercent: none, staggerLevels: [],
                                                              framePeriod: none, dwells: [], slideRate: none, dutyCycle: none,
                                                              explanation: "test"), groupingBasis: "test")
            let match = try XCTUnwrap(try SignalMatching.matches(for: [bursts], centerKnown: true)[1])
            XCTAssertEqual(match.headline, bursty ? "Bursty signal" : "Unknown", "\(count) in \(seconds) s")
            XCTAssertEqual(RegionMeasurement.label(bursts, duration: seconds), bursty ? "Signal 1 (bursty signal)" : "Signal 1 (burst)")
        }
    }

    func testOffsetsAreNotComparedWithRealFrequencies() async throws {
        // 1 MHz from the middle of an uncalibrated capture is not 1 MHz AM.
        let am = report(center: hz(1.0e6, 5), occupied: hz(9_000, 50))
        let known = try XCTUnwrap(SignalMatching.matches(for: [am], centerKnown: true)[1])
        XCTAssertEqual(known.headline, "Likely AM broadcast")
        XCTAssertEqual(SignalMatches.fit(try XCTUnwrap(known.matches.first)), "2 of 2 values confirmed")
        let unknown = try XCTUnwrap(SignalMatching.matches(for: [am], centerKnown: false)[1])
        XCTAssertNotEqual(unknown.identification.status, .identified)
        XCTAssertNil(unknown.identification.report.centerFrequency.value)
        XCTAssertNil(unknown.libraryCoversFrequency)
    }

    func testAnFT8MatchOffersItsDecoder() async throws {
        let ft8 = report(center: hz(14_075_500, 2), occupied: hz(50, 3))
        let match = try XCTUnwrap(SignalMatching.matches(for: [ft8], centerKnown: true)[1])
        XCTAssertEqual(match.headline, "Likely FT8")
        XCTAssertEqual(match.decoders, [.ft8])
        // Long band lists are shortened to the closest band, at full precision.
        let evidence = try XCTUnwrap(match.matches.first?.evidence.first { $0.parameter == "centerFrequency" })
        XCTAssertTrue(evidence.explanation.contains("14.0755 MHz"), evidence.explanation)
        XCTAssertTrue(evidence.explanation.contains("14.0741 MHz to 14.0771 MHz (the closest of 11 ranges)"), evidence.explanation)

        let decoders = makeStation().decoders
        XCTAssertFalse(decoders.isLive(.ft8))
        decoders.turnOn(.ft8)
        XCTAssertTrue(decoders.settings.ft8Live)
        XCTAssertFalse(decoders.settings.wsprLive)
    }

    func testADecoderTheAppLacksIsNotOffered() async throws {
        let hfdl = report(center: hz(8_900_000, 5), occupied: hz(2_400, 50))
        let match = try XCTUnwrap(SignalMatching.matches(for: [hfdl], centerKnown: true)[1])
        XCTAssertEqual(match.identification.candidates.first?.decoder, "hfdl")
        XCTAssertEqual(match.decoders, [])
    }
}
#endif
