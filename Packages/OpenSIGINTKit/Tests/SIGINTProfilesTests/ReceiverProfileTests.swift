// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTProfiles

final class ReceiverProfileTests: XCTestCase {
    let rsp = ReceiverProfile.rspduo

    func testRSPduoADCResolutionFallsWithSampleRate() {
        XCTAssertEqual(rsp.effectiveBits(sampleRate: 2e6), 14)
        XCTAssertEqual(rsp.effectiveBits(sampleRate: 6.048e6), 14)
        XCTAssertEqual(rsp.effectiveBits(sampleRate: 7e6), 12)
        XCTAssertEqual(rsp.effectiveBits(sampleRate: 9e6), 10)
        XCTAssertEqual(rsp.effectiveBits(sampleRate: 10e6), 8)
        XCTAssertEqual(rsp.dynamicRangeDB(sampleRate: 2e6), 6.02 * 14 + 1.76, accuracy: 1e-9)
        var measured = rsp
        measured.measuredENOB = 11.2
        XCTAssertEqual(measured.effectiveBits(sampleRate: 2e6), 11.2)
    }

    func testUsableBandwidthPerMode() {
        XCTAssertEqual(rsp.usableBandwidth(sampleRate: 2e6), 1.6e6, accuracy: 1e-6)
        XCTAssertEqual(rsp.usableBandwidth(sampleRate: 10e6), 8e6, accuracy: 1e-6, "capped by the widest IF filter")
        XCTAssertEqual(rsp.usableBandwidth(sampleRate: 2e6, modeName: "dual tuner"), 1.536e6, accuracy: 1e-6)
    }

    func testReferenceUncertaintyBeforeAndAfterCalibration() {
        XCTAssertEqual(rsp.referenceStandardUncertaintyPPM, 0.5 / 3.0.squareRoot(), accuracy: 1e-12)
        var calibrated = rsp
        calibrated.calibration = ReceiverCalibration(frequencyOffsetPPM: 0.31, residualPPM: 0.01, reference: "WWV 10 MHz")
        XCTAssertEqual(calibrated.referenceStandardUncertaintyPPM, 0.01)
        XCTAssertEqual(calibrated.referenceOffsetPPM, 0.31)
    }

    func testSettingsChecks() {
        let good = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z", gain: .fixed(dB: 40))
        XCTAssertEqual(rsp.issues(with: good), [])

        var hiZTooHigh = good
        hiZTooHigh.centerFrequencyHz = 100e6
        XCTAssertEqual(rsp.issues(with: hiZTooHigh), [.frequencyOutsideInput(frequencyHz: 100e6, input: "Tuner 1 Hi-Z", range: FrequencyRange(lowerHz: 1e3, upperHz: 30e6))])

        var dualTooFast = good
        dualTooFast.modeName = "dual tuner"
        dualTooFast.sampleRate = 4e6
        XCTAssertEqual(rsp.issues(with: dualTooFast), [.sampleRateNotSupported(rate: 4e6, mode: "dual tuner")])

        var agc = good
        agc.gain = .agc
        let issues = rsp.issues(with: agc)
        XCTAssertEqual(issues, [.agcInMeasurementMode])
        XCTAssertFalse(issues[0].isError, "AGC is a warning, not an error")

        var bad = good
        bad.inputName = "Tuner 3"
        bad.fftSize = 1000
        bad.centerFrequencyHz = 3e9
        XCTAssertEqual(Set(rsp.issues(with: bad).map(\.description)).count, 3)
        XCTAssertTrue(rsp.issues(with: bad).allSatisfy(\.isError))
    }

    func testProfileJSONRoundTrip() throws {
        var profile = rsp
        profile.calibration = ReceiverCalibration(frequencyOffsetPPM: 0.2, residualPPM: 0.02, date: Date(timeIntervalSince1970: 1_800_000_000),
                                                  fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -10)], amplitudeUncertaintyDB: 0.5)
        profile.spurs = [Spur(frequencyHz: 24e6, levelDBFS: -100, notes: "reference harmonic")]
        let data = try JSONEncoder.profiles.encode(profile)
        XCTAssertEqual(try JSONDecoder.profiles.decode(ReceiverProfile.self, from: data), profile)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(text.contains("\"minimum\" : 2000000"), "sample-rate ranges are readable JSON")
    }

    func testFrequencyTableInterpolation() {
        let table = [FrequencyPoint(frequencyHz: 10, value: 1), FrequencyPoint(frequencyHz: 20, value: 3)]
        XCTAssertEqual(table.interpolated(atHz: 15), 2)
        XCTAssertEqual(table.interpolated(atHz: 5), 1)
        XCTAssertEqual(table.interpolated(atHz: 25), 3)
        XCTAssertNil([FrequencyPoint]().interpolated(atHz: 1))
        XCTAssertEqual(rsp.noiseFigureDB.interpolated(atHz: 150e6) ?? 0, 3.3, accuracy: 1e-9)
    }
}
