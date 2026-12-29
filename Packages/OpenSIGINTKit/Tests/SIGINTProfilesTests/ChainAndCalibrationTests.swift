// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTProfiles
import XCTest

final class SignalChainTests: XCTestCase {
    private let preamp = ChainComponent(
        id: "preamp", name: "Preamp", kind: .preamp,
        datasheet: DatasheetResponse(passbandGainDB: 20, noiseFigureDB: 2, passbands: [FrequencyRange(lowerHz: 1e6, upperHz: 30e6)])
    )

    func testDatasheetGainInPassbandStopbandAndOutside() {
        let filter = ComponentLibrary.mwBroadcastReject
        XCTAssertEqual(filter.gainDB(atHz: 7e6), -0.5, accuracy: 1e-9)
        XCTAssertEqual(filter.gainDB(atHz: 1e6), -40.5, accuracy: 1e-9)
        XCTAssertTrue(filter.blocks(1e6))
        XCTAssertFalse(filter.blocks(7e6))
        // Outside the preamp's passband the default 20 dB rejection applies.
        XCTAssertEqual(preamp.gainDB(atHz: 100e6), 0, accuracy: 1e-9)
        XCTAssertEqual(preamp.gainDB(atHz: 10e6), 20, accuracy: 1e-9)
    }

    func testPassiveNoiseFigureEqualsLoss() {
        XCTAssertEqual(ComponentLibrary.attenuator10dB.noiseFigureDB(atHz: 10e6), 10, accuracy: 1e-9)
    }

    func testCableLossScalesWithLength() {
        let cable = ComponentLibrary.lmr400(lengthMeters: 30.48) // 100 ft
        XCTAssertEqual(cable.gainDB(atHz: 150e6), -1.5, accuracy: 0.01)
        XCTAssertEqual(cable.rejectionDB(atHz: 150e6), 0)
    }

    func testChainCorrectionAndUncertainty() {
        let chain = SignalChain(id: "c", name: "Test", stages: [
            ChainStage(component: ComponentLibrary.attenuator10dB),
            ChainStage(component: preamp),
            ChainStage(component: ComponentLibrary.splitter2Way, bypassed: true),
        ])
        XCTAssertEqual(chain.gainDB(atHz: 10e6), 10, accuracy: 1e-9)
        XCTAssertEqual(chain.levelCorrectionDB(atHz: 10e6), -10, accuracy: 1e-9)
        // 0.3 dB (stated) and 1 dB (datasheet default), in quadrature.
        XCTAssertEqual(chain.levelUncertaintyDB(atHz: 10e6), (0.09 + 1.0).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(chain.tier(atHz: 10e6), .datasheet)
    }

    func testMeasuredResponseWinsInsideItsSpan() {
        var filter = ComponentLibrary.mwBroadcastReject
        filter.measured = MeasuredResponse(source: .csv, fileName: "/tmp/measurements/filter.csv",
                                           gainDB: [FrequencyPoint(frequencyHz: 0.5e6, value: -45), FrequencyPoint(frequencyHz: 2e6, value: -0.4)])
        XCTAssertEqual(filter.measured?.fileName, "filter.csv", "only the file name is kept, never a path")
        XCTAssertEqual(filter.tier(atHz: 1e6), .measured)
        XCTAssertEqual(filter.tier(atHz: 10e6), .datasheet)
        XCTAssertEqual(filter.gainDB(atHz: 2e6), -0.4, accuracy: 1e-9)
        XCTAssertEqual(filter.levelUncertaintyDB(atHz: 1e6), 0.3, accuracy: 1e-9)
    }

    func testFriisCascade() {
        // A 20 dB, 2 dB NF preamp ahead of a 15 dB NF receiver:
        // F = 1.585 + (31.62 - 1) / 100 = 1.891, NF = 2.77 dB.
        let nf = ChainAnalysis.friis([(2, 20), (15, 0)])
        XCTAssertEqual(nf, 10 * log10(1.5849 + (31.623 - 1) / 100), accuracy: 0.01)
        // Loss ahead of the receiver adds dB for dB.
        XCTAssertEqual(ChainAnalysis.friis([(6, -6), (10, 0)]), 16, accuracy: 0.01)
    }

    func testRSPduoNotchesFollowDriverOptionsAndInput() {
        let profile = ReceiverProfile.rspduo
        var settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 100e6, inputName: "Tuner 2 50 ohm")
        XCTAssertTrue(profile.activeFilters(for: settings).isEmpty)
        settings.driverOptions = ["sdrplay.rfNotch": 1, "sdrplay.amNotch": 1]
        let active = profile.activeFilters(for: settings)
        XCTAssertEqual(active.map(\.id), ["rspduo-broadcast-notch"], "the Hi-Z MW notch does not apply to a 50-ohm port")
        let path = ChainAnalysis(chain: nil, receiver: profile, settings: settings)
        XCTAssertEqual(path.gainDB(atHz: 98e6), -50, accuracy: 1e-9)
        XCTAssertEqual(path.gainDB(atHz: 80e6), -30, accuracy: 1e-9)
        XCTAssertEqual(path.gainDB(atHz: 146e6), -3, accuracy: 1e-9)
        XCTAssertEqual(path.gainDB(atHz: 1e6), -40, accuracy: 1e-9)
        XCTAssertEqual(path.gainDB(atHz: 10e6), 0, accuracy: 1e-9)
    }

    func testStopbandsForShading() {
        var settings = ReceiverSettings(sampleRate: 10e6, centerFrequencyHz: 100e6, inputName: "Tuner 1 50 ohm")
        settings.driverOptions = ["sdrplay.rfNotch": 1]
        let path = ChainAnalysis(chain: nil, receiver: .rspduo, settings: settings)
        let bands = path.stopbands(in: FrequencyRange(lowerHz: 60e6, upperHz: 140e6), points: 801)
        XCTAssertEqual(bands.count, 1)
        let band = try! XCTUnwrap(bands.first)
        XCTAssertEqual(band.range.lowerHz, 77e6, accuracy: 0.2e6)
        XCTAssertEqual(band.range.upperHz, 115e6, accuracy: 0.2e6)
        XCTAssertEqual(band.attenuationDB, 50, accuracy: 1e-9)
        XCTAssertEqual(band.components, ["MW and FM broadcast notch"])
        XCTAssertTrue(ChainAnalysis(chain: nil, receiver: .rspduo, settings: ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 1e8))
            .stopbands(in: FrequencyRange(lowerHz: 60e6, upperHz: 140e6)).isEmpty)
    }

    func testSystemNoiseFigureIncludesChain() throws {
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 12e6, inputName: "Tuner 1 50 ohm")
        let chain = SignalChain(id: "c", name: "Preamp", stages: [ChainStage(component: preamp)])
        let path = ChainAnalysis(chain: chain, receiver: .rspduo, settings: settings)
        let nf = try XCTUnwrap(path.systemNoiseFigureDB(atHz: 12e6))
        XCTAssertEqual(nf, ChainAnalysis.friis([(2, 20), (15, 0)]), accuracy: 1e-9)
    }
}

final class TouchstoneTests: XCTestCase {
    func testVersion1MagnitudeAngleWithWrappedLines() throws {
        let text = """
        ! A made-up low-pass filter
        # MHz S MA R 50
        1.0  0.1 0   0.9 -10
             0.9 -10 0.1 0
        10.0 0.5 0   0.5 -90  0.5 -90  0.5 0
        """
        let response = try NetworkDataImport.touchstone(text, fileName: "lpf.s2p")
        XCTAssertEqual(response.gainDB.count, 2)
        XCTAssertEqual(response.gainDB[0].frequencyHz, 1e6)
        XCTAssertEqual(response.gainDB[0].value, 20 * log10(0.9), accuracy: 1e-9)
        XCTAssertEqual(response.inputReturnDB?[0].value ?? 0, -20, accuracy: 1e-9)
        XCTAssertEqual(response.gainDB(atHz: 10e6) ?? 0, 20 * log10(0.5), accuracy: 1e-9)
    }

    func testDBAndRealImaginaryAndDefaults() throws {
        let db = try NetworkDataImport.touchstone("# Hz S DB R 50\n1e6 -20 0 -1 0 -1 0 -20 0\n")
        XCTAssertEqual(db.gainDB[0].value, -1, accuracy: 1e-12)
        // Data in another reference impedance is referred to 50 ohms.
        let other = try NetworkDataImport.touchstone("# Hz S DB R 75\n1e6 -20 0 -1 0 -1 0 -20 0\n")
        XCTAssertEqual(other.referenceOhms, 50)
        XCTAssertNotEqual(other.gainDB[0].value, -1, accuracy: 0.01)
        let ri = try NetworkDataImport.touchstone("# GHz S RI\n0.001 0 0 0.6 0.8 0 0 0 0\n")
        XCTAssertEqual(ri.gainDB[0].frequencyHz, 1e6, accuracy: 1e-6)
        XCTAssertEqual(ri.gainDB[0].value, 0, accuracy: 1e-9) // |0.6 + 0.8j| = 1
        // No option line: GHz, MA, 50 ohm.
        let bare = try NetworkDataImport.touchstone("0.1 0 0 0.5 0 0 0 0 0")
        XCTAssertEqual(bare.gainDB[0].frequencyHz, 100e6, accuracy: 1e-3)
    }

    func testVersion2KeywordsAndDataOrder() throws {
        let text = """
        [Version] 2.0
        # MHz S DB R 50
        [Number of Ports] 2
        [Two-Port Data Order] 12_21
        [Number of Frequencies] 1
        [Network Data]
        5 -30 0 -60 0 -2 0 -30 0
        [End]
        """
        let response = try NetworkDataImport.touchstone(text)
        XCTAssertEqual(response.gainDB[0].value, -2, "12_21 order puts S21 third")
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try NetworkDataImport.touchstone("# MHz H MA R 50\n1 1 0 1 0 1 0 1 0")) {
            XCTAssertEqual($0 as? NetworkDataImport.ImportError, .unsupportedParameter("H"))
        }
        XCTAssertThrowsError(try NetworkDataImport.load("# MHz S MA\n1 1 0", fileName: "x.s1p")) {
            XCTAssertEqual($0 as? NetworkDataImport.ImportError, .notTwoPort(1))
        }
        XCTAssertThrowsError(try NetworkDataImport.touchstone("# MHz S MA\n1 1 0 1"))
    }

    func testCSVWithHeaderUnits() throws {
        let text = "Frequency (MHz),Gain (dB),NF (dB)\n1,19.5,2.1\n30;18.0;2.4\n"
        let response = try NetworkDataImport.load(text, fileName: "preamp.csv")
        XCTAssertEqual(response.source, .csv)
        XCTAssertEqual(response.gainDB.map(\.frequencyHz), [1e6, 30e6])
        XCTAssertEqual(response.noiseFigureDB(atHz: 30e6) ?? 0, 2.4, accuracy: 1e-9)
    }
}

final class FrequencyReferenceTests: XCTestCase {
    func testRatedBoundIsUniform() {
        let tcxo = FrequencyReference.rspduoInternal
        XCTAssertEqual(tcxo.standardUncertaintyPPM(), 0.5 / 3.0.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(tcxo.offsetPPM, 0)
    }

    func testWWVCorrection() {
        let wwv = KnownReferenceSignal.standards.first { $0.name == "WWV 10 MHz" }!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let correction = PPMCorrection.measure(against: wwv, measuredFrequencyHz: 10_000_003, estimatorUncertaintyHz: 0.4, date: now)
        XCTAssertEqual(correction.offsetPPM, 0.3, accuracy: 1e-9)
        XCTAssertEqual(correction.measurementUncertaintyHz, 0.5, accuracy: 1e-9) // 0.4 and 0.3 in quadrature
        XCTAssertEqual(correction.correct(10_000_003), 10e6, accuracy: 1e-6)
        var reference = FrequencyReference.internalOscillator(ppm: 0.5, driftPPMPerDay: 0.01)
        reference.correction = correction
        XCTAssertEqual(reference.offsetPPM, 0.3, accuracy: 1e-12)
        XCTAssertEqual(reference.standardUncertaintyPPM(at: now), 0.05, accuracy: 1e-12)
        // After 30 days the drift (0.3 ppm bound) dominates.
        let later = now.addingTimeInterval(30 * 86_400)
        let expected = (0.05 * 0.05 + (0.3 / 3.0.squareRoot()) * (0.3 / 3.0.squareRoot())).squareRoot()
        XCTAssertEqual(reference.standardUncertaintyPPM(at: later), expected, accuracy: 1e-12)
        // Never worse than the rating.
        XCTAssertEqual(reference.standardUncertaintyPPM(at: now.addingTimeInterval(1_000 * 86_400)), 0.5 / 3.0.squareRoot(), accuracy: 1e-12)
    }

    func testGPSLockOverridesCorrection() {
        var gpsdo = FrequencyReference.rspduoGPSDO(lockStatus: .locked)
        XCTAssertEqual(gpsdo.clockFrequencyHz, 24e6)
        gpsdo.correction = PPMCorrection(signal: "WWV 10 MHz", knownFrequencyHz: 10e6, measuredFrequencyHz: 10_000_001, measurementUncertaintyHz: 0.3)
        XCTAssertEqual(gpsdo.offsetPPM, 0)
        XCTAssertEqual(gpsdo.standardUncertaintyPPM(), 1e-5 / 3.0.squareRoot(), accuracy: 1e-15)
        gpsdo.lockStatus = .holdover
        XCTAssertEqual(gpsdo.standardUncertaintyPPM(), 0.01 / 3.0.squareRoot(), accuracy: 1e-15)
    }

    func testReferenceFeedsAccuracyModelAndSeparation() {
        var receiver = ReceiverProfile.rspduo
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, fftSize: 1 << 20)
        let tcxo = AccuracyModel(receiver: receiver, settings: settings)
        receiver.frequencyReference = .rspduoGPSDO(lockStatus: .locked)
        let locked = AccuracyModel(receiver: receiver, settings: settings)
        guard case .measurable(let a) = tcxo.frequency(), case .measurable(let b) = locked.frequency() else {
            return XCTFail("frequency should be measurable")
        }
        XCTAssertGreaterThan(a.standard, 1, "0.29 ppm at 10 MHz is about 2.9 Hz")
        XCTAssertLessThan(b.standard, 1)
        XCTAssertTrue(b.contributions[0].name.contains("GPSDO"))
        XCTAssertEqual(tcxo.minimumFrequencySeparationHz(), 2 * 2.0.squareRoot() * 0.5 / 3.0.squareRoot() * 10, accuracy: 1e-9)
        XCTAssertLessThan(locked.minimumFrequencySeparationHz(), 1e-3)
    }

    func testSharedReferenceResolves() throws {
        let store = ProfileStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var owner = ReceiverProfile.rspduo
        owner.id = "owner"
        owner.frequencyReference = .gpsdo(lockStatus: .locked)
        try store.save(owner)
        var follower = ReceiverProfile.conservativeDefault(sampleRate: 2e6)
        follower.frequencyReference = .shared(with: "owner")
        XCTAssertEqual(store.resolvedReference(for: follower).label, "GPSDO")
        follower.frequencyReference = .shared(with: "missing")
        XCTAssertEqual(store.resolvedReference(for: follower).ratedAccuracyPPM, 50)
    }

    func testOldProfilesDecodeWithoutNewFields() throws {
        var json = try JSONValue(encoding: ReceiverProfile.conservativeDefault(sampleRate: 2e6))
        if case .object(var object) = json {
            object["switchableFilters"] = nil
            object["frequencyReference"] = nil
            json = .object(object)
        }
        let decoded = try json.decode(as: ReceiverProfile.self)
        XCTAssertNil(decoded.frequencyReference)
        XCTAssertEqual(decoded.effectiveFrequencyReference.ratedAccuracyPPM, 50)
    }
}

final class LevelCalibrationTests: XCTestCase {
    private let conditions = CalibrationConditions(receiverID: "sdrplay-rspduo", chainID: "home", inputName: "Tuner 1 50 ohm",
                                                   gainDB: 40, driverOptions: ["sdrplay.lnaState": 3])

    func testConditionsMatching() {
        var other = conditions
        other.gainDB = 40.02
        XCTAssertTrue(conditions.matches(other))
        other.gainDB = 41
        XCTAssertFalse(conditions.matches(other))
        other = conditions
        other.driverOptions = ["sdrplay.lnaState": 4]
        XCTAssertFalse(conditions.matches(other))
        XCTAssertNil(CalibrationConditions(receiverID: "r", chainID: nil,
                                           settings: ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 1e7, gain: .agc)))
    }

    func testThermalNoiseConstant() {
        XCTAssertEqual(LevelCalibration.thermalNoiseDBmPerHz, -173.98, accuracy: 0.01)
    }

    func testDatasheetTier() throws {
        // RSPduo datasheet NF at 12 MHz is 15 dB; a floor of -150 dBFS/Hz
        // gives full scale = -174 + 15 + 150 = -9 dBm.
        let cal = try XCTUnwrap(LevelCalibration.fromDatasheet(conditions: conditions, receiver: .rspduo,
                                                                floors: [FrequencyPoint(frequencyHz: 12e6, value: -150)]))
        XCTAssertEqual(cal.tier, .datasheet)
        XCTAssertEqual(cal.fullScaleDBm(atHz: 12e6) ?? 0, -173.98 + 15 + 150, accuracy: 0.01)
        XCTAssertEqual(cal.dBm(fromDBFS: -60, atHz: 12e6) ?? 0, -173.98 + 15 + 150 - 60, accuracy: 0.01)
    }

    func testSignalGeneratorTier() throws {
        let points = [
            SignalGeneratorPoint(frequencyHz: 10e6, generatorDBm: -50, cableLossDB: 0.5, readingDBFS: -40.6),
            SignalGeneratorPoint(frequencyHz: 10e6, generatorDBm: -50, cableLossDB: 0.5, readingDBFS: -40.4),
            SignalGeneratorPoint(frequencyHz: 20e6, generatorDBm: -50, cableLossDB: 0.7, readingDBFS: -41.3),
        ]
        let cal = try XCTUnwrap(LevelCalibration.fromSignalGenerator(conditions: conditions, points: points))
        XCTAssertEqual(cal.fullScaleDBm(atHz: 10e6) ?? 0, -10.0, accuracy: 1e-9)
        XCTAssertEqual(cal.fullScaleDBm(atHz: 20e6) ?? 0, -9.4, accuracy: 1e-9)
        XCTAssertEqual(cal.fullScaleDBm(atHz: 15e6) ?? 0, -9.7, accuracy: 1e-9)
        let perPoint = (0.36 + 0.01 + 0.01).squareRoot()
        let scatter = (0.02).squareRoot() // two readings 0.2 dB apart
        XCTAssertEqual(cal.uncertaintyDB, (perPoint * perPoint + scatter * scatter).squareRoot(), accuracy: 1e-9)
    }

    func testNoiseSourceYFactor() throws {
        // ENR 15 dB, receiver NF 5 dB: Y = (ENR + F) / F = (31.62 + 3.162) / 3.162 = 11.0, 10.41 dB.
        let f = pow(10, 0.5)
        let enr = pow(10, 1.5)
        let yDB = 10 * log10((enr + f) / f)
        let point = NoiseSourcePoint(frequencyHz: 100e6, enrDB: 15, onDBFSPerHz: -140 + yDB, offDBFSPerHz: -140)
        XCTAssertEqual(point.noiseFigureDB ?? 0, 5, accuracy: 1e-9)
        let cal = try XCTUnwrap(LevelCalibration.fromNoiseSource(conditions: conditions, points: [point]))
        XCTAssertEqual(cal.fullScaleDBm(atHz: 100e6) ?? 0, -173.98 + 5 + 140, accuracy: 0.01)
        XCTAssertEqual(cal.noiseFigureDB?.first?.value ?? 0, 5, accuracy: 1e-9)
        XCTAssertNil(NoiseSourcePoint(frequencyHz: 1e8, enrDB: 15, onDBFSPerHz: -140, offDBFSPerHz: -140).noiseFigureDB)
    }

    func testAntennaLevelUsesCalibrationAndChain() throws {
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 50 ohm", gain: .fixed(dB: 40))
        let chain = SignalChain(id: "home", name: "Home", stages: [ChainStage(component: ComponentLibrary.attenuator10dB)])
        let cal = LevelCalibration(conditions: conditions, tier: .signalGenerator, fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -10)],
                                   uncertaintyDB: 0.7)
        let model = AccuracyModel(receiver: .rspduo, settings: settings, chain: chain, levelCalibration: cal)
        // -30 dBFS is -40 dBm at the receiver, -30 dBm at the antenna (10 dB pad).
        XCTAssertEqual(model.antennaDBm(fromDBFS: -30, atHz: 10e6) ?? 0, -30, accuracy: 1e-9)
        XCTAssertEqual(model.dBm(fromDBFS: -30, atHz: 10e6, at: .receiverInput) ?? 0, -40, accuracy: 1e-9)
        // A calibration made through the chain, at the antenna, gives the receiver input by putting the pad back.
        var throughChain = cal
        throughChain.referencePlane = .antennaTerminals
        let atAntenna = AccuracyModel(receiver: .rspduo, settings: settings, chain: chain, levelCalibration: throughChain)
        XCTAssertEqual(atAntenna.dBm(fromDBFS: -30, atHz: 10e6, at: .antennaTerminals) ?? 0, -40, accuracy: 1e-9)
        XCTAssertEqual(atAntenna.dBm(fromDBFS: -30, atHz: 10e6, at: .receiverInput) ?? 0, -50, accuracy: 1e-9)
        guard case .measurable(let u) = model.antennaLevel(snrDB: 30, samples: 10_000) else { return XCTFail() }
        XCTAssertEqual(u.contributions.count, 3)
        XCTAssertGreaterThan(u.standard, 0.7)
        XCTAssertLessThan(u.standard, 0.8)
        let uncalibrated = AccuracyModel(receiver: .rspduo, settings: settings)
        guard case .notMeasurable = uncalibrated.antennaLevel(snrDB: 30, samples: 10) else { return XCTFail() }
    }

    func testStoreKeepsBestTier() throws {
        let store = ProfileStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let rough = try XCTUnwrap(LevelCalibration.fromDatasheet(conditions: conditions, receiver: .rspduo,
                                                                  floors: [FrequencyPoint(frequencyHz: 12e6, value: -150)]))
        let better = LevelCalibration(conditions: conditions, tier: .signalGenerator,
                                      fullScaleDBm: [FrequencyPoint(frequencyHz: 12e6, value: -9)], uncertaintyDB: 0.7, date: Date())
        try store.save(rough)
        try store.save(better)
        try store.save(better) // same tier and conditions: replaced, not duplicated
        XCTAssertEqual(try store.levelCalibrations().count, 2)
        XCTAssertEqual(try store.bestLevelCalibration(for: conditions)?.tier, .signalGenerator)
        var elsewhere = conditions
        elsewhere.gainDB = 20
        XCTAssertNil(try store.bestLevelCalibration(for: elsewhere))
    }

    func testRadioNoiseCheck() {
        // P.372 city at 10 MHz: Fam = 76.8 - 27.7 = 49.1 dB, so -124.9 dBm/Hz.
        XCTAssertEqual(NoiseEnvironment.city.densityDBmPerHz(atHz: 10e6), 49.1 - 173.98, accuracy: 0.01)
        let rural = NoiseEnvironment.rural.densityDBmPerHz(atHz: 10e6)
        XCTAssertEqual(RadioNoiseCheck.check(frequencyHz: 10e6, measuredDBmPerHz: rural + 1, systemNoiseFigureDB: 15).verdict, .plausible)
        XCTAssertEqual(RadioNoiseCheck.check(frequencyHz: 10e6, measuredDBmPerHz: -175, systemNoiseFigureDB: 15).verdict, .tooLow)
        XCTAssertEqual(RadioNoiseCheck.check(frequencyHz: 10e6, measuredDBmPerHz: -100, systemNoiseFigureDB: 15).verdict, .tooHigh)
        // At 200 MHz galactic noise (52 - 23 log 200 = -0.9 dB) is below a
        // 5 dB receiver: the floor is the receiver's.
        XCTAssertEqual(RadioNoiseCheck.check(frequencyHz: 200e6, measuredDBmPerHz: -169.5, systemNoiseFigureDB: 5).verdict, .receiverLimited)
        XCTAssertEqual(RadioNoiseCheck.check(frequencyHz: 1e9, measuredDBmPerHz: -170, systemNoiseFigureDB: 5).verdict, .outOfRange)
    }
}

final class CalibrationMetadataTests: XCTestCase {
    func testChainReferenceAndCalibrationInSigMF() throws {
        var preamp = ComponentLibrary.hfPreamp
        preamp.serialNumber = "SN-PRIVATE"
        let chain = SignalChain(id: "home", name: "Home HF", stages: [ChainStage(component: preamp)])
        var settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 7e6, inputName: "Tuner 1 50 ohm")
        settings.driverOptions = ["sdrplay.rfNotch": 1]
        let cal = LevelCalibration(conditions: CalibrationConditions(receiverID: "sdrplay-rspduo"), tier: .noiseSource,
                                   fullScaleDBm: [FrequencyPoint(frequencyHz: 7e6, value: -10)], uncertaintyDB: 0.3)
        let fields = try ProfileMetadata.globalFields(receiver: .rspduo, settings: settings, antenna: nil, chain: chain,
                                                      levelCalibration: cal)
        let metadata = SigMFMetadata(global: fields)
        let read = ProfileMetadata.readCalibration(from: metadata)
        XCTAssertEqual(read.chain?.stages.count, 1)
        XCTAssertNil(read.chain?.stages.first?.component.serialNumber, "component serial numbers are stripped")
        XCTAssertEqual(read.reference?.label, "Internal 0.5 ppm TCXO")
        XCTAssertEqual(read.level?.tier, .noiseSource)
        guard case .string(let hw)? = fields["core:hw"] else { return XCTFail("core:hw missing") }
        XCTAssertTrue(hw.contains("chain HF preamp (template)"))
        XCTAssertTrue(hw.contains("MW and FM broadcast notch on"))
    }
}
