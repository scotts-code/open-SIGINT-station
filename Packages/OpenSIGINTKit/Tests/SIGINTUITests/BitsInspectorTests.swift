// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTFrames
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

/// The Bits tab's controller path: traces, cursors and bits from a region,
/// and saving refused until Save decoded bits is on.
@MainActor
final class BitsInspectorTests: XCTestCase {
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

    /// The OOK pulse-width emitter of the "ism" scene, cut out as a region.
    private func ookRegion(centerKnown: Bool = true) throws -> (ExtractedRegion, EmitterTruth) {
        let rendered = try SynthRenderer.render(ScenePresets.ism())
        let truth = try XCTUnwrap(rendered.truth.emitter(id: "ook-pwm"))
        let rate = rendered.truth.sampleRate
        let packet = try XCTUnwrap(truth.packet)
        let channel = try XCTUnwrap(Channel(from: rendered.samples, sampleRate: rate, offset: truth.carrierOffsetHz,
                                            bandwidth: max(4 * packet.symbolRate, 1.6 * truth.bandwidthHz)))
        let half = channel.bandwidth / 2
        let region = WaterfallRegion(channel: 0, frequency: (truth.carrierHz - half) ... (truth.carrierHz + half), lines: 0 ... 10,
                                     time: 0 ... 1, samples: 0 ..< rendered.samples.count / 2, sampleRate: rate)
        let extracted = ExtractedRegion(region: region, samples: channel.samples, sampleRate: channel.sampleRate,
                                        centerFrequency: truth.carrierHz, centerKnown: centerKnown, bandwidth: channel.bandwidth,
                                        startTime: 800_000_000)
        return (extracted, truth)
    }

    func testBitsTabDecodesTheWeatherStationStyleSignal() async throws {
        let station = makeStation()
        let (extracted, truth) = try ookRegion()
        let inspector = InspectorController(id: 1, station: station, region: extracted.region)
        inspector.use(extracted)
        inspector.lineCode = .pwm
        XCTAssertEqual(inspector.effectiveBitsSettings.steps, [.pwm])
        await inspector.analyzeFrames()

        let analysis = try XCTUnwrap(inspector.frameAnalysis)
        XCTAssertEqual(analysis.measurement.modulation, .ook)
        let frames = analysis.bits.messages
        XCTAssertEqual(frames.count, truth.bursts.count)
        for (frame, burst) in zip(frames, truth.bursts) { XCTAssertEqual(frame.bits.bitString, burst.bits) }
        XCTAssertFalse(inspector.constellation.isEmpty)

        // Cursors start from the measured rate and agree with it and the truth.
        let cursors = try XCTUnwrap(inspector.cursors)
        let resolution = inspector.cursorResolution(secondsPerPixel: 0)
        XCTAssertEqual(resolution, 1 / extracted.sampleRate, accuracy: 1e-12)
        let rate = try XCTUnwrap(cursors.rate(edgeResolution: resolution).value)
        XCTAssertEqual(rate.value, try XCTUnwrap(truth.packet).symbolRate, accuracy: 0.02 * rate.value)

        // Saving is off by default: both exports refuse.
        XCTAssertFalse(station.bitsSaving.enabled)
        XCTAssertThrowsError(try inspector.bitsCSV()) { XCTAssertEqual($0 as? FrameExport.ExportError, .savingOff) }
        XCTAssertThrowsError(try inspector.bitsPcap())
        station.historySettings.saveDecodedBits = true
        let csv = try inspector.bitsCSV()
        XCTAssertEqual(csv.split(separator: "\n").count, frames.count + 1)
        let pcap = try inspector.bitsPcap()
        XCTAssertGreaterThan(pcap.count, 24 + frames.count * (16 + FrameExport.headerLength))
    }

    func testTracesTabLocksAndRelocksWhenTheChoicesChange() async throws {
        let station = makeStation()
        let (extracted, truth) = try ookRegion(centerKnown: false)
        let inspector = InspectorController(id: 3, station: station, region: extracted.region)
        inspector.use(extracted)
        await inspector.analyzeFrames()
        // Bits are blocked here (no RF frequency) but the loops still measure.
        let lock = try XCTUnwrap(inspector.signalLock)
        XCTAssertNil(lock.carrier, "an OOK channel gets no automatic carrier loop")
        XCTAssertTrue(inspector.lockOverviews.isEmpty)
        let rate = try XCTUnwrap(lock.timing?.symbolRate.value)
        XCTAssertTrue(rate.agrees(with: try XCTUnwrap(truth.packet).symbolRate), "\(rate.value) ± \(rate.standardUncertainty)")
        XCTAssertFalse(lock.constellation.isEmpty)

        inspector.lockSettings.carrier = .bpsk
        inspector.lockSettings.timing = .off
        await inspector.updateLock()
        XCTAssertNotNil(inspector.signalLock?.carrier)
        XCTAssertNil(inspector.signalLock?.timing)
        XCTAssertEqual(inspector.lockOverviews.count, 2)
    }

    func testUnknownFrequencyMeasuresButDoesNotSlice() async throws {
        let station = makeStation()
        let (extracted, _) = try ookRegion(centerKnown: false)
        let inspector = InspectorController(id: 2, station: station, region: extracted.region)
        inspector.use(extracted)
        await inspector.analyzeFrames()
        let analysis = try XCTUnwrap(inspector.frameAnalysis)
        XCTAssertNotNil(analysis.measurement.symbolRate.value, "externals are always measured")
        guard case .blocked = analysis.bits else { return XCTFail("bits must be blocked without an RF frequency") }
    }

    func testSaveDecodedBitsIsRememberedAndOffByDefault() throws {
        XCTAssertFalse(HistorySettings().saveDecodedBits)
        var settings = HistorySettings()
        settings.saveDecodedBits = true
        let decoded = try JSONDecoder().decode(HistorySettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.saveDecodedBits)
        let old = try JSONDecoder().decode(HistorySettings.self, from: Data("{}".utf8))
        XCTAssertFalse(old.saveDecodedBits)
    }
}
#endif
