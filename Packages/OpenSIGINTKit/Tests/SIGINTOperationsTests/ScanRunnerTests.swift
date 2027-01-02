// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDisplay
@testable import SIGINTOperations
import SIGINTScan
import XCTest

/// Scans on a stand-in station with its own clock: no receiver, no window,
/// no waiting.
@MainActor
final class ScanRunnerTests: XCTestCase {
    private final class Station: ScanStation {
        weak var runner: ScanRunner?
        var canScan = true
        var usableWidth = 1e6
        var scanTunableRange: ClosedRange<Double>? = 1e3 ... 2e9
        var center = 7e6
        var measuresCarriers = false
        var measuredCarriers: [ClosedRange<Double>] = []
        var levelOffset: Double?
        var calibratedLevelUnit = "dBm"
        /// Everything asked for, in order.
        var asked: [String] = []
        var logged: [String] = []
        /// What the runner said about each move while it was made.
        var movesWereTheScans: [Bool] = []
        /// The carrier log's tag when carriers were ended.
        var endTags: [CarrierScanContext?] = []

        var scanConditions: ScanConditions {
            ScanConditions(centerHz: center, resolutionHz: 1e6 / 1024, receiverModel: "Stand-in", antennaName: "Loop", gain: "AGC")
        }
        func prepareForScan() { asked.append("prepare") }
        func tuneScanStep(to frequency: Double) {
            asked.append("step")
            movesWereTheScans.append(runner?.isTuning == true)
            center = frequency
        }
        func tune(to frequency: Double) {
            asked.append("tune \(Int(frequency))")
            movesWereTheScans.append(runner?.isTuning == true)
            center = frequency
        }
        func endCarriers() { endTags.append(runner?.recordTag) }
        func scanLevelOffset(atHz frequency: Double) -> Double? { levelOffset }
        func scanNoiseFigure(atHz frequency: Double) -> Double? { nil }
        func log(_ text: String) { logged.append(text) }
    }

    private var directory: URL!
    private var station: Station!
    private var runner: ScanRunner!
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    private let carrier = 10.1e6

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        station = Station()
        runner = ScanRunner(store: ScanStore(directory: directory))
        runner.station = station
        runner.now = { [unowned self] in time }
        station.runner = runner
        var plan = ScanPlan()
        plan.ranges = [ScanRange("test", lowerMHz: 8.5, upperMHz: 11.5)]
        plan.settleSeconds = 0.05
        plan.surveyDwellSeconds = 0.2
        plan.maximumDwellSeconds = 1
        plan.revisitSeconds = 0
        plan.passes = 1
        plan.waitForCharacterization = false
        runner.store.plan = plan
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// One spectrum line where the receiver is: noise at -100 dB and a
    /// carrier 50 dB above it at 10.1 MHz.
    private func line(at center: Double? = nil) -> WaterfallRow {
        let center = center ?? station.center
        var generator = SystemRandomNumberGenerator()
        var power = (0 ..< 1_024).map { _ in Float.random(in: -101 ... -99, using: &generator) }
        let bin = Int(((carrier - center) / 1e6 + 0.5) * 1_024)
        if power.indices.contains(bin) { power[bin] = -50 }
        return WaterfallRow(powerDB: power, centerFrequency: center, sampleRate: 1e6, sampleIndex: 0)
    }

    /// Feeds lines 20 ms apart until `done`.
    private func feed(atMost lines: Int = 5_000, until done: () -> Bool) {
        for _ in 0 ..< lines where !done() {
            time += 0.02
            runner.receive(line())
        }
        XCTAssertTrue(done(), "the scan did not get there in \(lines) lines")
    }

    func testAScanVisitsEveryStepGoesBackAndKeepsItsResults() async {
        let steps = runner.plannedSteps()
        XCTAssertGreaterThan(steps.count, 2)
        runner.start()
        XCTAssertEqual(station.asked, ["prepare", "step"])
        XCTAssertEqual(station.center, steps[0].centerHz)
        feed { !runner.status.isRunning }
        XCTAssertEqual(runner.status.phase, .finished)
        XCTAssertEqual(runner.status.message, "Finished the planned passes.")
        XCTAssertEqual(runner.survey?.passesCompleted, 1)
        XCTAssertEqual(runner.survey?.visits, steps.count)
        XCTAssertEqual(station.asked.last, "tune 7000000", "the receiver goes back where it was")
        XCTAssertFalse(station.movesWereTheScans.contains(false), "every move is known as the scan's own")
        XCTAssertFalse(runner.isTuning)
        XCTAssertNil(runner.recordTag)
        XCTAssertEqual(runner.display?.hits.contains { abs($0.centerHz - carrier) < 2e3 }, true)
        let record = ScanStore(directory: directory).records.first
        XCTAssertEqual(record?.hits.count, runner.display?.hits.count, "the results are saved")
        XCTAssertEqual(record?.receiverModel, "Stand-in")
        XCTAssertEqual(record?.antennaName, "Loop")
        XCTAssertEqual(record?.unit, "dBFS")
    }

    func testCarriersAreLoggedAsEndedBecauseTheScanMovedOn() async {
        runner.start()
        XCTAssertTrue(runner.isSettling)
        XCTAssertNil(runner.recordTag, "nothing is logged while the receiver settles")
        XCTAssertTrue(station.endTags.isEmpty)
        feed { runner.recordTag != nil }
        XCTAssertFalse(runner.isSettling)
        XCTAssertEqual(runner.recordTag?.step, 0)
        XCTAssertEqual(runner.recordTag?.pass, 1)
        feed { !station.endTags.isEmpty }
        XCTAssertEqual(station.endTags.first??.endedByRetune, true)
        XCTAssertEqual(station.endTags.first??.step, 0)
        XCTAssertNil(runner.recordTag)
    }

    func testADwellWaitsForTheModulationOfWhatItFound() async {
        runner.store.plan.waitForCharacterization = true
        station.measuresCarriers = true
        runner.start()
        // The step with the carrier stays longer than the survey dwell…
        feed { abs(station.center - carrier) < 0.5e6 && runner.status.candidates > 0 && runner.status.dwellSeconds > 0.5 }
        // …and moves on once the station has measured it.
        let step = runner.status.stepIndex
        station.measuredCarriers = [carrier - 1e3 ... carrier + 1e3]
        let before = time
        feed { !runner.status.isRunning || runner.status.stepIndex != step }
        XCTAssertLessThan(time.timeIntervalSince(before), 0.3)
    }

    func testLinesFromBeforeARetuneAreLeftOut() async {
        runner.start()
        for _ in 0 ..< 100 {
            time += 0.02
            runner.receive(line(at: 7e6))
        }
        XCTAssertTrue(runner.isSettling, "the old tuning's lines don't start the dwell")
        XCTAssertEqual(runner.status.visits, 0)
    }

    func testAPauseHoldsTheStepAndAStopCanLeaveTheReceiverThere() async {
        runner.start()
        feed { runner.status.visits == 1 }
        let center = station.center
        runner.pause()
        XCTAssertTrue(runner.status.isPaused)
        for _ in 0 ..< 200 {
            time += 0.02
            runner.receive(line())
        }
        XCTAssertEqual(runner.status.visits, 1)
        XCTAssertEqual(station.center, center)
        station.center = 7.2e6
        runner.resume()
        XCTAssertEqual(station.center, center, "it goes back to the step it held")
        runner.stop(reason: "By hand.", returnToStart: false)
        XCTAssertEqual(station.center, center)
        XCTAssertEqual(runner.status.message, "By hand.")
        XCTAssertEqual(runner.store.records.count, 1)
        runner.stop(reason: "Again.")
        XCTAssertEqual(runner.status.message, "By hand.", "a scan that has ended can't be stopped")
    }

    func testAScanThatCannotStartSaysWhy() async {
        station.canScan = false
        runner.start()
        XCTAssertEqual(runner.status.message, "A scan needs a receiver: a recording cannot be retuned.")
        station.canScan = true
        station.scanTunableRange = 400e6 ... 500e6
        runner.start()
        XCTAssertEqual(runner.status.message, "The scan ranges are outside the receiver's tuning range.")
        runner.store.plan.ranges = []
        runner.start()
        XCTAssertEqual(runner.status.message, "Add a range to scan first.")
        XCTAssertFalse(runner.status.isRunning)
        XCTAssertFalse(station.asked.contains("step"))
        XCTAssertTrue(runner.store.records.isEmpty)
        runner.station = nil
        runner.start()
        XCTAssertFalse(runner.status.isRunning)
    }

    func testAStationThatGoesAwayEndsNothingBadly() async {
        runner.start()
        feed { runner.status.visits == 1 }
        runner.station = nil
        time += 1
        runner.receive(line())
        XCTAssertEqual(runner.status.visits, 1)
        runner.stop()
        XCTAssertFalse(runner.status.isRunning)
        XCTAssertEqual(runner.store.records.count, 1, "what was measured is still saved")
    }

    func testLevelsAreInTheStationsUnitWhenItIsCalibrated() async {
        station.levelOffset = -30
        runner.start()
        feed { !runner.status.isRunning }
        XCTAssertEqual(runner.display?.unit, "dBm")
        XCTAssertEqual(runner.display?.unitOffsetDB, -30)
        XCTAssertEqual(runner.store.records.first?.unit, "dBm")
    }
}
#endif
