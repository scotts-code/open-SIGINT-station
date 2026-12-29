// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTProfiles

/// Expected values were computed independently (by hand and in Python)
/// from the formulas documented in AccuracyModel.
final class AccuracyModelTests: XCTestCase {
    /// RSPduo, Hi-Z input, 2 MS/s at 10 MHz, 4096-point FFT, fixed gain.
    let model = AccuracyModel(
        receiver: .rspduo,
        settings: ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z", gain: .fixed(dB: 40), fftSize: 4_096)
    )

    func testDerivedQuantities() {
        XCTAssertEqual(model.binWidth, 488.28125)
        XCTAssertEqual(model.samplePeriod, 0.5e-6)
        XCTAssertEqual(model.usableBandwidth, 1.6e6, accuracy: 1e-6)
        XCTAssertEqual(model.receiverRiseTime, 4.375e-7, accuracy: 1e-15)
        XCTAssertEqual(model.effectiveBits, 14)
    }

    func testFrequencyUncertaintyFromBinAndReference() throws {
        let u = try XCTUnwrap(model.frequency(atHz: 10e6).uncertainty)
        XCTAssertEqual(u.contributions[0].standard, 2.886751345948129, accuracy: 1e-9, "0.5 ppm bound / sqrt(3) at 10 MHz")
        XCTAssertEqual(u.contributions[1].standard, 140.95465556387347, accuracy: 1e-9, "bin / sqrt(12)")
        XCTAssertEqual(u.standard, 140.9842127986802, accuracy: 1e-9)
        XCTAssertEqual(u.resolution, 488.28125)
        XCTAssertEqual(u.expanded(), 2 * u.standard)
        XCTAssertEqual(u.dominant?.name, "FFT bin quantization")
        XCTAssertEqual(u.unit, .hertz)
    }

    func testFrequencyUncertaintyWithSNRUsesTheCramerRaoBound() throws {
        let u = try XCTUnwrap(model.frequency(atHz: 10e6, snrDB: 10, samples: 4_096).uncertainty)
        XCTAssertEqual(u.contributions[1].standard, 0.9405585669430307, accuracy: 1e-9)
        XCTAssertEqual(u.dominant?.name, "reference oscillator", "at high SNR the oscillator dominates, so calibrate against WWV")
        var calibrated = ReceiverProfile.rspduo
        calibrated.calibration = ReceiverCalibration(frequencyOffsetPPM: 0.3, residualPPM: 0.01)
        let after = try XCTUnwrap(AccuracyModel(receiver: calibrated, settings: model.settings).frequency(atHz: 10e6, snrDB: 10, samples: 4_096).uncertainty)
        XCTAssertEqual(after.contributions[0].standard, 0.1, accuracy: 1e-12)
    }

    func testFrequencyOutsideRangeIsRefused() {
        XCTAssertEqual(model.frequency(atHz: 3e9).reason, .outsideTuningRange(frequencyHz: 3e9))
    }

    func testTOAQuantizedWithoutSNRAndInterpolatedWithIt() throws {
        let plain = try XCTUnwrap(model.timeOfArrival().uncertainty)
        XCTAssertEqual(plain.standard, 0.5e-6 / 12.0.squareRoot(), accuracy: 1e-15)
        XCTAssertEqual(plain.resolution, 0.5e-6)
        // 2 us edge at 20 dB: t_r = sqrt(2^2 + 0.4375^2) us, sigma = t_r / sqrt(200).
        let interpolated = try XCTUnwrap(model.timeOfArrival(snrDB: 20, riseTime: 2e-6).uncertainty)
        XCTAssertEqual(interpolated.standard, 1.4476543527375586e-07, accuracy: 1e-15)
        XCTAssertEqual(interpolated.contributions.map(\.name), ["edge noise"])
        // A fast edge (shorter than two samples) keeps the quantization term.
        let fast = try XCTUnwrap(model.timeOfArrival(snrDB: 20, riseTime: 0.1e-6).uncertainty)
        XCTAssertEqual(fast.contributions.count, 2)
    }

    func testPulseWidthNeedsFourSamples() throws {
        let reason = try XCTUnwrap(model.pulseWidth(1e-6).reason)
        XCTAssertEqual(reason, .tooFewSamples(parameter: "PW", samples: 2, required: 4, sampleRate: 2e6))
        XCTAssertEqual(reason.description, "PW below 4 samples at 2 MS/s (2.0 samples)")
        let u = try XCTUnwrap(model.pulseWidth(10e-6).uncertainty)
        XCTAssertEqual(u.standard, 2.0.squareRoot() * 0.5e-6 / 12.0.squareRoot(), accuracy: 1e-15)
        // At 10 MS/s single tuner the same 1 us pulse is measurable.
        var fast = model.settings
        fast.sampleRate = 10e6
        XCTAssertTrue(AccuracyModel(receiver: .rspduo, settings: fast).pulseWidth(1e-6).isMeasurable)
    }

    func testPRILineFit() throws {
        let toa = 0.5e-6 / 12.0.squareRoot()
        let one = try XCTUnwrap(model.pri(1e-3).uncertainty)
        XCTAssertEqual(one.contributions[0].standard, 2.0.squareRoot() * toa, accuracy: 1e-15)
        let many = try XCTUnwrap(model.pri(1e-3, intervalCount: 9).uncertainty)
        XCTAssertEqual(many.contributions[0].standard, toa * (12.0 / (10 * 99)).squareRoot(), accuracy: 1e-15)
        XCTAssertEqual(many.contributions[1].standard, 0.5 / 3.0.squareRoot() * 1e-6 * 1e-3, accuracy: 1e-18)
        XCTAssertLessThan(many.standard, one.standard)
    }

    func testRiseTimeLimits() throws {
        XCTAssertEqual(model.riseTime(0.1e-6).reason, .fasterThanReceiver(parameter: "Rise time", value: 0.1e-6, limit: 4.375e-7))
        XCTAssertEqual(model.riseTime(1.2e-6).reason, .tooFewSamples(parameter: "Rise time", samples: 2.4, required: 3, sampleRate: 2e6))
        XCTAssertTrue(model.riseTime(2e-6, snrDB: 30).isMeasurable)
    }

    func testBandwidthAndSweep() throws {
        XCTAssertEqual(model.bandwidth(2e6).reason, .widerThanBandwidth(parameter: "Bandwidth", bandwidthHz: 2e6, usableHz: 1.6e6))
        XCTAssertEqual(try XCTUnwrap(model.bandwidth(40e3).uncertainty).standard, 2.0.squareRoot() * 488.28125 / 12.0.squareRoot(), accuracy: 1e-9)
        // OTH-like sweep: 40 kHz at 43 sweeps/s, rate 1.72 MHz/s; 11 frames of 2.048 ms.
        let sweep = try XCTUnwrap(model.sweepRate(rateHzPerSecond: 1.72e6, sweepDuration: 1 / 43.0, sweepBandwidthHz: 40e3).uncertainty)
        XCTAssertEqual(sweep.contributions[0].standard, 6562.255413093331, accuracy: 1e-6)
        XCTAssertEqual(sweep.contributions[0].name, "line fit over 11 FFT frames")
        XCTAssertEqual(sweep.unit, .hertzPerSecond)
        XCTAssertNotNil(model.sweepRate(rateHzPerSecond: 1e6, sweepDuration: 0.001, sweepBandwidthHz: 1e3).reason, "too short to track")
    }

    func testAmplitude() throws {
        let u = try XCTUnwrap(model.amplitude(snrDB: 10, samples: 100).uncertainty)
        XCTAssertEqual(u.standard, 0.19901873372232803, accuracy: 1e-12)
        var agc = model.settings
        agc.gain = .agc
        XCTAssertEqual(AccuracyModel(receiver: .rspduo, settings: agc).amplitude(snrDB: 10, samples: 100).reason, .gainNotFixed(parameter: "Amplitude"))
        XCTAssertEqual(model.absoluteAmplitude(snrDB: 10, samples: 100).reason, .notCalibrated(parameter: "Absolute amplitude"))

        var calibrated = ReceiverProfile.rspduo
        calibrated.calibration = ReceiverCalibration(frequencyOffsetPPM: 0, residualPPM: 0.01, fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -10)], amplitudeUncertaintyDB: 0.7)
        let antenna = AntennaProfile(id: "cal", name: "Calibrated loop", type: .activeLoop, usableRange: FrequencyRange(lowerHz: 10e3, upperHz: 30e6),
                                     antennaFactorDBPerMeter: [FrequencyPoint(frequencyHz: 10e6, value: 12)])
        let absolute = try XCTUnwrap(AccuracyModel(receiver: calibrated, settings: model.settings, antenna: antenna).absoluteAmplitude(snrDB: 10, samples: 100).uncertainty)
        XCTAssertEqual(absolute.standard, (0.19901873372232803 * 0.19901873372232803 + 0.49).squareRoot(), accuracy: 1e-12)
    }

    func testScanPeriodNeedsThreeScans() throws {
        XCTAssertEqual(model.scanPeriod(5, observationTime: 12, pri: 1e-3).reason, .tooFewRepetitions(parameter: "Scan period", observed: 2, required: 3))
        let u = try XCTUnwrap(model.scanPeriod(5, observationTime: 50, pri: 1e-3).uncertainty)
        XCTAssertEqual(u.standard, 3.178208630818641e-05, accuracy: 1e-15)
    }

    func testAbsoluteTimeAndSpurs() throws {
        XCTAssertEqual(try XCTUnwrap(model.absoluteTime().uncertainty).standard, (0.01 * 0.01 + 0.005 * 0.005).squareRoot(), accuracy: 1e-15)
        var profile = ReceiverProfile.rspduo
        profile.spurs = [Spur(frequencyHz: 24e6), Spur(frequencyHz: 24.0002e6)]
        let spurModel = AccuracyModel(receiver: profile, settings: model.settings)
        XCTAssertEqual(spurModel.possibleSpur(atHz: 24.0003e6)?.frequencyHz, 24.0002e6)
        XCTAssertNil(spurModel.possibleSpur(atHz: 24.01e6))
    }

    func testSyntheticProfileIsLimitedOnlyBySamplingAndNoise() throws {
        let synthetic = AccuracyModel(receiver: .synthetic(sampleRate: 1e6), settings: ReceiverSettings(sampleRate: 1e6, centerFrequencyHz: 10e6, fftSize: 1_024))
        let f = try XCTUnwrap(synthetic.frequency().uncertainty)
        XCTAssertEqual(f.contributions[0].standard, 0)
        XCTAssertEqual(synthetic.usableBandwidth, 1e6)
        XCTAssertEqual(synthetic.settingsIssues, [])
    }

    func testConservativeDefault() {
        let unknown = ReceiverProfile.conservativeDefault(sampleRate: 2.4e6)
        XCTAssertEqual(unknown.referenceAccuracyPPM, 50)
        XCTAssertEqual(unknown.effectiveBits(sampleRate: 2.4e6), 8)
        XCTAssertEqual(unknown.issues(with: ReceiverSettings(sampleRate: 2.4e6, centerFrequencyHz: 915e6)), [])
    }
}
