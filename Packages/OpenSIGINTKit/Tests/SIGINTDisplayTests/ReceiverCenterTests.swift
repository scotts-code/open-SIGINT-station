// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class ReceiverCenterTests: XCTestCase {
    /// 2,048 bins over 9-11 MHz (977 Hz each), flat at -100 dB, with a
    /// 2-bin spike at the 10 MHz center.
    private func lineWithSpike(level: Float = 30) -> [Float] {
        var line = [Float](repeating: -100, count: 2_048)
        line[1_023] = -100 + level
        line[1_024] = -100 + level
        return line
    }

    func testMaskingFlattensTheSpikeAndLeavesTheRest() {
        var line = lineWithSpike()
        line[400] = -60
        let masked = ReceiverCenter.masked(line, span: 9e6 ... 11e6, zone: ReceiverCenter.zone(center: 10e6))
        XCTAssertEqual(masked[1_023], -100)
        XCTAssertEqual(masked[1_024], -100)
        XCTAssertEqual(masked[400], -60)
        // 1.5 kHz each side of 10 MHz: bins 1,022 to 1,025 at most.
        XCTAssertEqual(zip(line, masked).filter { $0 != $1 }.count, 2)
    }

    func testMaskingAlwaysCoversTheCenterBinWhenBinsAreWide() {
        // 64 bins over 2 MHz: 31 kHz bins, wider than the zone.
        var line = [Float](repeating: -100, count: 64)
        line[32] = -50
        let masked = ReceiverCenter.masked(line, span: 9e6 ... 11e6, zone: ReceiverCenter.zone(center: 10e6))
        XCTAssertEqual(masked[32], -100)
    }

    func testCaptionStaysOnTheDisplayAndClearOfTheLevelLabels() {
        func start(_ zone: ClosedRange<Double>, width: Double = 600) -> Double? {
            ReceiverCenter.captionStart(zone: zone, captionWidth: 70, displayWidth: width)
        }
        XCTAssertEqual(start(300 ... 330), 334, "right of the zone")
        XCTAssertEqual(start(500 ... 580), 426, "no room on the right: left of it")
        XCTAssertEqual(start(-900 ... 900), 40, "the zone fills the display: inside it")
        XCTAssertEqual(start(-20 ... 5), 40, "clear of the level labels")
        XCTAssertNil(start(20 ... 50, width: 100))
    }

    func testZoneOffTheSpanChangesNothing() {
        let line = lineWithSpike()
        XCTAssertEqual(ReceiverCenter.masked(line, span: 9e6 ... 11e6, zone: ReceiverCenter.zone(center: 20e6)), line)
    }

    func testDetectorsIgnoreTheSpikeOnlyWhenTold() {
        func carriers(excluding: Bool) -> Int {
            var tracker = CarrierTracker()
            if excluding { tracker.centerExclusion = ReceiverCenter.zone(center: 10e6) }
            var state: UInt64 = 7
            for step in 0 ..< 30 {
                var line = lineWithSpike()
                for i in line.indices where i != 1_023 && i != 1_024 {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    line[i] += Float(Double(state >> 11) / Double(1 << 53)) * 6 - 3
                }
                // A real carrier well away from the center.
                for i in 600 ..< 604 { line[i] = -80 }
                _ = tracker.process(line, time: Double(step) / 10, centerFrequency: 10e6, sampleRate: 2e6)
            }
            return tracker.current.count
        }
        XCTAssertEqual(carriers(excluding: false), 2)
        XCTAssertEqual(carriers(excluding: true), 1)
    }
}
