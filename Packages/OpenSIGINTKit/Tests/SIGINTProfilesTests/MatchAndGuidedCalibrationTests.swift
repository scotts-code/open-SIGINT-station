// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTProfiles
import XCTest

final class OnePortTouchstoneTests: XCTestCase {
    /// The layout NanoVNA-Saver writes: an upper-case option line, Hz, RI.
    func testNanoVNASaverOnePortFile() throws {
        let text = """
        ! Vector Network Analyzer VNA R2
        ! Tucson Amateur Packet Radio
        # HZ S RI R 50
        7000000 0.0 0.0
        7100000 0.3333333333 0.0
        7200000 0.0 0.5
        """
        let match = try NetworkDataImport.onePort(text, fileName: "/Users/example/loop.s1p")
        XCTAssertEqual(match.fileName, "loop.s1p", "keeps the name only, never the path")
        XCTAssertEqual(match.points.count, 3)
        XCTAssertEqual(match.returnLossDB(atHz: 7.1e6) ?? 0, 20 * log10(3), accuracy: 1e-6)
        XCTAssertEqual(match.vswr(atHz: 7.1e6) ?? 0, 2, accuracy: 1e-6)
        let z = try XCTUnwrap(match.impedance(atHz: 7.1e6))
        XCTAssertEqual(z.re, 100, accuracy: 1e-6) // Gamma 1/3 -> 100 ohms
        XCTAssertEqual(z.im, 0, accuracy: 1e-6)
        let inductive = try XCTUnwrap(match.impedance(atHz: 7.2e6))
        XCTAssertEqual(inductive.re, 30, accuracy: 1e-6) // Gamma j0.5 -> 30 + j40
        XCTAssertEqual(inductive.im, 40, accuracy: 1e-6)
        XCTAssertEqual(match.mismatchLossDB(atHz: 7e6) ?? 1, 0, accuracy: 1e-12)
        XCTAssertEqual(match.mismatchLossDB(atHz: 7.2e6) ?? 0, -10 * log10(0.75), accuracy: 1e-9)
        XCTAssertNil(match.gamma(atHz: 8e6), "a match is never extrapolated")
        XCTAssertEqual(match.bestMatch?.frequencyHz, 7e6)
    }

    func testMagnitudeAngleAndDecibelFormats() throws {
        let ma = try NetworkDataImport.onePort("# MHz S MA R 50\n10 0.5 90\n")
        XCTAssertEqual(ma.points[0].imaginary, 0.5, accuracy: 1e-12)
        XCTAssertEqual(ma.points[0].frequencyHz, 10e6)
        let db = try NetworkDataImport.onePort("# kHz S DB R 50\n1000 -6.0206 180\n")
        XCTAssertEqual(db.points[0].real, -0.5, accuracy: 1e-4)
    }

    func testWrongPortCountsSayWhatToDo() {
        XCTAssertThrowsError(try NetworkDataImport.onePort("# MHz S MA\n1 1 0 1 0 1 0 1 0")) {
            XCTAssertEqual($0 as? NetworkDataImport.ImportError, .notOnePort(2))
        }
        XCTAssertThrowsError(try NetworkDataImport.load("# MHz S MA\n1 1 0", fileName: "x.s1p")) {
            XCTAssertTrue(($0 as? LocalizedError)?.errorDescription?.contains("Antenna") == true)
        }
    }

    func testMismatchWithAMeasuredLoad() {
        // Conjugate match: a source of Gamma g into a load of Gamma g* loses nothing.
        let g = Complex(re: 0.3, im: 0.4)
        let conjugate = Complex(re: 0.3, im: -0.4)
        XCTAssertEqual(PortMatch.mismatchLossDB(source: g, load: conjugate), 0, accuracy: 1e-9)
        // Same reflection both sides makes it worse than either alone.
        XCTAssertGreaterThan(PortMatch.mismatchLossDB(source: g, load: g), PortMatch.mismatchLossDB(source: g, load: nil))
        // A total reflection is capped, not infinite.
        XCTAssertEqual(PortMatch.mismatchLossDB(source: Complex(re: 1, im: 0), load: nil), 60)
    }

    func testTwoPortKeepsPhaseForGroupDelay() throws {
        // A 10 ns line: phase falls 3.6 degrees per MHz.
        var lines = ["# MHz S DB R 50"]
        for mhz in stride(from: 1.0, through: 101.0, by: 2.0) {
            var phase = -3.6 * mhz
            phase = phase.truncatingRemainder(dividingBy: 360)
            if phase < -180 { phase += 360 }
            lines.append(String(format: "%g -30 0 -0.5 %.6f -0.5 %.6f -30 0", mhz, phase, phase))
        }
        let response = try NetworkDataImport.touchstone(lines.joined(separator: "\n"))
        XCTAssertEqual(response.gainPhaseDegrees?.count, 51)
        XCTAssertEqual(response.groupDelaySeconds(atHz: 50e6) ?? 0, 10e-9, accuracy: 1e-12)
        XCTAssertEqual(response.meanGroupDelaySeconds ?? 0, 10e-9, accuracy: 1e-12)
        XCTAssertEqual(response.gainDB(atHz: 50e6) ?? 0, -0.5, accuracy: 1e-9)
    }
}

final class MismatchInTheChainTests: XCTestCase {
    func testAntennaLevelsAddTheMismatchLoss() throws {
        let match = PortMatch(points: [ReflectionPoint(frequencyHz: 1e6, real: 0, imaginary: 0.5),
                                       ReflectionPoint(frequencyHz: 30e6, real: 0, imaginary: 0.5)])
        let antenna = AntennaProfile(id: "loop", name: "Loop", type: .loop, usableRange: FrequencyRange(lowerHz: 1e6, upperHz: 30e6))
        var matched = antenna
        matched.match = match
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 50 ohm", gain: .fixed(dB: 40))
        let conditions = try XCTUnwrap(CalibrationConditions(receiverID: "rspduo", chainID: nil, settings: settings))
        let calibration = LevelCalibration(conditions: conditions, tier: .signalGenerator,
                                           fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -20)], uncertaintyDB: 1)
        let plain = AccuracyModel(receiver: .rspduo, settings: settings, antenna: antenna, levelCalibration: calibration)
        let withMatch = AccuracyModel(receiver: .rspduo, settings: settings, antenna: matched, levelCalibration: calibration)
        let loss = -10 * log10(0.75)
        XCTAssertEqual(withMatch.dBm(fromDBFS: -50, atHz: 10e6, at: .receiverInput) ?? 0, -70, accuracy: 1e-9)
        XCTAssertEqual((withMatch.antennaDBm(fromDBFS: -50, atHz: 10e6) ?? 0) - (plain.antennaDBm(fromDBFS: -50, atHz: 10e6) ?? 0),
                       loss, accuracy: 1e-9)
        guard case .measurable(let u) = withMatch.antennaLevel(snrDB: 40, samples: 1000, atHz: 10e6) else { return XCTFail() }
        XCTAssertTrue(u.contributions.contains { $0.name.contains("mismatch") })
    }
}

final class AntennaFactorTests: XCTestCase {
    func testCSVAndFieldStrength() throws {
        let points = try AntennaFactorImport.csv("MHz,AF dB/m\n10,20\n30,24\n")
        XCTAssertEqual(points.map(\.frequencyHz), [10e6, 30e6])
        var antenna = AntennaProfile(id: "a", name: "A", type: .dipole, usableRange: FrequencyRange(lowerHz: 1e6, upperHz: 60e6))
        antenna.antennaFactorDBPerMeter = points
        XCTAssertEqual(antenna.antennaFactor(atHz: 20e6) ?? 0, 22, accuracy: 1e-9)
        XCTAssertNil(antenna.antennaFactor(atHz: 50e6), "never extrapolated")
        XCTAssertEqual(AntennaFactorImport.dBuV(fromDBm: 0), 106.99, accuracy: 0.01)
        XCTAssertEqual(antenna.fieldStrengthDBuVPerMeter(fromDBm: -80, atHz: 10e6) ?? 0, -80 + 106.99 + 20, accuracy: 0.01)
        // A half-wave dipole (2.15 dBi) at 100 MHz: AF about 8 dB/m.
        XCTAssertEqual(AntennaFactorImport.fromGain(dBi: 2.15, atHz: 100e6), 8.06, accuracy: 0.01)
        XCTAssertThrowsError(try AntennaFactorImport.csv("MHz,AF\n"))
    }
}

final class GuidedCalibrationModelTests: XCTestCase {
    func testToneMeasurementIgnoresWhereTheToneFalls() throws {
        // A made-up lobe whose bins add to 2x the peak (ENBW 2 bins).
        let n = 1024
        var spectrum = [Float](repeating: -100, count: n)
        let lobe: [Double] = [0.1, 0.4, 1.0, 0.4, 0.1] // sums to 2.0
        let toneDBFS = -30.0
        for (k, share) in lobe.enumerated() {
            spectrum[600 + k - 2] = Float(10 * log10(pow(10, toneDBFS / 10) * share + pow(10, -10.0)))
        }
        let binHz = 2e6 / Double(n)
        let toneHz = 100e6 + Double(600 - n / 2) * binHz
        let result = try XCTUnwrap(ToneMeasurement.measure(powerDB: spectrum, centerHz: 100e6, sampleRate: 2e6, toneHz: toneHz + 500,
                                                           enbwBins: 2.0))
        XCTAssertEqual(result.powerDBFS, toneDBFS, accuracy: 0.05)
        XCTAssertEqual(result.noiseDBFSPerBin, -100, accuracy: 0.01)
        XCTAssertGreaterThan(result.snrDB, 50)
        XCTAssertEqual(result.peakHz, toneHz, accuracy: 1)
    }

    func testReadingsBecomeOneCalibrationPerLNAState() throws {
        let plan = GuidedLevelPlan(unitName: "Shack RSPduo", source: .tinySAUltraPlus, sourceDBm: -60,
                                   cableLossDB: [FrequencyPoint(frequencyHz: 1e6, value: 0.2), FrequencyPoint(frequencyHz: 1e9, value: 1.2)],
                                   frequenciesHz: [10e6, 100e6], lnaStates: [])
        let readings = [
            GuidedReading(frequencyHz: 10e6, lnaState: 0, readingDBFS: -20, snrDB: 60),
            GuidedReading(frequencyHz: 10e6, lnaState: 1, readingDBFS: -26, snrDB: 55),
            GuidedReading(frequencyHz: 100e6, lnaState: 0, readingDBFS: -21, snrDB: 60),
            GuidedReading(frequencyHz: 100e6, lnaState: 1, readingDBFS: -3, snrDB: 60, problem: "Too strong"),
        ]
        let base = CalibrationConditions(receiverID: "rspduo", chainID: "home", inputName: "Tuner 1 50 ohm", gainDB: 40,
                                         driverOptions: ["sdrplay.lnaState": 3, "sdrplay.rfNotch": 0])
        let calibrations = plan.calibrations(from: readings, base: base, lnaOption: "sdrplay.lnaState")
        XCTAssertEqual(calibrations.count, 2)
        let first = calibrations[0]
        XCTAssertEqual(first.conditions.driverOptions?["sdrplay.lnaState"], 0)
        XCTAssertEqual(first.conditions.driverOptions?["sdrplay.rfNotch"], 0)
        XCTAssertNil(first.conditions.chainID)
        XCTAssertEqual(first.unitName, "Shack RSPduo")
        XCTAssertEqual(first.referencePlane, .receiverInput)
        let loss10 = plan.cableLossDB(atHz: 10e6)
        XCTAssertEqual(first.fullScaleDBm(atHz: 10e6) ?? 0, -60 - loss10 + 20, accuracy: 1e-9)
        XCTAssertEqual(calibrations[1].fullScaleDBm.count, 1, "the overloaded reading is left out")
        // tinySA +/-2 dB read as uniform: 1.15 dB dominates the uncertainty.
        XCTAssertEqual(first.uncertaintyDB, (pow(2 / sqrt(3), 2) + 0.04 + 0.01).squareRoot(), accuracy: 1e-6)
        // Made at the receiver input with no chain: holds for any chain.
        var withChain = first.conditions
        withChain.chainID = "field"
        XCTAssertTrue(first.applies(to: withChain))
        var otherLNA = withChain
        otherLNA.driverOptions?["sdrplay.lnaState"] = 1
        XCTAssertFalse(first.applies(to: otherLNA))
    }

    func testReadingProblems() {
        XCTAssertNil(GuidedReading.problem(readingDBFS: -30, snrDB: 40))
        XCTAssertNotNil(GuidedReading.problem(readingDBFS: -2, snrDB: 60))
        XCTAssertNotNil(GuidedReading.problem(readingDBFS: -90, snrDB: 8))
    }

    func testSourceUncertaintyAboveTheRatedRange() {
        let tinySA = CalibrationSource.tinySAUltraPlus
        XCTAssertEqual(tinySA.standardUncertaintyDB(atHz: 1e9), 2 / sqrt(3), accuracy: 1e-9)
        XCTAssertEqual(tinySA.standardUncertaintyDB(atHz: 6e9), 3 / sqrt(3), accuracy: 1e-9)
    }

    func testRSPduoLNAStates() {
        XCTAssertEqual(RSPduoGainSteps.states(atHz: 7e6, hiZ: false).count, 7)
        XCTAssertEqual(RSPduoGainSteps.states(atHz: 7e6, hiZ: true).count, 5)
        XCTAssertEqual(RSPduoGainSteps.states(atHz: 145e6, hiZ: false).count, 10)
        XCTAssertEqual(RSPduoGainSteps.states(atHz: 1.5e9, hiZ: false).count, 9)
    }

    func testPassbandResponse() throws {
        var readings: [(offsetFraction: Double, dBFS: Double)] = []
        for offset in PassbandResponse.defaultOffsets {
            // Flat to 40 %, then 30 dB per 10 % of the band.
            let rolloff = abs(offset) > 0.4 ? (abs(offset) - 0.4) * 300 : 0
            readings.append((offset, -30 - rolloff))
        }
        let response = try XCTUnwrap(PassbandResponse.from(readings: readings, receiverID: "rspduo", inputName: nil,
                                                           sampleRate: 2e6, bandwidthKHz: 1536, unitName: "Shack", measuredAtHz: 100e6))
        XCTAssertEqual(response.correctionDB(offsetHz: 0) ?? 1, 0)
        XCTAssertEqual(response.correctionDB(offsetHz: 0.3 * 2e6) ?? 1, 0, accuracy: 1e-9)
        XCTAssertEqual(response.correctionDB(offsetHz: 0.43 * 2e6) ?? 0, 9, accuracy: 1e-9)
        XCTAssertEqual(response.correctionDB(offsetHz: -0.47 * 2e6) ?? 0, PassbandResponse.maximumCorrectionDB, "capped")
        XCTAssertNil(response.correctionDB(offsetHz: 0.6 * 2e6))
        XCTAssertEqual(response.usableFraction() ?? 0, 0.8, accuracy: 1e-9)
        XCTAssertTrue(response.matches(receiverID: "rspduo", inputName: nil, sampleRate: 2e6, bandwidthKHz: 1536))
        XCTAssertFalse(response.matches(receiverID: "rspduo", inputName: nil, sampleRate: 6e6, bandwidthKHz: 1536))
    }
}
