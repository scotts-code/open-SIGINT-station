// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTAnalysis
import SIGINTDisplay
import SIGINTSources
import SIGINTStation
import XCTest
@testable import SIGINTUI

/// Boxes on the waterfall and the analysis band's yellow lines keep out of
/// each other's way.
/// All tests are async: Linux test discovery stops on a @MainActor class
/// whose tests are all sync.
@MainActor
final class AnalysisBandLinesTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("band-lines-\(UUID().uuidString)")

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func makeController() -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64, sessionURL: directory.appendingPathComponent("session.json"))
        controller.viewport = FrequencyViewport(centerFrequency: 7e6, sampleRate: 1e6)
        append(40, at: 7e6, to: controller)
        return controller
    }

    private func append(_ count: Int, at center: Double, to controller: StationController) {
        for _ in 0 ..< count {
            let number = controller.displayHistory.appendedCount
            controller.displayHistory.append(HistoryLine(time: Double(number) / 30, sampleIndex: number * 1_000, samplesPerLine: 1_000,
                                                         centerFrequency: center, sampleRate: 1e6, levels: [UInt8](repeating: 100, count: 16),
                                                         floorDB: -110, ceilingDB: -40))
        }
    }

    func testABoxLeavesTheAnalysisBandAlone() async throws {
        let controller = makeController()
        controller.selectRegion(fromLine: 5, toLine: 20, frequencies: 6.9e6, 6.95e6)
        XCTAssertEqual(controller.analysisBand.mode, .auto)
        controller.analysisBand.mode = .manual(lower: 7.1e6, upper: 7.2e6)
        controller.selectRegion(fromLine: 5, toLine: 20, frequencies: 6.8e6, 6.85e6)
        XCTAssertEqual(controller.manualBand, 7.1e6 ... 7.2e6)
        controller.removeAnalysisBand()
        XCTAssertNil(controller.manualBand)
        controller.useSelectionAsAnalysisBand()
        XCTAssertEqual(controller.manualBand, 6.8e6 ... 6.85e6)
    }

    /// On a display 1,000 points wide, 7.1 MHz is at 600 and 7.2 at 700.
    func testAShiftDragOnTheWaterfallAlwaysDrawsABox() async throws {
        let controller = makeController()
        XCTAssertEqual(controller.analyzeDrag(fromX: 600, width: 1_000, inWaterfall: false), .newBand)
        controller.analysisBand.mode = .manual(lower: 7.1e6, upper: 7.2e6)
        for x in [600.0, 650, 700] {
            XCTAssertEqual(controller.analyzeDrag(fromX: x, width: 1_000, inWaterfall: true), .box)
        }
        XCTAssertEqual(controller.analyzeDrag(fromX: 605, width: 1_000, inWaterfall: false), .edge(.lower))
        XCTAssertEqual(controller.analyzeDrag(fromX: 694, width: 1_000, inWaterfall: false), .edge(.upper))
        XCTAssertEqual(controller.analyzeDrag(fromX: 650, width: 1_000, inWaterfall: false), .newBand)
        // A band narrower than the grab zones: the nearer line.
        controller.analysisBand.mode = .manual(lower: 7.1e6, upper: 7.106e6)
        XCTAssertEqual(controller.analysisBandEdge(nearX: 605, width: 1_000), .upper)
        XCTAssertEqual(controller.analysisBandEdge(nearX: 601, width: 1_000), .lower)
    }

    func testTheSidePlotFollowsTheBandThenTheBox() async throws {
        let controller = makeController()
        XCTAssertEqual(controller.traceBand, controller.viewport.visible)
        controller.selectRegion(fromLine: 5, toLine: 20, frequencies: 6.9e6, 6.95e6)
        XCTAssertEqual(controller.traceBand, 6.9e6 ... 6.95e6)
        XCTAssertEqual(controller.chosenBandName, "the band of Selection 1")
        controller.analysisBand.mode = .manual(lower: 7.1e6, upper: 7.2e6)
        XCTAssertEqual(controller.traceBand, 7.1e6 ... 7.2e6)
        controller.removeAnalysisBand()
        // A box left behind by a retune is not looked at.
        append(1, at: 9e6, to: controller)
        XCTAssertEqual(controller.traceBand, controller.viewport.visible)
        append(1, at: 7e6, to: controller)
        XCTAssertEqual(controller.traceBand, 6.9e6 ... 6.95e6)
        controller.hideSelection(id: 1)
        XCTAssertEqual(controller.traceBand, controller.viewport.visible)
    }
}
