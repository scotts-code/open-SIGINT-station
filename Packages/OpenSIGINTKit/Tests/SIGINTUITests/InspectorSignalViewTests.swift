// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTFrames
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

/// The inspector's Signal tab: cropping to the box, the colour range,
/// signals placed for marking, picking them, and slices.
@MainActor
final class InspectorSignalViewTests: XCTestCase {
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

    func testCropKeepsOnlyTheBinsInsideTheBox() async throws {
        let line = (0 ..< 1_024).map { Float($0) }
        let cropped = InspectorMath.crop([line], sampleRate: 666_667, bandwidth: 237_089)
        let kept = try XCTUnwrap(cropped.first)
        XCTAssertEqual(Double(kept.count), 237_089 / 666_667 * 1_024, accuracy: 1)
        // Centered on DC (bin 512).
        XCTAssertEqual(Double(kept[kept.count / 2]), 512, accuracy: 1)
        // No crop when the box is as wide as the rate.
        XCTAssertEqual(InspectorMath.crop([line], sampleRate: 1e6, bandwidth: 1e6).first?.count, 1_024)
    }

    func testColourRangeFollowsTheLinesNotTheirAverage() async throws {
        // A burst 25 dB over a -70 dB floor, on in a third of the lines and
        // across most of the band: an average-based fit put its ceiling
        // under the burst's own cells, so the burst filled the top colours.
        var lines: [[Float]] = []
        var random = SystemRandomNumberGenerator()
        for row in 0 ..< 300 {
            let on = row % 3 == 0
            lines.append((0 ..< 256).map { bin in
                let jitter = Float.random(in: -3 ... 3, using: &random)
                return (on && bin > 20 && bin < 236 ? -45 : -70) + jitter
            })
        }
        let scale = try XCTUnwrap(InspectorMath.fittedScale(lines))
        XCTAssertLessThan(scale.floorDB, -70)
        XCTAssertGreaterThan(scale.floorDB, -80)
        // The burst's typical level sits below the top colour, so its texture shows.
        XCTAssertLessThan(scale.level(-45), 0.95)
        XCTAssertGreaterThan(scale.ceilingDB, -45)
    }

    func testSlicesProfileTheWaterfall() async throws {
        // 4 lines (newest first) x 8 columns; value = 10 * row + column.
        let lines: [[Float]] = (0 ..< 4).map { row in (0 ..< 8).map { Float(10 * row + $0) } }
        XCTAssertEqual(InspectorMath.across(lines, y: 0.3), lines[1])
        // Down: oldest first.
        XCTAssertEqual(InspectorMath.down(lines, x: 0.5), [34, 24, 14, 4])
        // A flat line along the top row.
        let flat = InspectorMath.along(lines, slice: WaterfallSlice(x0: 0, y0: 0, x1: 0.99, y1: 0))
        XCTAssertEqual(flat.first ?? 0, 0, accuracy: 0.01)
        XCTAssertEqual(flat.last ?? 0, 7, accuracy: 0.01)
        // A diagonal climbs through rows and columns.
        let diagonal = InspectorMath.along(lines, slice: WaterfallSlice(x0: 0, y0: 0, x1: 0.99, y1: 0.99))
        XCTAssertLessThan(diagonal.first ?? 99, diagonal.last ?? -99)
        // Width averages across; a point slice snaps nothing.
        var wide = WaterfallSlice(x0: 0, y0: 0.5, x1: 0.99, y1: 0.5)
        wide.width = 3
        XCTAssertEqual(InspectorMath.along(lines, slice: wide).count, InspectorMath.along(lines, slice: WaterfallSlice(x0: 0, y0: 0.5, x1: 0.99, y1: 0.5)).count)
        XCTAssertTrue(WaterfallSlice(x: 0.2, y: 0.4).isPoint)
        let snapped = WaterfallSlice(x0: 0.1, y0: 0.1, x1: 0.9, y1: 0.2).snapped(columns: 100, rows: 100)
        XCTAssertEqual(snapped.y1, snapped.y0)
    }

    func testPhaseOverviewAveragesInsteadOfFillingTheColumn() async throws {
        // A steady phase of 1 rad with small noise: min/max columns of the
        // wrapped phase stay narrow here, but a carrier turning within each
        // column filled -π to π. The circular mean keeps the steady phase and
        // leaves a fast-turning stretch blank.
        let n = 40_000
        var phase = [Float](repeating: 0, count: n)
        for i in 0 ..< n {
            if i < n / 2 {
                phase[i] = 1 + Float.random(in: -0.1 ... 0.1)
            } else {
                var a = Double(i) * 0.9
                a -= 2 * Double.pi * (a / (2 * Double.pi)).rounded()
                phase[i] = Float(a)
            }
        }
        let amplitude = [Float](repeating: 1, count: n)
        let overview = TraceOverview(phase: phase, amplitude: amplitude, columns: 100)
        XCTAssertEqual(overview.minimum[10], 1, accuracy: 0.05)
        XCTAssertTrue(overview.minimum[90].isNaN)
        let reduced = overview.reduced(to: 10)
        XCTAssertEqual(reduced.minimum[1], 1, accuracy: 0.05)
        XCTAssertTrue(reduced.minimum[9].isNaN)
    }

    func testMeasuredSignalsSitInsideTheBoxAndCanBePicked() async throws {
        let rendered = try SynthRenderer.render(ScenePresets.ism())
        let truth = try XCTUnwrap(rendered.truth.emitter(id: "ook-pwm"))
        let rate = rendered.truth.sampleRate
        let packet = try XCTUnwrap(truth.packet)
        let width = max(4 * packet.symbolRate, 1.6 * truth.bandwidthHz)
        let channel = try XCTUnwrap(Channel(from: rendered.samples, sampleRate: rate, offset: truth.carrierOffsetHz, bandwidth: width))
        XCTAssertGreaterThan(channel.sampleRate, 1.5 * width, "the cut-out is oversampled, with skirts beyond the box")
        let half = width / 2
        let box = (truth.carrierHz - half) ... (truth.carrierHz + half)
        let region = WaterfallRegion(channel: 0, frequency: box, lines: 0 ... 10, time: 0 ... 1,
                                     samples: 0 ..< rendered.samples.count / 2, sampleRate: rate)
        let extracted = ExtractedRegion(region: region, samples: channel.samples, sampleRate: channel.sampleRate,
                                        centerFrequency: truth.carrierHz, centerKnown: true, bandwidth: width,
                                        noise: NoiseReference(samples: rendered.samples, sampleRate: rate,
                                                              band: (truth.carrierOffsetHz - half) ... (truth.carrierOffsetHz + half)))
        let result = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil)
        XCTAssertFalse(result.signals.isEmpty)
        for signal in result.signals {
            XCTAssertGreaterThan(signal.frequency.upperBound, box.lowerBound - 0.05 * width, signal.label)
            XCTAssertLessThan(signal.frequency.lowerBound, box.upperBound + 0.05 * width, signal.label)
            XCTAssertGreaterThanOrEqual(signal.time.lowerBound, -0.01)
        }
        // Every signal row carries its signal's id.
        for row in result.rows { XCTAssertNotNil(row.signalID, row.name) }
        XCTAssertFalse(result.rows.contains { $0.note.contains("1 pulses") || $0.note.contains("1 sweeps") })

        // Picking: by frequency and time, which opens the signal's line.
        let inspector = InspectorController(id: 1, station: makeStation(), region: region)
        inspector.use(extracted)
        inspector.show(rows: result.rows, signals: result.signals, reports: result.reports)
        let signal = try XCTUnwrap(result.signals.last)
        let middle = (signal.frequency.lowerBound + signal.frequency.upperBound) / 2
        let picked = inspector.selectSignal(atFrequency: middle, time: (signal.time.lowerBound + signal.time.upperBound) / 2,
                                            frequencySlack: 10)
        XCTAssertNotNil(picked)
        let line = try XCTUnwrap(inspector.signalList.first { $0.signalID == picked })
        XCTAssertTrue(inspector.openItems.contains(line.id))
        XCTAssertEqual(line.rows, result.rows.filter { $0.signalID == picked })
        XCTAssertEqual(inspector.highlightedSignalID, picked)
        inspector.hoveredSignalID = 999
        XCTAssertEqual(inspector.highlightedSignalID, 999)
        // Clicking empty band clears the pick.
        XCTAssertNil(inspector.selectSignal(atFrequency: box.lowerBound - 10 * width, time: nil))
        XCTAssertNil(inspector.selectedSignalID)
        XCTAssertEqual(inspector.signalList.count, result.reports.count)
    }
}
#endif
