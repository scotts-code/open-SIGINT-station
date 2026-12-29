// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class BackgroundStatisticsTests: XCTestCase {
    /// Deterministic uniform numbers in -1...1.
    private struct Noise {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: state >> 11) % 2_000_001) / 1_000_000 - 1
        }
    }

    /// Lines over 9-11 MHz: floor at `floor(t)` +/- 2 dB, a steady carrier
    /// in columns 2000..<2050 at -60 dB, one line a second.
    private func lines(count: Int, floor: (Int) -> Float) -> [HistoryLine] {
        var noise = Noise()
        return (0 ..< count).map { n in
            var levels = [Float](repeating: 0, count: 4_096)
            for c in levels.indices { levels[c] = floor(n) + 2 * noise.next() }
            for c in 2_000 ..< 2_050 { levels[c] = -60 }
            return HistoryLine(time: Double(n), sampleIndex: n * 1_000, samplesPerLine: 4_096, centerFrequency: 10e6,
                               sampleRate: 2e6, levels: DisplayHistory.quantize(levels), floorDB: -120, ceilingDB: -40)
        }
    }

    func testPercentilesOccupancyAndFloor() throws {
        let stats = try XCTUnwrap(BackgroundStatistics(lines: lines(count: 120) { _ in -100 }, columns: 1_024))
        XCTAssertEqual(stats.lineCount, 120)
        XCTAssertEqual(stats.frequencies.count, 1_024)
        let median = try XCTUnwrap(stats.curve(0.5))
        let p10 = try XCTUnwrap(stats.curve(0.1))
        let p90 = try XCTUnwrap(stats.curve(0.9))
        // Quiet column: median near -100, 10-90 % spread about 3.2 dB of the 4 dB uniform range.
        XCTAssertEqual(median[100], -100, accuracy: 1)
        XCTAssertEqual(p90[100] - p10[100], 3.2, accuracy: 1.2)
        // Carrier columns (2000..<2050 of 4096 is output 500..<512).
        XCTAssertEqual(median[505], -60, accuracy: 1)
        XCTAssertEqual(stats.occupancy[505], 1, accuracy: 0.01)
        XCTAssertEqual(stats.occupancy[100], 0, accuracy: 0.01)
        XCTAssertEqual(stats.noiseFloorDB, -101.6, accuracy: 1)
        // A minute of steady floor: no drift to speak of, small spread.
        XCTAssertEqual(try XCTUnwrap(stats.floorDriftDBPerHour), 0, accuracy: 15)
        XCTAssertLessThan(stats.floorSpreadDB, 1.5)
        XCTAssertEqual(stats.lineOccupancy[0], 50 / 4_096, accuracy: 0.002)
    }

    func testFloorDriftAndZones() throws {
        // Floor rises 1 dB over 600 lines (one a second): +6 dB per hour.
        let all = lines(count: 600) { n in -100 + Float(n) / 600 }
        let stats = try XCTUnwrap(BackgroundStatistics(lines: all, columns: 256))
        XCTAssertEqual(try XCTUnwrap(stats.floorDriftDBPerHour), 6, accuracy: 0.5)
        // A zone over the carrier makes the floor the carrier.
        let onCarrier = 9e6 + 2e6 * 2_005 / 4_096 ... 9e6 + 2e6 * 2_045 / 4_096
        let zoned = try XCTUnwrap(BackgroundStatistics(lines: Array(all.prefix(10)), columns: 256, zones: [onCarrier]))
        XCTAssertEqual(zoned.floorDB[0], -60, accuracy: 1)
    }

    func testLinesFromAnotherSpanAreLeftOut() throws {
        var mixed = lines(count: 10) { _ in -100 }
        var moved = mixed[0]
        moved.centerFrequency = 20e6
        moved.time = -1
        mixed.append(moved)
        XCTAssertEqual(BackgroundStatistics(lines: mixed)?.lineCount, 10)
    }

    func testImpulsesUseZonesWhenSet() {
        var levels = [Float](repeating: -100, count: 1_000)
        for c in 100 ..< 700 { levels[c] = -50 }  // strong signals over most of the band
        XCTAssertEqual(SpectrumEventDetector.zoneMedian(levels, zones: [], center: 10e6, sampleRate: 2e6), nil)
        let zone = 10e6 + 0.5e6 ... 10e6 + 0.8e6  // columns 750...900: quiet
        XCTAssertEqual(SpectrumEventDetector.zoneMedian(levels, zones: [zone], center: 10e6, sampleRate: 2e6), -100)
    }
}
