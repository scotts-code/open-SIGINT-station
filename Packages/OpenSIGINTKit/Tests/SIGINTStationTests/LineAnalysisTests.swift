// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay
@testable import SIGINTStation
import XCTest

final class LineAnalysisTests: XCTestCase {
    /// 2,048 bins of noise around -100 dBFS, with a carrier 20 dB up at the
    /// centre when `on`. Deterministic.
    private static func line(_ n: Int, on: Bool) -> [Float] {
        var state = UInt64(n) &* 2_862_933_555_777_941_757 &+ 7
        var power = [Float](repeating: -100, count: 2_048)
        for i in power.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            power[i] += Float(Double(state >> 11) / Double(1 << 53)) * 6 - 3
        }
        if on { for i in 1_023 ... 1_025 { power[i] = -80 } }
        return power
    }

    private static func job(_ n: Int, on: Bool = true, detect: Bool = true, inventory: Bool = true) -> LineAnalysis.Line {
        LineAnalysis.Line(powerDB: line(n, on: on), number: n, time: Double(n) / 10, sampleIndex: n * 2_048, channel: 0,
                          centerFrequency: 10e6, sampleRate: 2e6, linesPerSecond: 10, usableFraction: 0.9,
                          detect: detect, inventory: inventory)
    }

    func testResultsComeBackInOrderAndFindTheCarrier() {
        let analysis = LineAnalysis()
        let woken = expectation(description: "woken")
        woken.assertForOverFulfill = false
        for n in 0 ..< 60 { analysis.submit(Self.job(n)) { woken.fulfill() } }
        wait(for: [woken], timeout: 10)
        // withState waits for every line submitted.
        let current = analysis.withState { _, tracker in tracker.current }
        let results = analysis.takeResults()
        XCTAssertEqual(results.map(\.number), Array(0 ..< 60))
        XCTAssertTrue(analysis.takeResults().isEmpty)
        XCTAssertEqual(current.count, 1)
        XCTAssertEqual(current.first?.centerFrequency ?? 0, 10e6, accuracy: 5e3)
        // The carrier appeared once, with copies of the carriers and slots.
        let appeared = results.filter { result in
            result.carrierChanges.contains { change in
                if case .appeared = change { return true }
                return false
            }
        }
        XCTAssertEqual(appeared.count, 1)
        XCTAssertEqual(appeared.first?.carriers?.count, 1)
        XCTAssertEqual(appeared.first?.slots?.count, 1)
        // Copies also every few lines with no change.
        XCTAssertGreaterThanOrEqual(results.filter { $0.carriers != nil }.count, 60 / LineAnalysis.refreshInterval)
    }

    func testReceiverCenterIsNotListedOrDetected() {
        // The test carrier sits at the 10 MHz centre, like a zero-IF spike.
        let analysis = LineAnalysis()
        for n in 0 ..< 100 {
            var job = Self.job(n, on: n >= 40)
            job.centerExclusion = ReceiverCenter.zone(center: 10e6)
            analysis.submit(job) {}
        }
        let current = analysis.withState { _, tracker in tracker.current }
        let results = analysis.takeResults()
        XCTAssertTrue(current.isEmpty)
        XCTAssertTrue(results.allSatisfy(\.events.isEmpty))
    }

    func testDetectorFindsACarrierThatComesOn() {
        // Quiet through the detector's warm-up, then a carrier comes on.
        let analysis = LineAnalysis()
        for n in 0 ..< 100 { analysis.submit(Self.job(n, on: n >= 40)) {} }
        analysis.withState { _, _ in }
        let events = analysis.takeResults().flatMap(\.events)
        XCTAssertTrue(events.contains { (event: SpectrumEvent) in event.kind == .newCarrier }, "\(events.map(\.kind))")
    }

    func testSwitchedOffPartsDoNothing() {
        let analysis = LineAnalysis()
        for n in 0 ..< 40 { analysis.submit(Self.job(n, detect: false, inventory: false)) {} }
        analysis.withState { _, _ in }
        let results = analysis.takeResults()
        XCTAssertEqual(results.count, 40)
        XCTAssertTrue(results.allSatisfy { $0.events.isEmpty && $0.carrierChanges.isEmpty && $0.carriers == nil })
        XCTAssertTrue(analysis.withState { _, tracker in tracker.current }.isEmpty)
    }

    func testStateChangesApplyBetweenLines() {
        let analysis = LineAnalysis()
        for n in 0 ..< 30 { analysis.submit(Self.job(n)) {} }
        // Ending every carrier lands after the 30 lines, before the next.
        let ended = analysis.withState { _, tracker in tracker.endAll(time: 3) }
        XCTAssertEqual(ended.count, 1)
        for n in 30 ..< 35 { analysis.submit(Self.job(n, on: false)) {} }
        analysis.withState { _, _ in }
        let later = analysis.takeResults().filter { $0.number >= 30 }
        XCTAssertTrue(later.allSatisfy { $0.carrierChanges.isEmpty })
    }

    func testManyThreadsSubmittingAndReading() {
        let analysis = LineAnalysis()
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for n in 0 ..< 25 {
                if n % 5 == 0 {
                    _ = analysis.withState { detector, _ in detector.carrierThresholdDB }
                    _ = analysis.takeResults()
                }
                analysis.submit(Self.job(worker * 25 + n)) {}
            }
        }
        analysis.withState { _, _ in }
        _ = analysis.takeResults()
        XCTAssertTrue(analysis.takeResults().isEmpty)
    }
}
