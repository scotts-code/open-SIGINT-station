// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTMeasure
@testable import SIGINTUI
import XCTest

@MainActor
final class SignalListTests: XCTestCase {
    private func report(_ id: Int, hertz: Double?, power: Double?) -> SignalReport {
        SignalReport(id: id, family: hertz == nil ? .impulsive : .continuous, familyReason: "", firstSeen: 0, lastSeen: 1,
                     centerFrequency: hertz.map { .measured(MeasuredValue($0, uncertainty: 1, unit: .hertz)) } ?? .notMeasured(reason: "no carrier"),
                     power: power.map { .measured(MeasuredValue($0, uncertainty: 1, unit: .dBFS)) } ?? .notMeasured(reason: "short"),
                     snr: .measured(MeasuredValue(12, uncertainty: 1, unit: .decibels)))
    }

    private func signal(_ report: SignalReport) -> MeasuredSignal? {
        guard let hertz = report.centerFrequency.value?.value else { return nil }
        return MeasuredSignal(id: report.id, label: RegionMeasurement.label(report, duration: 1), frequency: (hertz - 500) ... (hertz + 500), time: 0 ... 1)
    }

    private func show(_ reports: [SignalReport], in inspector: InspectorController) {
        inspector.show(rows: reports.flatMap { RegionMeasurement.rows($0, duration: 1) }, signals: reports.compactMap(signal), reports: reports)
    }

    func testStrongestFirstWithNoiseLast() async {
        let reports = [report(1, hertz: nil, power: -20), report(2, hertz: 100e6, power: -70), report(3, hertz: 101e6, power: -40),
                       report(4, hertz: 102e6, power: nil)]
        var rows = reports.flatMap { RegionMeasurement.rows($0, duration: 1) }
        rows.append(MeasurementRow(signal: "Display track", name: "Sweep rate", value: "1", uncertainty: "", note: ""))
        rows.append(MeasurementRow(signal: "Display track", name: "Sweep span", value: "2", uncertainty: "", note: ""))
        let items = SignalListItem.items(reports: reports, rows: rows)
        XCTAssertEqual(items.map(\.signalID), [3, 2, 4, 1, nil])
        XCTAssertEqual(items[0].power, "-40.0 dBFS")
        XCTAssertEqual(items[3].frequency, SignalListItem.missing)
        XCTAssertEqual(items[4].rows.count, 2)
        XCTAssertEqual(items.map(\.rows.count).reduce(0, +), rows.count)
    }

    func testHeadingsSortBothWaysWithMissingValuesLast() async {
        let reports = [report(1, hertz: nil, power: -20), report(2, hertz: 100e6, power: -70), report(3, hertz: 101e6, power: -40),
                       report(4, hertz: 102e6, power: nil)]
        let items = SignalListItem.items(reports: reports, rows: [])
        let first = SignalListOrder.clicking(.frequency, from: nil)
        XCTAssertEqual(first.sort(items).map(\.signalID), [4, 3, 2, 1])
        let second = SignalListOrder.clicking(.frequency, from: first)
        XCTAssertEqual(second.sort(items).map(\.signalID), [2, 3, 4, 1])
        XCTAssertEqual(SignalListOrder.clicking(.power, from: second).sort(items).map(\.signalID), [1, 3, 2, 4])
        XCTAssertEqual(SignalListOrder.clicking(.signal, from: second).sort(items).map(\.signalID), [1, 2, 3, 4])
    }

    func testOpenLinesAndThePickFollowTheirSignalWhenMeasuredAgain() async throws {
        let station = StationController()
        let inspector = InspectorController(id: 1, station: station, band: 99e6 ... 103e6)
        show([report(1, hertz: 100e6, power: -70), report(2, hertz: 102e6, power: -40)], in: inspector)
        inspector.toggle(try XCTUnwrap(inspector.signalList.first))
        XCTAssertEqual(inspector.selectedSignalID, 2)
        // A new signal in between renumbers the one that is open.
        show([report(1, hertz: 100e6, power: -70), report(2, hertz: 101e6, power: -60), report(3, hertz: 102e6, power: -40)], in: inspector)
        XCTAssertEqual(inspector.selectedSignalID, 3)
        XCTAssertEqual(inspector.openItems, ["Signal 3 (continuous)"])
        // And it closes when its signal is gone.
        show([report(1, hertz: 100e6, power: -70)], in: inspector)
        XCTAssertNil(inspector.selectedSignalID)
        XCTAssertTrue(inspector.openItems.isEmpty)
        inspector.openAll()
        XCTAssertEqual(inspector.openItems.count, 1)
        inspector.closeAll()
        XCTAssertTrue(inspector.openItems.isEmpty)
    }

    func testTheSliderRunsFromFewToManyPulses() async {
        XCTAssertEqual(PulseSensitivity.thresholdDB(slider: 0), 30)
        XCTAssertEqual(PulseSensitivity.thresholdDB(slider: 1), 10)
        XCTAssertEqual(PulseSensitivity.thresholdDB(slider: PulseSensitivity.slider(thresholdDB: PulseSensitivity.standardDB)), 13)
    }
}
#endif
