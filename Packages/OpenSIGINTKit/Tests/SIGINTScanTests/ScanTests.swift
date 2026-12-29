// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles
@testable import SIGINTScan
import XCTest

/// A small deterministic random source for spectrum noise.
struct TestRandom {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// A carrier in the synthetic band: on between `on` and `off` (seconds).
struct TestCarrier {
    var centerHz: Double
    var widthHz: Double
    var levelDB: Float
    var on: Double = -.infinity
    var off: Double = .infinity
    /// On for `dutyOn` of every `period` seconds when set.
    var period: Double?
    var dutyOn: Double = 0
    func isOn(at t: Double) -> Bool {
        guard t >= on, t < off else { return false }
        guard let period else { return true }
        return t.truncatingRemainder(dividingBy: period) < dutyOn
    }
}

/// Spectrum lines of a band with a noise floor and carriers.
struct TestBand {
    var floorDB: Float = -100
    var jitterDB: Double = 1
    var carriers: [TestCarrier] = []
    var bins = 2_048
    var random = TestRandom(state: 7)

    mutating func line(centerHz: Double, sampleRate: Double, time: Double) -> [Float] {
        let binWidth = sampleRate / Double(bins)
        let low = centerHz - sampleRate / 2
        var out = [Float](repeating: 0, count: bins)
        for i in 0 ..< bins {
            let f = low + (Double(i) + 0.5) * binWidth
            var level = floorDB + Float((random.next() - 0.5) * 2 * jitterDB)
            for c in carriers where c.isOn(at: time) && abs(f - c.centerHz) <= c.widthHz / 2 {
                level = max(level, c.levelDB + Float((random.next() - 0.5) * 0.4))
            }
            out[i] = level
        }
        return out
    }
}

/// Runs a scheduler against a synthetic band at `linesPerSecond`, carrying
/// out its tune actions, for `seconds` or until it finishes.
@discardableResult
func runScan(_ scheduler: inout ScanScheduler, band: inout TestBand, sampleRate: Double, seconds: Double,
         linesPerSecond: Double = 30, start: Double = 0, characterize: ((ScanScheduler) -> [ClosedRange<Double>])? = nil)
    -> (results: [ScanStepResult], passes: [Int], finished: Bool, tunes: [ScanStep]) {
    var results: [ScanStepResult] = []
    var passes: [Int] = []
    var tunes: [ScanStep] = []
    var finished = false
    var tuned: Double?
    func handle(_ actions: [ScanAction]) {
        for a in actions {
            switch a {
            case .tune(let step, _):
                tuned = step.centerHz
                tunes.append(step)
            case .stepFinished(let r): results.append(r)
            case .passFinished(let p): passes.append(p)
            case .finished: finished = true
            }
        }
    }
    handle(scheduler.start(at: start))
    var t = start
    while t < start + seconds && !finished {
        t += 1 / linesPerSecond
        guard let center = tuned else { break }
        let line = band.line(centerHz: center, sampleRate: sampleRate, time: t)
        if let characterize { scheduler.markCharacterized(characterize(scheduler)) }
        handle(scheduler.line(powerDB: line, centerHz: center, sampleRate: sampleRate, time: t))
    }
    return (results, passes, finished, tunes)
}

final class ScanPlanTests: XCTestCase {
    func testStepsTileTheRangeWithOverlap() {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("HF", lowerMHz: 2, upperMHz: 30)]
        plan.overlapFraction = 0.1
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        XCTAssertEqual(steps.first?.usableLowHz, 2e6)
        XCTAssertEqual(steps.last?.usableHighHz, 30e6)
        // 28 MHz with 1.35 MHz advance: ceil((28 - 1.5) / 1.35) + 1 = 21 steps.
        XCTAssertEqual(steps.count, 21)
        for (a, b) in zip(steps, steps.dropFirst()) {
            XCTAssertGreaterThanOrEqual(a.usableHighHz - b.usableLowHz, 0.1 * 1.5e6 - 1, "steps overlap by at least the overlap")
        }
    }

    func testNarrowRangeIsOneCenteredStep() {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("20 m", lowerMHz: 14.0, upperMHz: 14.35)]
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].centerHz, 14.175e6, accuracy: 1)
        XCTAssertEqual(steps[0].usableLowHz, 14.0e6)
        XCTAssertEqual(steps[0].usableHighHz, 14.35e6)
    }

    func testRangesMergeAndClipToTheTuningRange() {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("a", lowerMHz: 0.001, upperMHz: 1), ScanRange("b", lowerMHz: 0.5, upperMHz: 2),
                       ScanRange("off", lowerMHz: 5, upperMHz: 6)]
        plan.ranges[2].enabled = false
        XCTAssertEqual(plan.mergedRanges, [0.001e6 ... 2e6])
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1e6, tunable: 0.1e6 ... 2_000e6)
        XCTAssertEqual(steps.first?.usableLowHz, 0.1e6)
        XCTAssertTrue(steps.allSatisfy { $0.centerHz >= 0.1e6 })
    }

    func testOldSettingsDecodeWithDefaults() throws {
        let plan = try JSONDecoder().decode(ScanPlan.self, from: Data("{\"surveyDwellSeconds\": 1.5}".utf8))
        XCTAssertEqual(plan.surveyDwellSeconds, 1.5)
        XCTAssertEqual(plan.settleSeconds, ScanPlan().settleSeconds)
        XCTAssertTrue(plan.adaptiveDwell)
    }

    func testPresetsAreOrderedRanges() {
        for preset in ScanPreset.all {
            XCTAssertFalse(preset.ranges.isEmpty, preset.name)
            XCTAssertTrue(preset.ranges.allSatisfy { $0.lowerHz < $0.upperHz }, preset.name)
        }
    }
}

final class ScanDwellTests: XCTestCase {
    let rate = 2e6

    func plan(adaptive: Bool = true) -> ScanPlan {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("test", lowerMHz: 10, upperMHz: 11.5)]
        plan.settleSeconds = 0.1
        plan.surveyDwellSeconds = 0.3
        plan.maximumDwellSeconds = 4
        plan.adaptiveDwell = adaptive
        plan.passes = 1
        plan.revisitSeconds = 0
        return plan
    }

    func scheduler(_ plan: ScanPlan) -> ScanScheduler {
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        return ScanScheduler(plan: plan, steps: steps, context: ScanMeasurementContext(independence: 1, referencePPM: 0.5,
                                                                                         windowENBWBins: 2))
    }

    func testEmptyStepEndsAfterTheSurveyDwell() throws {
        var s = scheduler(plan())
        var band = TestBand()
        let out = runScan(&s, band: &band, sampleRate: rate, seconds: 5)
        let r = try XCTUnwrap(out.results.first)
        XCTAssertEqual(r.endReason, .survey)
        XCTAssertTrue(r.candidates.isEmpty)
        XCTAssertEqual(r.dwellSeconds, 0.3, accuracy: 0.05)
        XCTAssertEqual(r.start, 0.1, accuracy: 0.04, "dwell starts after the settle time")
        XCTAssertEqual(Double(r.floorDB), -100, accuracy: 1.5)
        XCTAssertTrue(out.finished)
    }

    func testCarrierExtendsTheDwellUntilMeasured() throws {
        var s = scheduler(plan())
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.6e6, widthHz: 10e3, levelDB: -70)]
        let out = runScan(&s, band: &band, sampleRate: rate, seconds: 10)
        let r = try XCTUnwrap(out.results.first)
        XCTAssertEqual(r.endReason, .converged)
        XCTAssertGreaterThan(r.dwellSeconds, 0.29)
        XCTAssertLessThan(r.dwellSeconds, 4)
        let c = try XCTUnwrap(r.candidates.first)
        XCTAssertTrue(c.converged)
        XCTAssertEqual(c.centerHz, 10.6e6, accuracy: 2e3)
        XCTAssertEqual(c.level.mean, -70, accuracy: 1)
        XCTAssertGreaterThan(c.snrDB, 25)
    }

    func testWaitsForCharacterizationThenEnds() throws {
        var s = scheduler(plan())
        s.requireCharacterization = true
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.6e6, widthHz: 10e3, levelDB: -70)]
        // The inventory reports the carrier measured 1.5 s into the dwell.
        let out = runScan(&s, band: &band, sampleRate: rate, seconds: 10) { s in
            guard let a = s.accumulator, a.elapsed >= 1.5 else { return [] }
            return [10.59e6 ... 10.61e6]
        }
        let r = try XCTUnwrap(out.results.first)
        XCTAssertEqual(r.endReason, .converged)
        XCTAssertEqual(r.dwellSeconds, 1.5, accuracy: 0.1)
        XCTAssertTrue(r.candidates[0].characterized)
    }

    func testMaximumDwellCapsAnUncharacterizedCarrier() throws {
        var s = scheduler(plan())
        s.requireCharacterization = true
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.6e6, widthHz: 10e3, levelDB: -70)]
        let out = runScan(&s, band: &band, sampleRate: rate, seconds: 10)
        let r = try XCTUnwrap(out.results.first)
        XCTAssertEqual(r.endReason, .maximum)
        XCTAssertEqual(r.dwellSeconds, 4, accuracy: 0.05)
    }

    func testFixedDwellWhenAdaptiveIsOff() throws {
        var s = scheduler(plan(adaptive: false))
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.6e6, widthHz: 10e3, levelDB: -70)]
        let out = runScan(&s, band: &band, sampleRate: rate, seconds: 10)
        XCTAssertEqual(out.results.first?.endReason, .survey)
        XCTAssertEqual(out.results.first?.dwellSeconds ?? 0, 0.3, accuracy: 0.05)
    }

    func testLinesFromBeforeTheRetuneAreIgnored() {
        var s = scheduler(plan())
        _ = s.start(at: 0)
        let wrong = [Float](repeating: -100, count: 1_024)
        XCTAssertTrue(s.line(powerDB: wrong, centerHz: 99e6, sampleRate: rate, time: 1).isEmpty)
        XCTAssertEqual(s.phase, .settling)
        _ = s.line(powerDB: wrong, centerHz: s.currentStep?.centerHz, sampleRate: rate, time: 1)
        XCTAssertEqual(s.phase, .dwelling)
    }

    func testPauseResumeAndStop() throws {
        var s = scheduler(plan())
        var band = TestBand()
        guard case .tune(let step, _)? = s.start(at: 0).first else { return XCTFail("no tune") }
        for i in 1 ... 6 {
            let t = Double(i) / 30
            _ = s.line(powerDB: band.line(centerHz: step.centerHz, sampleRate: rate, time: t), centerHz: step.centerHz,
                       sampleRate: rate, time: t)
        }
        s.pause()
        XCTAssertEqual(s.phase, .paused)
        XCTAssertNil(s.accumulator)
        let resumed = s.resume(at: 10)
        XCTAssertEqual(resumed, [.tune(step, revisit: false)])
        XCTAssertEqual(s.totalVisits, 1, "a resume is not a new visit")
        for i in 1 ... 6 {
            let t = 10 + 0.1 + Double(i) / 30
            _ = s.line(powerDB: band.line(centerHz: step.centerHz, sampleRate: rate, time: t), centerHz: step.centerHz,
                       sampleRate: rate, time: t)
        }
        let partial = try XCTUnwrap(s.stop())
        XCTAssertEqual(partial.endReason, .interrupted)
        XCTAssertEqual(s.phase, .finished)
    }
}

final class ScanScheduleTests: XCTestCase {
    func testPassesAndRevisitsOfStepsWithSignals() {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("test", lowerMHz: 10, upperMHz: 16)]
        plan.settleSeconds = 0.1
        plan.surveyDwellSeconds = 0.3
        plan.adaptiveDwell = false
        // A pass takes 2 s; the carrier's step is due back after 1 s.
        plan.revisitSeconds = 1
        plan.revisitShare = 0.25
        plan.passes = 3
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        XCTAssertEqual(steps.count, 5)
        var s = ScanScheduler(plan: plan, steps: steps)
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.5e6, widthHz: 10e3, levelDB: -70)]
        let out = runScan(&s, band: &band, sampleRate: 2e6, seconds: 120)
        XCTAssertTrue(out.finished)
        XCTAssertEqual(out.passes, [1, 2, 3])
        let revisits = out.results.filter(\.revisit)
        XCTAssertFalse(revisits.isEmpty, "the step with the carrier is revisited")
        XCTAssertTrue(revisits.allSatisfy { $0.step.index == 0 })
        XCTAssertLessThanOrEqual(Double(revisits.count) / Double(out.results.count), 0.25 + 1e-9)
        // Every step is still visited once per pass.
        for i in steps.indices {
            XCTAssertEqual(out.results.filter { !$0.revisit && $0.step.index == i }.count, 3, "step \(i)")
        }
    }

    func testNoRevisitsWhenTurnedOff() {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("test", lowerMHz: 10, upperMHz: 16)]
        plan.adaptiveDwell = false
        plan.revisitSeconds = 0
        plan.passes = 2
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        var s = ScanScheduler(plan: plan, steps: steps)
        var band = TestBand()
        band.carriers = [TestCarrier(centerHz: 10.5e6, widthHz: 10e3, levelDB: -70)]
        let out = runScan(&s, band: &band, sampleRate: 2e6, seconds: 60)
        XCTAssertEqual(out.results.filter(\.revisit).count, 0)
        XCTAssertEqual(out.results.count, 2 * steps.count)
    }
}

final class ScanSurveyTests: XCTestCase {
    func survey(carriers: [TestCarrier], passes: Int, floorDB: Float = -100, seconds: Double = 300)
        -> (ScanSurvey, [ScanStepResult]) {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("low", lowerMHz: 10, upperMHz: 13), ScanRange("high", lowerMHz: 13, upperMHz: 16)]
        plan.settleSeconds = 0.1
        plan.surveyDwellSeconds = 0.5
        plan.adaptiveDwell = false
        plan.revisitSeconds = 0
        plan.passes = passes
        let steps = ScanStepPlanner.steps(for: plan, usableWidth: 1.5e6)
        var s = ScanScheduler(plan: plan, steps: steps)
        var band = TestBand()
        band.floorDB = floorDB
        band.carriers = carriers
        var survey = ScanSurvey(name: "test", plan: plan, steps: steps, started: 0, resolutionHz: 2e6 / 2_048)
        let out = runScan(&s, band: &band, sampleRate: 2e6, seconds: seconds)
        var passIndex = 0
        for r in out.results {
            survey.add(r)
            if r.step.index == steps.count - 1 && !r.revisit {
                survey.passFinished(time: r.end)
                passIndex += 1
            }
        }
        return (survey, out.results)
    }

    func testStitchedFloorOccupancyAndPasses() {
        let (survey, _) = survey(carriers: [TestCarrier(centerHz: 11e6, widthHz: 20e3, levelDB: -60)], passes: 3)
        let grid = survey.grid
        XCTAssertEqual(survey.passesCompleted, 3)
        XCTAssertEqual(grid.passRows.count, 3)
        let floor = grid.floor.filter(\.isFinite).sorted()
        XCTAssertEqual(Double(floor[floor.count / 2]), -100, accuracy: 1.5)
        XCTAssertFalse(grid.floor.contains { !$0.isFinite }, "the steps cover every column")
        let occupancy = grid.occupancy
        XCTAssertGreaterThan(occupancy[grid.column(of: 11e6)], 0.9)
        XCTAssertLessThan(occupancy[grid.column(of: 14e6)], 0.05)
        let median = grid.percentile(0.5)
        XCTAssertEqual(Double(median[grid.column(of: 11e6)]), -60, accuracy: 2)
        XCTAssertEqual(survey.hits.count, 1)
        XCTAssertEqual(survey.hits[0].centerHz, 11e6, accuracy: 2e3)
        XCTAssertEqual(survey.hits[0].visitDutyCycle, 1, accuracy: 1e-9)
    }

    func testIntermittentCarrierHasPartialVisitDutyCycle() throws {
        // On 2 s of every 10 s: some visits find it, others do not.
        let (survey, _) = survey(carriers: [TestCarrier(centerHz: 14.5e6, widthHz: 10e3, levelDB: -65, period: 10, dutyOn: 2)],
                                 passes: 12)
        let hit = try XCTUnwrap(survey.hits.first)
        XCTAssertGreaterThanOrEqual(hit.visitsChecked, 12)
        XCTAssertGreaterThan(hit.visitDutyCycle, 0)
        XCTAssertLessThan(hit.visitDutyCycle, 0.8)
    }

    func testBandSummariesAndTheP372Comparison() throws {
        // A 0 dB calibration with a 977 Hz bin (1-bin ENBW): a -100 dBFS
        // floor is about -130 dBm/Hz, near residential noise at 11.5 MHz.
        let (survey, _) = survey(carriers: [TestCarrier(centerHz: 11e6, widthHz: 20e3, levelDB: -60)], passes: 2)
        let uncalibrated = survey.bandSummaries()
        XCTAssertEqual(uncalibrated.map(\.name), ["low", "high"])
        XCTAssertEqual(uncalibrated[0].unit, "dBFS")
        XCTAssertNil(uncalibrated[0].noise)
        XCTAssertEqual(uncalibrated[0].hits, 1)
        XCTAssertEqual(uncalibrated[1].hits, 0)
        XCTAssertEqual(uncalibrated[0].floorDB, -100, accuracy: 1.5)
        let calibrated = survey.bandSummaries(calibrationOffset: { _ in 0 })
        let low = try XCTUnwrap(calibrated.first)
        XCTAssertEqual(low.unit, "dBm")
        let density = try XCTUnwrap(low.densityDBmPerHz)
        XCTAssertEqual(density, -100 - 10 * log10(2e6 / 2_048), accuracy: 1.5)
        let noise = try XCTUnwrap(low.noise)
        XCTAssertEqual(noise.verdict, .withinEnvironments)
        XCTAssertNotNil(noise.nearest)
    }

    func testRecordThinsAndAppliesTheUnit() throws {
        let (survey, _) = survey(carriers: [], passes: 1)
        let record = ScanSurveyRecord(survey: survey, ended: Date(), bands: survey.bandSummaries(), unit: "dBm", unitOffsetDB: 10)
        XCTAssertLessThanOrEqual(record.frequencies.count, ScanSurveyRecord.maximumColumns)
        let floor = record.floor.filter(\.isFinite).sorted()
        XCTAssertEqual(Double(floor[floor.count / 2]), -90, accuracy: 1.5)
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(ScanSurveyRecord.self, from: data).hits, record.hits)
    }
}

final class ScanNoiseTests: XCTestCase {
    func testEnvironmentsAndVerdicts() {
        // P.372 residential at 10 MHz: Fam = 72.5 - 27.7 = 44.8 dB, so -129.2 dBm/Hz.
        XCTAssertEqual(NoiseEnvironment.residential.densityDBmPerHz(atHz: 10e6), -129.18, accuracy: 0.01)
        XCTAssertEqual(ScanNoiseComparison(frequencyHz: 10e6, measuredDBmPerHz: -129, receiverNoiseFigureDB: nil).nearest, .residential)
        XCTAssertEqual(ScanNoiseComparison(frequencyHz: 10e6, measuredDBmPerHz: -100, receiverNoiseFigureDB: nil).verdict,
                       .aboveEnvironments)
        XCTAssertEqual(ScanNoiseComparison(frequencyHz: 10e6, measuredDBmPerHz: -160, receiverNoiseFigureDB: nil).verdict,
                       .belowEnvironments)
        // A 20 dB noise figure at 100 MHz is above quiet rural there.
        XCTAssertEqual(ScanNoiseComparison(frequencyHz: 100e6, measuredDBmPerHz: -153, receiverNoiseFigureDB: 20).verdict,
                       .receiverLimited)
        XCTAssertEqual(ScanNoiseComparison(frequencyHz: 400e6, measuredDBmPerHz: -150, receiverNoiseFigureDB: nil).verdict, .outOfRange)
    }
}
