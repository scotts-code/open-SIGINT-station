// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTIonosphere
@testable import SIGINTUI
import XCTest

@MainActor
final class IonosphereControllerTests: XCTestCase {
    /// Two hours of one GPS satellite with a ripple after the first hour,
    /// as RINEX 3 text. Signal strength is 40 dB-Hz.
    private func rinex(day: Int = 10) -> String {
        func header(_ body: String, _ label: String) -> String { body.padding(toLength: 60, withPad: " ", startingAt: 0) + label }
        var lines = [
            header("     3.04           OBSERVATION DATA    G", "RINEX VERSION / TYPE"),
            header("G    3 L1C L2W S1C", "SYS / # / OBS TYPES"),
            header("  2024     5    \(day)     0     0    0.0000000     GPS", "TIME OF FIRST OBS"),
            header("", "END OF HEADER"),
        ]
        for i in 0 ..< 240 {
            let t = Double(i) * 30
            let tec = 20 + t / 3_600 + (t >= 3_600 ? sin(t / 25) : 0)
            // 0.1051 m per TECU, all of it put on L2 (0.2442 m a cycle).
            let phase2 = 1_000 - tec * 0.105_05 / 0.244_21
            lines.append(String(format: "> 2024 05 %02d %02d %02d %010.7f  0  1", day, i / 120, i / 2 % 60, Double(i % 2) * 30))
            lines.append("G07" + String(format: "%14.3f  %14.3f  %14.3f  ", 5_000.0, phase2, 40.0))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func write(_ text: String, _ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("iono-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testOpensSeveralFilesAndReportsBadOnes() async throws {
        let controller = IonosphereController()
        let first = try write(rinex(), "aaaa1310.24o"), second = try write(rinex(day: 11), "bbbb1320.24o"), bad = try write("no\n", "notes.txt")
        await controller.open([first, bad, second])
        XCTAssertEqual(controller.files.map(\.name), ["aaaa1310.24o", "bbbb1320.24o"])
        XCTAssertEqual(controller.selectedFile?.name, "bbbb1320.24o")
        XCTAssertEqual(controller.problem, "notes.txt: This is not a RINEX observation file.")
        XCTAssertEqual(controller.reading, 0)

        // Opening one again shows it and keeps the count.
        controller.selectedSatellite = "G07"
        await controller.open([first])
        XCTAssertNil(controller.problem)
        XCTAssertEqual(controller.files.count, 2)
        XCTAssertEqual(controller.selectedFile?.name, "aaaa1310.24o")
        XCTAssertNil(controller.selectedSatellite)

        let id = try XCTUnwrap(controller.selectedFileID)
        controller.close(id)
        XCTAssertEqual(controller.selectedFile?.name, "bbbb1320.24o")
        XCTAssertEqual(controller.csvName, "bbbb1320-tec.csv")
        XCTAssertEqual(controller.csv()?.split(separator: "\n").count, 241)
        controller.close(try XCTUnwrap(controller.selectedFileID))
        XCTAssertNil(controller.csv())
    }

    func testSignalLimitWorksResultsOutAgain() async throws {
        let controller = IonosphereController()
        await controller.open([try write(rinex(), "aaaa1310.24o")])
        XCTAssertEqual(controller.selectedFile?.result.satellites.first?.roti.count, 24)
        XCTAssertGreaterThan(controller.selectedFile?.result.summary?.highest ?? 0, 0.5)
        controller.minimumSignal = 42
        await controller.finishAnalysis()
        XCTAssertNil(controller.selectedFile?.result.summary)
        controller.minimumSignal = 41
        controller.minimumSignal = 30
        await controller.finishAnalysis()
        XCTAssertEqual(controller.selectedFile?.result.satellites.first?.roti.count, 24)
    }

    func testPlotLinesScalesAndPointing() async throws {
        let controller = IonosphereController()
        await controller.open([try write(rinex(), "aaaa1310.24o")])
        let result = try XCTUnwrap(controller.selectedFile?.result)
        let tec = try XCTUnwrap(IonospherePlot(result, kind: .tec))
        XCTAssertEqual(tec.lines.map(\.id), ["G07"])
        XCTAssertEqual(tec.lines[0].runs.count, 1)
        XCTAssertEqual(tec.values, 0 ... 5)
        XCTAssertEqual(tec.valueTicks, [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5])
        XCTAssertEqual(tec.timeTicks.map { IonosphereTime.clock($0) }.first, "00:00")
        XCTAssertLessThanOrEqual(tec.timeTicks.count, 13)

        // Pointing at a drawn point finds it; empty space finds nothing.
        let point = tec.lines[0].runs[0][60]
        let x = tec.x(point.time) * 800, y = (1 - tec.y(point.value)) * 300
        XCTAssertEqual(tec.nearest(x: x + 1, y: y, width: 800, height: 300), .init(satellite: "G07", point: point))
        XCTAssertNil(tec.nearest(x: x, y: y - 100, width: 800, height: 300))
        XCTAssertNil(tec.nearest(x: x, y: y, width: 800, height: 300, only: "G08"))

        let waves = try XCTUnwrap(IonospherePlot(result, kind: .waves))
        XCTAssertEqual(waves.y(0), 0.5)
        XCTAssertEqual(waves.values.lowerBound, -waves.values.upperBound)

        let roti = try XCTUnwrap(IonospherePlot(result, kind: .roti))
        XCTAssertEqual(roti.values.lowerBound, 0.01)
        XCTAssertEqual(roti.y(0.0001), 0, "off the bottom stays on the edge")
        XCTAssertEqual(roti.y(0.1), 1 / log10(roti.values.upperBound / 0.01), accuracy: 1e-12)
        XCTAssertTrue(roti.median.isEmpty, "a median needs three satellites")
        XCTAssertNil(IonospherePlot(TECResult(), kind: .tec))
    }

    func testRoundScales() async {
        XCTAssertEqual([0.03, 1, 1.2, 4, 7, 490].map(IonospherePlot.ceiling), [0.05, 1, 2, 5, 10, 500])
        XCTAssertEqual(IonospherePlot.ticks(-1 ... 1).count, 11)
        XCTAssertEqual([0.01, 0.1, 0.5, 2, 24.7, 0].map(IonospherePlot.text(value:)), ["0.01", "0.1", "0.5", "2", "25", "0"])
        XCTAssertEqual(IonosphereTime.clock(1_715_379_450, seconds: true), "22:17:30")
        XCTAssertEqual(IonosphereTime.day(1_715_379_450), "2024-05-10")
    }
}
