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

    private func assertBand(_ controller: StationController, _ lower: Double, _ upper: Double, line: UInt = #line) {
        XCTAssertEqual(controller.manualBand?.lowerBound ?? 0, lower, accuracy: 0.01, line: line)
        XCTAssertEqual(controller.manualBand?.upperBound ?? 0, upper, accuracy: 0.01, line: line)
    }

    func testTypingOneNumberOfTheBand() async throws {
        let controller = makeController()
        controller.analysisBand.mode = .manual(lower: 7.1e6, upper: 7.2e6)
        controller.setAnalysisBand(.lower, to: 7.15e6)
        assertBand(controller, 7.15e6, 7.2e6)
        controller.setAnalysisBand(.upper, to: 7.25e6)
        assertBand(controller, 7.15e6, 7.25e6)
        controller.setAnalysisBand(.center, to: 7.0e6)
        assertBand(controller, 6.95e6, 7.05e6)
        controller.setAnalysisBand(.width, to: 25e3)
        assertBand(controller, 6.9875e6, 7.0125e6)
        // An edge typed past the other one moves the band, as wide as before.
        controller.setAnalysisBand(.lower, to: 7.3e6)
        assertBand(controller, 7.3e6, 7.325e6)
        controller.setAnalysisBand(.upper, to: 6.8e6)
        assertBand(controller, 6.775e6, 6.8e6)
        // Limits, and nothing that is no number.
        controller.setAnalysisBand(.width, to: -5)
        assertBand(controller, 6.787495e6, 6.787505e6)
        controller.setAnalysisBand(.center, to: .nan)
        controller.setAnalysisBand(.width, to: .infinity)
        assertBand(controller, 6.787495e6, 6.787505e6)
    }

    func testTypingWithNoBandSetStartsFromTheMiddleOfTheScreen() async throws {
        let controller = makeController()
        controller.setAnalysisBand(.width, to: 10e3)
        assertBand(controller, 6.995e6, 7.005e6)
        controller.removeAnalysisBand()
        controller.setAnalysisBand(.center, to: 7.1e6)
        assertBand(controller, 6.85e6, 7.35e6)
    }

    func testATypedBandStaysInsideASavedBox() async throws {
        let controller = makeController()
        controller.savedBand = 6.9e6 ... 7.1e6
        controller.setAnalysisBand(6.95e6, 7.3e6)
        assertBand(controller, 6.95e6, 7.1e6)
        // Widening keeps the center, 7.025 MHz.
        controller.setAnalysisBand(.width, to: 400e3)
        assertBand(controller, 6.95e6, 7.1e6)
        controller.setAnalysisBand(.center, to: 7.5e6)
        assertBand(controller, 6.95e6, 7.1e6)
    }

    /// In the scan plan a number counts while it is typed.
    func testTypingBackToTheFirstNumberCounts() {
        var entry = NumberEntry()
        entry.show("10")
        entry.text = "1"
        XCTAssertEqual(entry.typed, 1)
        entry.take()
        XCTAssertNil(entry.typed, "already taken")
        XCTAssertFalse(entry.isUntouched, "the field keeps what is being typed")
        entry.text = "10"
        XCTAssertEqual(entry.typed, 10)
        entry.take()
        XCTAssertFalse(entry.isUntouched)
        entry.show("10")
        XCTAssertTrue(entry.isUntouched)
    }

    func testANumberFieldInMegahertz() async throws {
        var entry = NumberEntry()
        entry.show("7.100000")
        XCTAssertTrue(entry.isUntouched)
        XCTAssertNil(entry.typed(plainUnit: 1e6))
        for (text, hertz) in [("14.23", 14.23e6), ("14230k", 14.23e6), ("14230 kHz", 14.23e6), ("14.23 MHz", 14.23e6), ("500 Hz", 500)] {
            entry.text = text
            XCTAssertEqual(entry.typed(plainUnit: 1e6) ?? 0, hertz, accuracy: 0.01, text)
        }
        entry.text = "500"
        XCTAssertEqual(entry.typed, 500)
        for text in ["", "abc", "inf", "nan"] {
            entry.text = text
            XCTAssertNil(entry.typed(plainUnit: 1e6), text)
        }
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
