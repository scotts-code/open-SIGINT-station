// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay
@testable import SIGINTOperations
import XCTest

final class CarrierLogTests: XCTestCase {
    private func pair(start: Double, length: Double, frequency: Double, modulation: ModulationClass,
                      status: CarrierStatus = .new) -> [CarrierRecord] {
        let id = UUID()
        return [CarrierRecord(kind: .on, time: start, transmission: id, slot: 1, frequency: frequency, bandwidth: 2_000, snrDB: 12,
                              status: status),
                CarrierRecord(kind: .off, time: start + length, transmission: id, slot: 1, frequency: frequency, bandwidth: 2_000,
                              snrDB: 14, status: status, modulation: modulation, order: 2, symbolRate: 1_200, duration: length)]
    }

    func testCountsPerWindowWithFilters() {
        let t0 = 800_000_000.0
        var records: [CarrierRecord] = []
        records += pair(start: t0 + 10, length: 100, frequency: 7.04e6, modulation: .psk)   // window 0-1
        records += pair(start: t0 + 300, length: 30, frequency: 7.07e6, modulation: .psk)   // window 0
        records += pair(start: t0 + 700, length: 20, frequency: 7.10e6, modulation: .fsk)   // window 1
        records.append(CarrierRecord(kind: .on, time: t0 + 1_000, transmission: UUID(), slot: 2, frequency: 7.2e6,
                                     bandwidth: 3_000, snrDB: 10, status: .returning, modulation: .psk))  // still on
        records.append(CarrierRecord(kind: .sweep, time: t0 + 650, transmission: UUID(), slot: 0, frequency: 7.5e6,
                                     bandwidth: 0, snrDB: 0, status: .new))
        records.sort { $0.time < $1.time }
        let all = CarrierStatistics.counts(records: records, query: CarrierQuery(), from: t0, to: t0 + 1_200, window: 600)
        XCTAssertEqual(all.map(\.active), [2, 2])
        XCTAssertEqual(all.map(\.turnedOn), [2, 2])
        XCTAssertEqual(all.map(\.turnedOff), [2, 1])
        XCTAssertEqual(all.map(\.sweeps), [0, 1])
        // "How many PSK signals were active", in two 10-minute windows.
        let psk = CarrierStatistics.counts(records: records, query: CarrierQuery(modulations: [.psk]), from: t0, to: t0 + 1_200,
                                           window: 600)
        XCTAssertEqual(psk.map(\.active), [2, 1])
        let band = CarrierQuery(frequency: 7.0e6 ... 7.08e6, statuses: [.new])
        XCTAssertEqual(CarrierStatistics.counts(records: records, query: band, from: t0, to: t0 + 1_200, window: 1_200)[0].active, 2)
    }

    func testStoreAppendsAndLoadsAcrossDays() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CarrierLogStore(directory: directory)
        // Midnight UTC falls between these.
        let midnight = try XCTUnwrap(CarrierLogStore.dayFormatter.date(from: "2026-12-12")).timeIntervalSinceReferenceDate
        let records = pair(start: midnight - 30, length: 60, frequency: 7e6, modulation: .fm)
        store.append([records[0]])
        store.append([records[1]])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(files, ["carriers-2026-12-11.jsonl", "carriers-2026-12-12.jsonl"])
        let loaded = store.load(from: midnight - 3_600, to: midnight + 3_600)
        XCTAssertEqual(loaded, records)
        XCTAssertEqual(Transmission.from(loaded).first?.modulation, .fm)
        XCTAssertEqual(store.load(from: midnight, to: midnight + 3_600).count, 1)
    }
}
