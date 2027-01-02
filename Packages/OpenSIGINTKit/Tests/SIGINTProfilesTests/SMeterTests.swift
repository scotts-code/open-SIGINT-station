// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTProfiles
import XCTest

final class SMeterTests: XCTestCase {
    func testScaleFollowsTheIARURecommendation() {
        XCTAssertEqual(SMeterScale.s9DBm(atHz: 7.2e6), -73)
        XCTAssertEqual(SMeterScale.s9DBm(atHz: 146.52e6), -93)
        XCTAssertEqual(SMeterScale.name(dBm: -73, atHz: 7.2e6), "S9")
        XCTAssertEqual(SMeterScale.name(dBm: -85, atHz: 7.2e6), "S7")
        XCTAssertEqual(SMeterScale.name(dBm: -121, atHz: 7.2e6), "S1")
        XCTAssertEqual(SMeterScale.name(dBm: -160, atHz: 7.2e6), "S0")
        XCTAssertEqual(SMeterScale.name(dBm: -56, atHz: 7.2e6), "S9 + 17 dB")
        XCTAssertEqual(SMeterScale.name(dBm: -56, atHz: 7.2e6, compact: true), "S9+17")
        XCTAssertEqual(SMeterScale.name(dBm: -73, atHz: 146.52e6), "S9 + 20 dB")
    }

    func testPlacesOnTheScaleGoBothWays() {
        XCTAssertEqual(SMeterScale.position(dBm: -73, atHz: 7e6), 0.6, accuracy: 1e-9)
        XCTAssertEqual(SMeterScale.position(dBm: -13, atHz: 7e6), 1, accuracy: 1e-9)
        XCTAssertEqual(SMeterScale.position(dBm: -200, atHz: 7e6), 0)
        for dBm in stride(from: -126.0, through: -14, by: 7) {
            XCTAssertEqual(SMeterScale.dBm(atPosition: SMeterScale.position(dBm: dBm, atHz: 7e6), atHz: 7e6), dBm, accuracy: 1e-9)
        }
    }

    func testThePeakHoldsThenFallsAndTheNumbersChangeTwiceASecond() throws {
        var motion = SMeterMotion()
        motion.update(level: -60, noise: -100, time: 0)
        XCTAssertEqual(motion.shown, -60)
        XCTAssertEqual(motion.snrDB, 40)
        var changes = 0, before = motion.shown
        for step in 1 ... 40 {
            let time = Double(step) / 10
            motion.update(level: -90, noise: -100, time: time)
            XCTAssertEqual(motion.level, -90)
            if time <= 1 { XCTAssertEqual(motion.peak, -60) }
            if motion.shown != before {
                changes += 1
                before = motion.shown
            }
        }
        // 1 s of hold, then 30 dB at 12 dB a second.
        XCTAssertEqual(try XCTUnwrap(motion.peak), -90, accuracy: 0.01)
        XCTAssertLessThanOrEqual(changes, 8)
        motion.update(level: -50, noise: -100, time: 4.1)
        XCTAssertEqual(motion.peak, -50)
    }

    func testTheSNRDoesNotFlickerNearTheNoise() {
        func heard(_ levels: [Double]) -> [Bool] {
            var motion = SMeterMotion()
            return levels.enumerated().map { index, level in
                // Far apart, so each level is its own peak.
                motion.update(level: level, noise: -100, time: Double(index) * 10)
                return motion.snrDB != nil
            }
        }
        XCTAssertEqual(heard([-99, -97, -95, -97, -99, -97]), [false, false, true, true, false, false])
        var motion = SMeterMotion()
        motion.update(level: -90, noise: nil, time: 0)
        XCTAssertNil(motion.snrDB)
    }

    func testTheSquelchKeepsItsLevelAtTheAntenna() {
        var keeper = SquelchKeeper()
        keeper.note(setting: -60, offset: -20, source: 1)
        XCTAssertEqual(keeper.threshold(setting: -60), -60)
        XCTAssertEqual(keeper.dBm(setting: -60), -80)
        // 10 dB less gain: the same signal reads 10 dB lower.
        keeper.note(setting: -60, offset: -10, source: 1)
        XCTAssertEqual(keeper.threshold(setting: -60), -70)
        XCTAssertEqual(keeper.dBm(setting: -60), -80)
        // Not known for a moment: nothing moves.
        keeper.note(setting: -60, offset: nil, source: 0)
        XCTAssertEqual(keeper.threshold(setting: -60), -70)
        // A calibration changes what it is called, not where it is.
        keeper.note(setting: -60, offset: -13, source: 2)
        XCTAssertEqual(keeper.threshold(setting: -60), -70)
        XCTAssertEqual(keeper.dBm(setting: -60), -83)
        // A new setting, from a memory, is for the present gain.
        keeper.note(setting: -65, offset: -13, source: 2)
        XCTAssertEqual(keeper.threshold(setting: -65), -65)
        let setting = keeper.set(dBm: -90, offset: -13)
        keeper.note(setting: setting, offset: -13, source: 2)
        XCTAssertEqual(keeper.dBm(setting: setting), -90)
        keeper.note(setting: nil, offset: -13, source: 2)
        XCTAssertNil(keeper.threshold(setting: nil))
    }

    // MARK: Calibrations at other gains

    private let steps: [Double] = [0, 6, 12, 18, 37]

    private func conditions(gain: Double, lna: Double, notch: Double = 0) -> CalibrationConditions {
        CalibrationConditions(receiverID: "rx", inputName: "A", gainDB: gain, driverOptions: ["lna": lna, "notch": notch])
    }

    private func calibration(gain: Double, lna: Double, fullScale: Double, low: Double = 1e6, high: Double = 30e6) -> LevelCalibration {
        LevelCalibration(conditions: conditions(gain: gain, lna: lna), tier: .signalGenerator,
                         fullScaleDBm: [.init(frequencyHz: low, value: fullScale), .init(frequencyHz: high, value: fullScale)], uncertaintyDB: 1)
    }

    private func carried(_ calibrations: [LevelCalibration], to: CalibrationConditions, at frequency: Double = 7e6) -> LevelCalibration.Carried? {
        LevelCalibration.carried(from: calibrations, to: to, atHz: frequency, lnaOption: "lna", lnaReductionDB: steps)
    }

    func testACalibrationIsCarriedToAnotherGain() throws {
        let made = calibration(gain: 40, lna: 1, fullScale: -30)
        let near = try XCTUnwrap(carried([made], to: conditions(gain: 48, lna: 1)))
        XCTAssertEqual(near.calibration.fullScaleDBm(atHz: 7e6), -22)
        XCTAssertTrue(near.isClose)
        let far = try XCTUnwrap(carried([made], to: conditions(gain: 35, lna: 3)))
        XCTAssertEqual(far.calibration.fullScaleDBm(atHz: 7e6), -23)
        XCTAssertFalse(far.isClose)
        XCTAssertFalse(try XCTUnwrap(carried([made], to: conditions(gain: 40, lna: 1), at: 50e6)).isClose, "outside its frequencies")
        XCTAssertNil(carried([made], to: conditions(gain: 40, lna: 1, notch: 1)), "a notch changes more than the gain")
    }

    func testTheNearestCalibrationIsUsed() throws {
        let all = [calibration(gain: 40, lna: 0, fullScale: -30), calibration(gain: 59, lna: 2, fullScale: -1),
                   calibration(gain: 40, lna: 2, fullScale: -17), calibration(gain: 41, lna: 2, fullScale: 99, low: 40e6, high: 50e6)]
        for order in [all, all.reversed()] {
            let best = try XCTUnwrap(carried(order, to: conditions(gain: 42, lna: 2)))
            XCTAssertEqual(best.calibration.fullScaleDBm(atHz: 7e6), -15)
            XCTAssertTrue(best.isClose)
        }
    }

    func testTypicalFullScale() throws {
        let typical = LevelCalibration.typical(systemGainDB: 50, conditions: conditions(gain: 40, lna: 0), atHz: 7e6)
        XCTAssertEqual(try XCTUnwrap(typical.fullScaleDBm(atHz: 7e6)), 13.5 - 50, accuracy: 0.05)
    }
}
