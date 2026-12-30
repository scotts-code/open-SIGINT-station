// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Observation
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

/// The waterfall is drawn again when something changed, and only then.
@MainActor
final class RedrawGateTests: XCTestCase {
    @Observable
    final class Model {
        var level = 0
        var other = 0
        @ObservationIgnored var hidden = 0
    }

    func testAsksForAFrameOnlyAfterAChange() async {
        let gate = RedrawGate(), model = Model()
        XCTAssertTrue(gate.tick(), "The first frame is always due.")
        XCTAssertTrue(gate.tick(), "It stays due until it is drawn.")
        XCTAssertEqual(gate.reading { model.level }, 0)
        XCTAssertFalse(gate.tick())
        model.other = 1
        model.hidden = 1
        XCTAssertFalse(gate.tick(), "The frame is not made from these.")
        model.level = 1
        XCTAssertTrue(gate.tick())
        XCTAssertEqual(gate.reading { model.level }, 1)
        XCTAssertFalse(gate.tick())
        model.level = 2
        XCTAssertTrue(gate.tick(), "It goes on watching.")
        _ = gate.reading { model.level }
        gate.markChanged()
        XCTAssertTrue(gate.tick())
    }

    func testDrawsOnceASecondAnywayAndKeepsWatching() async {
        let gate = RedrawGate(), model = Model()
        _ = gate.reading { model.level }
        for _ in 0 ..< 3 {
            var ticks = 1
            while !gate.tick() { ticks += 1 }
            XCTAssertEqual(ticks, RedrawGate.longestWait)
            _ = gate.reading { model.level }
        }
        // The watch from the first reading still holds.
        model.level = 1
        XCTAssertTrue(gate.tick())
    }

    func testEachNewLineAndSettingAsksForAFrame() async throws {
        let station = StationController(drivers: [])
        let gate = RedrawGate()
        func draw() {
            gate.reading {
                #if canImport(MetalKit)
                // What the waterfall really reads.
                _ = WaterfallRenderer.Snapshot(station)
                #else
                _ = station.linesShown
                _ = station.spectrum
                _ = station.peakHold
                _ = station.waterfall
                _ = station.viewport
                _ = station.displayGeneration
                _ = station.historyAnchor
                _ = station.timeScale
                _ = station.spectrumFraction
                _ = station.barGeometry(height: 0)
                #endif
            }
            XCTAssertFalse(gate.tick())
        }
        draw()
        station.receive(WaterfallRow(powerDB: [-90, -80, -90, -90], centerFrequency: 10e6, sampleRate: 2e6, sampleIndex: 0))
        XCTAssertTrue(gate.tick(), "a new line")
        draw()
        // The same levels again are still a new line, one further down.
        station.receive(WaterfallRow(powerDB: [-90, -80, -90, -90], centerFrequency: 10e6, sampleRate: 2e6, sampleIndex: 66667))
        XCTAssertTrue(gate.tick(), "the same line again")
        draw()
        station.waterfall.colorMap = .grayscale
        XCTAssertTrue(gate.tick(), "the color map")
        draw()
        station.spectrumFraction = 0.45
        XCTAssertTrue(gate.tick(), "the divider")
        draw()
        station.historyAnchor = 0
        XCTAssertTrue(gate.tick(), "scrolling back")
        draw()
        station.setTimeScale(step: 1)
        XCTAssertTrue(gate.tick(), "the time zoom, scrolled back")
        draw()
        station.resetDisplay()
        XCTAssertTrue(gate.tick(), "clearing the display")
    }

    func testOverlaysFollowTheWaterfallAndIdleSlowly() async {
        let redraw = WaterfallRedraw()
        redraw.tick(changed: true)
        redraw.tick(changed: true)
        XCTAssertEqual(redraw.count, 2)
        for _ in 0 ..< WaterfallRedraw.idleTicks - 1 { redraw.tick(changed: false) }
        XCTAssertEqual(redraw.count, 2)
        redraw.tick(changed: false)
        XCTAssertEqual(redraw.count, 3)
    }
}
