// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import SIGINTSources
import SIGINTStation
import XCTest
@testable import SIGINTUI

/// The grayed-out sides of a played-back saved box.
/// All tests are async: Linux test discovery stops on a @MainActor class
/// whose tests are all sync.
@MainActor
final class SavedBandShadeTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("saved-band-\(UUID().uuidString)")

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func makeController() -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64, sessionURL: directory.appendingPathComponent("session.json"))
        controller.viewport = FrequencyViewport(centerFrequency: 7e6, sampleRate: 1e6)
        return controller
    }

    private func append(_ count: Int, to controller: StationController) {
        for _ in 0 ..< count {
            let number = controller.displayHistory.appendedCount
            controller.displayHistory.append(HistoryLine(time: Double(number) / 30, sampleIndex: number * 1_000, samplesPerLine: 1_000,
                                                         centerFrequency: 7e6, sampleRate: 1e6, levels: [UInt8](repeating: 100, count: 16),
                                                         floorDB: -110, ceilingDB: -40))
        }
    }

    func testOnlyTheLinesOfTheSavedBoxAreShaded() async throws {
        let controller = makeController()
        append(10, to: controller)
        controller.savedBand = 6.9e6 ... 7.1e6
        append(10, to: controller)
        controller.savedBand = nil
        append(10, to: controller)
        XCTAssertNil(controller.savedBand(ofLine: 9))
        XCTAssertEqual(controller.savedBand(ofLine: 10), 6.9e6 ... 7.1e6)
        XCTAssertEqual(controller.savedBand(ofLine: 19), 6.9e6 ... 7.1e6)
        XCTAssertNil(controller.savedBand(ofLine: 20))
    }

    func testAFileThatNeverDrewALineLeavesNothing() async throws {
        let controller = makeController()
        append(5, to: controller)
        controller.savedBand = 6.9e6 ... 7.1e6
        controller.savedBand = nil
        XCTAssertTrue(controller.savedBandRuns.isEmpty)
    }

    func testASelectionStopsAtTheSavedEdges() async throws {
        let controller = makeController()
        append(10, to: controller)
        controller.savedBand = 6.9e6 ... 7.1e6
        append(30, to: controller)
        let wide = try XCTUnwrap(controller.region(fromLine: 15, toLine: 35, frequencies: 7.3e6, 6.6e6))
        XCTAssertEqual(wide.frequency, 6.9e6 ... 7.1e6)
        XCTAssertNil(controller.region(fromLine: 15, toLine: 35, frequencies: 7.2e6, 7.3e6), "nothing but artifacts")
        controller.selectRegion(fromLine: 15, toLine: 35, frequencies: 6.95e6, 7.3e6)
        XCTAssertEqual(controller.selection?.frequency, 6.95e6 ... 7.1e6)
        // Lines from before the file are whole.
        XCTAssertEqual(controller.region(fromLine: 1, toLine: 8, frequencies: 6.6e6, 7.3e6)?.frequency, 6.6e6 ... 7.3e6)
    }

    /// The sides of a saved box reached 100 dB under the noise, and the whole
    /// box was drawn in the brightest color.
    func testAutoRangeLeavesTheShadedSidesOut() async throws {
        let controller = makeController()
        controller.savedBand = 6.8e6 ... 7.2e6
        func line(_ number: Int) -> WaterfallRow {
            var bins = [Float](repeating: -195, count: 1_000)
            for i in 300 ..< 700 { bins[i] = -95 + Float(i % 7) }
            bins[500] = -70
            return WaterfallRow(powerDB: bins, centerFrequency: 7e6, sampleRate: 1e6, sampleIndex: number * 33_333)
        }
        for number in 0 ..< 60 { controller.receive(line(number)) }
        XCTAssertEqual(controller.waterfall.scale.floorDB, -100, accuracy: 2)
        XCTAssertEqual(controller.waterfall.scale.ceilingDB, -64, accuracy: 2)
        // The same signal without a saved band keeps the whole line in.
        controller.savedBand = nil
        XCTAssertEqual(try XCTUnwrap(StationController.fittedScale(line(0).powerDB, span: 6.5e6 ... 7.5e6, savedBand: nil)).floorDB, -200, accuracy: 2)
        // Zoomed into a side there is nothing else to fit.
        XCTAssertEqual(try XCTUnwrap(StationController.fittedScale([Float](repeating: -190, count: 64), span: 6.5e6 ... 6.6e6,
                                                                   savedBand: 6.8e6 ... 7.2e6)).floorDB, -196, accuracy: 0.1)
    }

    func testTheWarningFitsNarrowSides() async throws {
        func label(_ width: CGFloat, _ height: CGFloat = 400) -> ArtifactLabel? {
            ArtifactLabel.fitting(CGSize(width: width, height: height), lineHeight: 14) { CGFloat($0.count) * 6 }
        }
        XCTAssertEqual(label(210), .lines(["Processing artifacts: do not use"]))
        XCTAssertEqual(label(140), .lines(["Processing artifacts:", "do not use"]))
        XCTAssertEqual(label(70), .lines(["Processing", "artifacts:", "do not use"]))
        XCTAssertEqual(label(20), .sideways)
        XCTAssertNil(label(20, 100), "too short to turn sideways")
        XCTAssertNil(label(10))
        // All of them say the whole sentence.
        for case .lines(let lines) in ArtifactLabel.choices {
            XCTAssertEqual(lines.joined(separator: " "), StationController.artifactWarning)
        }
    }
}
