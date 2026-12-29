// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTProfiles
import XCTest

/// The two-port math and the Touchstone reader against scikit-rf's
/// answers (NetworkOracleFixtures.swift, from Tools/network_oracle.py).
final class NetworkMathTests: XCTestCase {
    private func assertClose(_ a: Complex, _ b: Complex, _ tolerance: Double = 1e-9, _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan((a - b).magnitude, tolerance, "\(what): \(a) vs \(b)", file: file, line: line)
    }

    private func assertClose(_ a: TwoPortS, _ b: TwoPortS, _ tolerance: Double = 1e-9, _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        assertClose(a.s11, b.s11, tolerance, "\(what) S11", file: file, line: line)
        assertClose(a.s21, b.s21, tolerance, "\(what) S21", file: file, line: line)
        assertClose(a.s12, b.s12, tolerance, "\(what) S12", file: file, line: line)
        assertClose(a.s22, b.s22, tolerance, "\(what) S22", file: file, line: line)
    }

    private func twoPorts(_ text: String, _ name: String) throws -> [TwoPortS] {
        try XCTUnwrap(NetworkDataImport.touchstone(text, fileName: name).sParameters).map(\.s)
    }

    func testCascadeMatchesScikitRF() throws {
        let att = try twoPorts(NetworkOracle.attenuator, "att.s2p")
        let lna = try twoPorts(NetworkOracle.amplifier, "lna.s2p")
        let cable = try twoPorts(NetworkOracle.cable, "cable.s2p")
        for i in 0..<NetworkOracle.frequenciesHz.count {
            let chain = try XCTUnwrap(att[i].cascaded(with: lna[i])?.cascaded(with: cable[i]))
            // The DB-format cable file keeps about 15 significant digits.
            assertClose(chain, NetworkOracle.chain[i], 1e-9, "chain at point \(i)")
        }
    }

    func testInputReflectionWithReceiverLoad() throws {
        let att = try twoPorts(NetworkOracle.attenuator, "att.s2p")
        let lna = try twoPorts(NetworkOracle.amplifier, "lna.s2p")
        let cable = try twoPorts(NetworkOracle.cable, "cable.s2p")
        let rx = try NetworkDataImport.onePort(NetworkOracle.receiverInput, fileName: "rx.s1p")
        for (i, f) in NetworkOracle.frequenciesHz.enumerated() {
            let chain = try XCTUnwrap(att[i].cascaded(with: lna[i])?.cascaded(with: cable[i]))
            let load = try XCTUnwrap(rx.gamma(atHz: f))
            assertClose(chain.inputReflection(load: load), NetworkOracle.chainInput[i], 1e-9, "input at \(f)")
        }
    }

    func testInverseUndoesTheNetwork() throws {
        let att = try twoPorts(NetworkOracle.attenuator, "att.s2p")
        for (i, part) in att.enumerated() {
            let inverse = try XCTUnwrap(part.inverse)
            assertClose(inverse, NetworkOracle.attenuatorInverse[i], 1e-9, "inverse at point \(i)")
            assertClose(try XCTUnwrap(part.cascaded(with: inverse)), .thru, 1e-9, "part then inverse")
        }
    }

    func testDeembeddingTheFeedline() throws {
        let cable = ChainComponent(id: "c", name: "Feedline", kind: .cable,
                                   measured: try NetworkDataImport.touchstone(NetworkOracle.cable, fileName: "cable.s2p"))
        let measured = try NetworkDataImport.onePort(NetworkOracle.antennaThroughCable, fileName: "through.s1p")
        let feed = try measured.deembedded(through: cable)
        XCTAssertEqual(feed.deembeddedThrough, "Feedline")
        XCTAssertEqual(feed.points.count, NetworkOracle.frequenciesHz.count)
        for (i, point) in feed.points.enumerated() {
            assertClose(point.gamma, NetworkOracle.antennaGamma[i], 1e-9, "antenna at \(point.frequencyHz)")
        }
        // Embedding goes back to the sweep made through the cable.
        let back = feed.embedded(through: cable)
        for (a, b) in zip(back.points, measured.points) { assertClose(a.gamma, b.gamma, 1e-9, "embedded") }
        XCTAssertNil(back.deembeddedThrough)
    }

    func testDeembeddingNeedsPhase() throws {
        var cable = ChainComponent(id: "c", name: "RG-58", kind: .cable,
                                   cable: CableSpec(lengthMeters: 10, lossDBPer100m: [FrequencyPoint(frequencyHz: 10e6, value: 4.6)]))
        XCTAssertFalse(cable.canDeembed)
        let measured = try NetworkDataImport.onePort(NetworkOracle.antenna, fileName: "a.s1p")
        XCTAssertThrowsError(try measured.deembedded(through: cable)) {
            XCTAssertEqual($0 as? PortMatch.DeembeddingError, .noOverlap("RG-58"))
        }
        // With a velocity factor, a matched lossy line: |G| grows by the
        // round-trip loss and the phase turns back by twice the line.
        cable.cable?.velocityFactor = 0.66
        XCTAssertTrue(cable.canDeembed)
        let feed = try measured.deembedded(through: cable)
        let f = feed.points[0].frequencyHz
        let line = try XCTUnwrap(cable.knownTwoPort(atHz: f))
        let expected = measured.points[0].gamma / (line.s21 * line.s21)
        assertClose(feed.points[0].gamma, expected, 1e-12, "matched line")
    }

    func testZParametersInTouchstoneOne() throws {
        let points = try twoPorts(NetworkOracle.zParameters, "z.s2p")
        for (i, s) in points.enumerated() { assertClose(s, NetworkOracle.zAt50[i], 1e-9, "Z at point \(i)") }
    }

    func testYParametersWithPerPortReferencesInTouchstoneTwo() throws {
        let points = try twoPorts(NetworkOracle.yParameters, "y.ts")
        for (i, s) in points.enumerated() { assertClose(s, NetworkOracle.yAt50[i], 1e-9, "Y at point \(i)") }
    }

    func testFourPortNeedsAPortChoice() throws {
        XCTAssertEqual(try NetworkDataImport.portCount(NetworkOracle.fourPort, fileName: "split.s4p"), 4)
        XCTAssertThrowsError(try NetworkDataImport.load(NetworkOracle.fourPort, fileName: "split.s4p")) {
            XCTAssertEqual($0 as? NetworkDataImport.ImportError, .needsPortChoice(4))
        }
        let response = try NetworkDataImport.load(NetworkOracle.fourPort, fileName: "split.s4p", ports: (1, 3))
        XCTAssertEqual(response.ports, [1, 3])
        let points = try XCTUnwrap(response.sParameters)
        for (i, p) in points.enumerated() { assertClose(p.s, NetworkOracle.fourPortPair[i], 1e-12, "pair at point \(i)") }
        XCTAssertThrowsError(try NetworkDataImport.load(NetworkOracle.fourPort, fileName: "split.s4p", ports: (2, 2)))
    }

    func testNoiseBlockIsReadNotRefused() throws {
        let response = try NetworkDataImport.touchstone(NetworkOracle.amplifier, fileName: "lna.s2p")
        let noise = try XCTUnwrap(response.noiseParameters)
        XCTAssertEqual(noise.count, 5)
        XCTAssertEqual(response.sParameters?.count, 5)
        for (i, n) in noise.enumerated() {
            XCTAssertEqual(n.minimumNoiseFigureDB, NetworkOracle.noiseMinimumDB[i], accuracy: 1e-9)
            assertClose(n.optimumSource, NetworkOracle.noiseOptimum[i], 1e-12, "Gopt")
            XCTAssertEqual(n.noiseResistanceOhms, NetworkOracle.noiseResistanceOhms[i], accuracy: 1e-9)
            XCTAssertEqual(n.noiseFigureDB(), NetworkOracle.noiseFigure50DB[i], accuracy: 1e-9)
            // The chain's Friis cascade uses the 50-ohm noise figure.
            XCTAssertEqual(response.noiseFigureDB(atHz: n.frequencyHz) ?? 0, NetworkOracle.noiseFigure50DB[i], accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(n.noiseFigureDB(), n.minimumNoiseFigureDB)
            XCTAssertEqual(n.noiseFigureDB(source: n.optimumSource), n.minimumNoiseFigureDB, accuracy: 1e-9)
        }
    }

    func testLargestPowerGain() throws {
        let lna = try twoPorts(NetworkOracle.amplifier, "lna.s2p")
        for (i, s) in lna.enumerated() {
            XCTAssertEqual(s.largestPowerGain, NetworkOracle.amplifierLargestPowerGain[i], accuracy: 1e-9 * NetworkOracle.amplifierLargestPowerGain[i])
        }
    }

    func testInterpolationFollowsPhase() {
        // A line turning 120 degrees between points: magnitude and phase
        // interpolate, so the midpoint keeps the full magnitude.
        let a = TwoPortPoint(frequencyHz: 1e6, s: .matched(gainDB: 0, phaseDegrees: 170))
        let b = TwoPortPoint(frequencyHz: 2e6, s: .matched(gainDB: 0, phaseDegrees: -70))
        let mid = [a, b].interpolated(atHz: 1.5e6)
        XCTAssertEqual(mid?.s21.magnitude ?? 0, 1, accuracy: 1e-12)
        XCTAssertEqual(mid?.s21.phaseDegrees ?? 0, -130, accuracy: 1e-9)
        XCTAssertNil([a, b].interpolated(atHz: 3e6))
    }

    func testWarningsForBadFiles() throws {
        let att = try NetworkDataImport.touchstone(NetworkOracle.attenuator, fileName: "att.s2p")
        XCTAssertTrue(att.warnings(for: .attenuator).isEmpty, "\(att.warnings(for: .attenuator))")
        let lna = try NetworkDataImport.touchstone(NetworkOracle.amplifier, fileName: "lna.s2p")
        // An amplifier saved as a cable: gain and S21 != S12.
        XCTAssertEqual(lna.warnings(for: .cable).count, 2)
        XCTAssertTrue(lna.warnings(for: .preamp).isEmpty)
        var reversed = lna
        reversed.sParameters = lna.sParameters?.map { TwoPortPoint(frequencyHz: $0.frequencyHz, s: $0.s.flipped) }
        XCTAssertEqual(reversed.warnings(for: .preamp).count, 1)
    }

    func testOnePortWithOtherReference() throws {
        // A 75-ohm sweep of a 75-ohm load is a 50-ohm sweep of 75 ohms.
        let match = try NetworkDataImport.onePort("# MHZ S RI R 75\n1 0 0\n2 0 0\n", fileName: "l.s1p")
        XCTAssertEqual(match.referenceOhms, 50)
        XCTAssertEqual(match.impedance(atHz: 1.5e6)?.re ?? 0, 75, accuracy: 1e-9)
    }

    func testTwoPortFileRefusedAsOnePort() {
        XCTAssertThrowsError(try NetworkDataImport.onePort(NetworkOracle.attenuator, fileName: "x.s1p")) {
            XCTAssertEqual($0 as? NetworkDataImport.ImportError, .notOnePort(2))
        }
    }

    // MARK: The chain

    private let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 30e6, inputName: "Tuner 1 50 ohm")

    private func measuredChain() throws -> SignalChain {
        func part(_ id: String, _ kind: ChainComponent.Kind, _ text: String) throws -> ChainStage {
            ChainStage(component: ChainComponent(id: id, name: id, kind: kind,
                                                 measured: try NetworkDataImport.touchstone(text, fileName: "\(id).s2p")))
        }
        var chain = SignalChain(id: "c", name: "Measured", stages: [
            try part("att", .attenuator, NetworkOracle.attenuator),
            try part("lna", .preamp, NetworkOracle.amplifier),
            try part("cable", .cable, NetworkOracle.cable),
        ])
        chain.receiverMatch = try NetworkDataImport.onePort(NetworkOracle.receiverInput, fileName: "rx.s1p")
        return chain
    }

    func testChainCascadeCountsReflectionsBetweenParts() throws {
        let chain = try measuredChain()
        // The RSPduo's broadcast notches are off at 30 MHz with default settings.
        let path = ChainAnalysis(chain: chain, receiver: .rspduo, settings: settings)
        for (i, f) in NetworkOracle.frequenciesHz.enumerated() {
            let internalGain = path.receiver.activeFilters(for: settings).reduce(0) { $0 + $1.asComponent.gainDB(atHz: f) }
            let s = NetworkOracle.chain[i]
            let gl = try XCTUnwrap(chain.receiverMatch?.gamma(atHz: f))
            let expected = 10 * log10(s.s21.magnitudeSquared / (Complex.one - s.s22 * gl).magnitudeSquared) + internalGain
            XCTAssertEqual(path.gainDB(atHz: f), expected, accuracy: 1e-8)
            XCTAssertEqual(path.levelCorrectionDB(atHz: f), -expected, accuracy: 1e-8)
            assertClose(try XCTUnwrap(path.computedInputReflection(atHz: f)), NetworkOracle.chainInput[i], 1e-9, "computed input")
            // The parts' gains added differ from the cascade by the mismatch between them.
            XCTAssertEqual(path.interstageMismatchDB(atHz: f), expected - chain.gainDB(atHz: f) - internalGain, accuracy: 1e-8)
            XCTAssertGreaterThan(abs(path.interstageMismatchDB(atHz: f)), 0.01)
        }
    }

    func testMatchedChainStillAddsGains() {
        let pad = ChainComponent(id: "p", name: "Pad", kind: .attenuator, datasheet: DatasheetResponse(passbandGainDB: -6))
        let amp = ChainComponent(id: "a", name: "Amp", kind: .preamp, datasheet: DatasheetResponse(passbandGainDB: 20))
        let chain = SignalChain(id: "c", name: "Datasheet", stages: [ChainStage(component: pad), ChainStage(component: amp)])
        XCTAssertFalse(chain.hasNetworkData)
        let path = ChainAnalysis(chain: chain, receiver: .rspduo, settings: settings)
        XCTAssertEqual(path.interstageMismatchDB(atHz: 30e6), 0, accuracy: 1e-12)
        XCTAssertNil(path.computedInputReflection(atHz: 30e6))
        // The cascade of matched parts gives the same number.
        XCTAssertEqual(chain.network(atHz: 30e6).s21.decibels, 14, accuracy: 1e-9)
    }

    func testAntennaMismatchUsesTheComputedInputMatch() throws {
        var antenna = AntennaProfile(id: "loop", name: "Loop", type: .loop, usableRange: FrequencyRange(lowerHz: 1e6, upperHz: 60e6))
        antenna.match = try NetworkDataImport.onePort(NetworkOracle.antenna, fileName: "ant.s1p")
        let chain = try measuredChain()
        let path = ChainAnalysis(chain: chain, receiver: .rspduo, settings: settings, antenna: antenna)
        for (i, f) in NetworkOracle.frequenciesHz.enumerated() {
            let ga = NetworkOracle.antennaGamma[i]
            let gin = NetworkOracle.chainInput[i]
            let expected = -10 * log10((1 - ga.magnitudeSquared) / (Complex.one - ga * gin).magnitudeSquared)
            XCTAssertEqual(path.mismatchLossDB(atHz: f) ?? .nan, expected, accuracy: 1e-8)
        }
        // A measured chain input match wins over the computed one.
        var measured = chain
        measured.inputMatch = PortMatch(points: NetworkOracle.frequenciesHz.map { ReflectionPoint(frequencyHz: $0, real: 0, imaginary: 0) })
        let withMeasured = ChainAnalysis(chain: measured, receiver: .rspduo, settings: settings, antenna: antenna)
        XCTAssertEqual(withMeasured.mismatchLossDB(atHz: 10e6) ?? .nan,
                       -10 * log10(1 - NetworkOracle.antennaGamma[0].magnitudeSquared), accuracy: 1e-9)
    }

    func testMismatchCanPartlyCancel() {
        // An antenna and chain input that are complex conjugates: more
        // reaches the receiver than from a 50-ohm source, and the full
        // power transfer formula would give 0 dB; relative to the chain's
        // 50-ohm gain it is a gain of 10 log(1 / (1 - |G|^2)).
        let g = Complex(re: 0.3, im: 0.4)
        let loss = AntennaMismatch.lossDB(antenna: g, chainInput: g.conjugate)
        XCTAssertEqual(loss, 10 * log10(1 - g.magnitudeSquared), accuracy: 1e-12)
        XCTAssertLessThan(loss, 0)
        // With a 50-ohm chain it is the familiar 1 - |G|^2.
        XCTAssertEqual(AntennaMismatch.lossDB(antenna: g, chainInput: nil), -10 * log10(0.75), accuracy: 1e-12)
    }
}
