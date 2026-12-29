// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTProfiles

final class SDRAndAnalyzerProfileTests: XCTestCase {
    func testNewProfilesAreInTheLibraryAndDocumented() {
        for profile in ReceiverProfile.sdrLibrary + ReceiverProfile.spectrumAnalyzerLibrary {
            XCTAssertNotNil(ReceiverProfile.builtIn(id: profile.id), profile.id)
            XCTAssertTrue(profile.sources?.allSatisfy { $0.url?.hasPrefix("https://") ?? false } ?? false, profile.id)
            XCTAssertFalse(profile.uncertainValues?.isEmpty ?? true, profile.id)
            XCTAssertNil(profile.serialNumber, profile.id)
            XCTAssertGreaterThan(profile.referenceAccuracyPPM, 0, profile.id)
        }
    }

    // MARK: HackRF One

    func testHackRFMatchesPublishedSpecs() {
        let hackrf = ReceiverProfile.hackrfOne
        XCTAssertTrue(hackrf.covers(1e6))
        XCTAssertTrue(hackrf.covers(6e9))
        XCTAssertFalse(hackrf.covers(0.5e6))
        XCTAssertEqual(hackrf.adcBits, 8)
        XCTAssertEqual(hackrf.dynamicRangeDB(sampleRate: 20e6), 6.02 * 8 + 1.76, accuracy: 1e-9)
        XCTAssertEqual(hackrf.usableBandwidth(sampleRate: 20e6), 15e6, accuracy: 1)
        XCTAssertEqual(hackrf.externalClockInput?.frequenciesHz, [10e6])
        XCTAssertTrue(hackrf.providesIQ)
        XCTAssertTrue(hackrf.providesSweeps)

        let good = ReceiverSettings(sampleRate: 10e6, centerFrequencyHz: 433.92e6, inputName: "ANTENNA", gain: .fixed(dB: 32))
        XCTAssertEqual(hackrf.issues(with: good), [])
        var tooFast = good
        tooFast.sampleRate = 25e6
        XCTAssertEqual(hackrf.issues(with: tooFast), [.sampleRateNotSupported(rate: 25e6, mode: "receive")])
    }

    func testHackRFCrystalDominatesUntilAGPSDOIsFitted() {
        var hackrf = ReceiverProfile.hackrfOne
        let settings = ReceiverSettings(sampleRate: 10e6, centerFrequencyHz: 1e9)
        let free = AccuracyModel(receiver: hackrf, settings: settings).minimumFrequencySeparationHz()
        // 25 ppm bound at 1 GHz: u = 25e3 / sqrt(3) Hz, separation 2 sqrt(2) u, about 41 kHz.
        XCTAssertEqual(free, 2 * 2.0.squareRoot() * 25e3 / 3.0.squareRoot(), accuracy: 1)

        hackrf.frequencyReference = GPSDODevice.leoBodnarLBE1421.reference(frequencyHz: 10e6, lockStatus: .locked)
        let locked = AccuracyModel(receiver: hackrf, settings: settings).minimumFrequencySeparationHz()
        XCTAssertLessThan(locked, 0.1, "1e-11 at 1 GHz is 0.01 Hz")
    }

    // MARK: tinySA

    func testTinySAIsSweepOnly() {
        let tinySA = ReceiverProfile.tinySAUltraPlusZS407
        XCTAssertFalse(tinySA.providesIQ)
        XCTAssertTrue(tinySA.providesSweeps)
        XCTAssertTrue(tinySA.covers(7.3e9))
        XCTAssertFalse(tinySA.supportsExternalReference)
        XCTAssertNil(tinySA.externalClockInput)
        let iqSettings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 100e6)
        XCTAssertEqual(tinySA.issues(with: iqSettings), [.noIQStream])
    }

    func testTinySASweepLimitsFollowTheSpecification() throws {
        let tinySA = ReceiverProfile.tinySAUltraPlusZS407
        // 88 to 108 MHz, 450 points (44.6 kHz apart), 100 kHz RBW.
        let settings = SweepSettings(startHz: 88e6, stopHz: 108e6, points: 450, rbwHz: 100e3)
        let sweep = SweepAccuracy(receiver: tinySA, settings: settings)
        XCTAssertEqual(sweep.issues, [])

        let frequency = try XCTUnwrap(sweep.frequency(atHz: 100e6).uncertainty)
        // Readout: 100 kHz / sqrt(3); reference: 5 ppm at 100 MHz is 500 Hz bound.
        let readout = 100e3 / 3.0.squareRoot()
        let reference = 500 / 3.0.squareRoot()
        XCTAssertEqual(frequency.standard, (readout * readout + reference * reference).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(sweep.resolvableSeparationHz, 100e3, accuracy: 1)

        let level = try XCTUnwrap(sweep.level(atHz: 100e6).uncertainty)
        XCTAssertEqual(level.standard, (4.0 / 3 + 0.25 / 12).squareRoot(), accuracy: 1e-9)
        let high = try XCTUnwrap(sweep.level(atHz: 5.8e9).uncertainty)
        XCTAssertGreaterThan(high.standard, level.standard, "+/-5 dB above 5.3 GHz")

        XCTAssertEqual(try XCTUnwrap(sweep.minimumSweepTimeSeconds), 0.45, accuracy: 1e-9)
        // A 1 ms burst is caught by at most (1 ms + 1 ms dwell) / 0.45 s of sweeps.
        XCTAssertEqual(try XCTUnwrap(sweep.maximumInterceptProbability(burstSeconds: 1e-3)), 2e-3 / 0.45, accuracy: 1e-9)
        XCTAssertEqual(sweep.maximumInterceptProbability(burstSeconds: 10), 1)
    }

    func testSweepSettingsAreChecked() {
        let tinySA = ReceiverProfile.tinySAUltraPlusZS407
        let wide = SweepAccuracy(receiver: tinySA, settings: SweepSettings(startHz: 100e3, stopHz: 7.3e9, points: 450, rbwHz: 850e3))
        XCTAssertEqual(wide.issues.count, 1)
        XCTAssertFalse(wide.issues[0].isError, "gaps between points are a warning")
        let bad = SweepAccuracy(receiver: tinySA, settings: SweepSettings(startHz: 10e3, stopHz: 8e9, points: 450, rbwHz: 50e3))
        XCTAssertTrue(bad.issues.contains(.rbwNotOffered(rbwHz: 50e3)))
        XCTAssertTrue(bad.issues.contains(.outsideCoverage(frequencyHz: 10e3)))
        XCTAssertTrue(bad.issues.contains(.outsideCoverage(frequencyHz: 8e9)))
        let rspduo = SweepAccuracy(receiver: .rspduo, settings: SweepSettings(startHz: 1e6, stopHz: 2e6, points: 10, rbwHz: 1e3))
        XCTAssertEqual(rspduo.issues, [.notASweepSource])
    }

    func testHackRFSweepLevelsAreRelativeUntilCalibrated() {
        let sweep = SweepAccuracy(receiver: .hackrfOne, settings: SweepSettings(startHz: 2.4e9, stopHz: 2.5e9, points: 101, rbwHz: 1e6))
        XCTAssertEqual(sweep.issues, [])
        XCTAssertEqual(sweep.level(atHz: 2.45e9).reason, .notCalibrated(parameter: "Absolute level"))
        XCTAssertNotNil(sweep.frequency(atHz: 2.45e9).uncertainty)
        XCTAssertNil(sweep.minimumSweepTimeSeconds)
    }

    // MARK: LBE-1421

    func testOneLBE1421FeedsTheRSPduoAndTheHackRFAtOnce() throws {
        let lbe = GPSDODevice.leoBodnarLBE1421
        let plan = lbe.plan(for: [.rspduo, .hackrfOne])
        XCTAssertTrue(plan.works, "\(plan.problems) \(plan.assignments.map(\.warnings))")
        XCTAssertEqual(try XCTUnwrap(plan.assignment(for: ReceiverProfile.rspduo.id)).frequencyHz, 24e6)
        XCTAssertEqual(try XCTUnwrap(plan.assignment(for: ReceiverProfile.hackrfOne.id)).frequencyHz, 10e6)
        XCTAssertNotEqual(plan.assignment(for: ReceiverProfile.rspduo.id)?.outputName,
                          plan.assignment(for: ReceiverProfile.hackrfOne.id)?.outputName)
    }

    func testLowPowerModeIsTooWeakForTheRSPduo() throws {
        let plan = GPSDODevice.leoBodnarLBE1421.plan(for: [.rspduo], lowPower: true)
        XCTAssertFalse(plan.works)
        XCTAssertFalse(try XCTUnwrap(plan.assignment(for: ReceiverProfile.rspduo.id)).warnings.isEmpty)
    }

    func testPlanReportsWhatCannotWork() {
        var shared = GPSDODevice.leoBodnarLBE1421
        shared.independentOutputs = false
        let plan = shared.plan(for: [.rspduo, .hackrfOne, .tinySAUltraPlusZS407])
        XCTAssertEqual(plan.assignments.count, 1)
        XCTAssertEqual(plan.problems.count, 2, "\(plan.problems)")

        var third = ReceiverProfile.hackrfOne
        third.id = "second-hackrf"
        let crowded = GPSDODevice.leoBodnarLBE1421.plan(for: [.rspduo, .hackrfOne, third])
        XCTAssertEqual(crowded.assignments.count, 2)
        XCTAssertEqual(crowded.problems.count, 1)
    }

    func testLBEReferenceUsesTheDeviceRatings() {
        let lbe = GPSDODevice.leoBodnarLBE1421
        let reference = lbe.reference(frequencyHz: 24e6, lockStatus: .locked)
        XCTAssertEqual(reference.clockFrequencyHz, 24e6)
        XCTAssertEqual(reference.standardUncertaintyPPM(), 1e-5 / 3.0.squareRoot(), accuracy: 1e-15)
        XCTAssertTrue(reference.label.contains("24 MHz"))
        let notLocked = lbe.reference(frequencyHz: 24e6)
        XCTAssertEqual(notLocked.standardUncertaintyPPM(), 2 / 3.0.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(GPSDODevice.builtIn(id: "leo-bodnar-lbe-1421"), lbe)
    }

    func testNewFieldsRoundTripAndOldProfilesLoad() throws {
        for profile in [ReceiverProfile.hackrfOne, .tinySAUltraPlusZS407, .rspduo] {
            let decoded = try JSONDecoder().decode(ReceiverProfile.self, from: JSONEncoder().encode(profile))
            XCTAssertEqual(decoded, profile, profile.id)
        }
        let data = try JSONEncoder().encode(ReceiverProfile.rspduo)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["dataProducts"] = nil
        object["sweepCapability"] = nil
        object["externalClockInput"] = nil
        let old = try JSONDecoder().decode(ReceiverProfile.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(old.providesIQ)
        XCTAssertFalse(old.providesSweeps)
        let device = try JSONDecoder().decode(GPSDODevice.self, from: JSONEncoder().encode(GPSDODevice.leoBodnarLBE1421))
        XCTAssertEqual(device, .leoBodnarLBE1421)
    }
}
