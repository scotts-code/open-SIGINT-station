// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIdentify
import SIGINTMeasure
import XCTest

final class LibraryTests: XCTestCase {
    func testBundledLibraryLoadsAndValidates() throws {
        let library = try SignatureLibrary.bundled()
        XCTAssertEqual(library.format, SignatureLibrary.formatName)
        XCTAssertGreaterThanOrEqual(library.signatures.count, 10)
        XCTAssertEqual(library.validate(), [])
        for s in library.signatures {
            XCTAssertFalse(s.sources.isEmpty, "\(s.id) has no source")
            XCTAssertFalse(s.constraintSets.isEmpty)
        }
    }

    func testRoundTripAndMerge() throws {
        let library = try SignatureLibrary.bundled()
        let again = try SignatureLibrary.load(from: library.encoded())
        XCTAssertEqual(again, library)

        var mine = SignatureLibrary(name: "mine", signatures: [
            Signature(id: "wwv-wwvh", name: "WWV (edited)", category: "time-signal", summary: "",
                      constraints: [ParameterConstraint(.centerFrequency, values: [10e6])]),
            Signature(id: "local-beacon", name: "Local beacon", category: "beacon", summary: "",
                      constraints: [ParameterConstraint(.centerFrequency, values: [7.0395e6], absoluteTolerance: 5)]),
        ])
        let merged = library.merging(mine)
        XCTAssertEqual(merged.signatures.count, library.signatures.count + 1)
        XCTAssertEqual(merged.signatures.first { $0.id == "wwv-wwvh" }?.name, "WWV (edited)")

        mine.signatures.append(mine.signatures[0])
        XCTAssertThrowsError(try SignatureLibrary.load(from: mine.encoded())) { error in
            guard case SignatureLibrary.LoadError.invalid = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsOtherFormatsAndNewerVersions() throws {
        var library = SignatureLibrary(name: "x", signatures: [])
        library.format = "something-else"
        XCTAssertThrowsError(try SignatureLibrary.load(from: library.encoded()))
        library.format = SignatureLibrary.formatName
        library.version = SignatureLibrary.currentVersion + 1
        XCTAssertThrowsError(try SignatureLibrary.load(from: library.encoded()))
    }

    func testMinimalJSONUsesDefaults() throws {
        let json = """
        {"format": "oss-signature-library", "version": 1, "name": "tiny", "summary": "",
         "signatures": [{"id": "a", "name": "A", "category": "test",
                         "constraints": [{"parameter": "centerFrequency", "ranges": [{"min": 1, "max": 2}]}]}]}
        """
        let library = try SignatureLibrary.load(from: Data(json.utf8))
        let c = library.signatures[0].constraints[0]
        XCTAssertTrue(c.required)
        XCTAssertEqual(c.intervals, [ValueRange(1, 2)])
        XCTAssertEqual(library.signatures[0].families, [])
    }
}

final class MatcherTests: XCTestCase {
    var identifier: Identifier!

    override func setUpWithError() throws {
        identifier = try Identifier.bundled()
    }

    /// A PLUTO II-like sweep measured precisely: only PLUTO II's 20 kHz
    /// mode fits; ROTHR, JORN and the pulsed Kontayner are ruled out.
    func testPreciseSweepIdentifiesOneRadar() {
        let r = Reports.swept(center: 12e6, span: 20.3e3, spanU: 300, repetition: 50.02, repetitionU: 0.05)
        let id = identifier.identify(r)
        XCTAssertEqual(id.status, .identified, id.label)
        XCTAssertEqual(id.candidates.first?.signatureID, "pluto-ii-oth")
        XCTAssertEqual(id.candidates.first?.variant, "20 kHz, 50 or 25 sweeps/s")
        let all = identifier.matcher.candidates(for: r)
        let rejected = Set(all.filter { $0.verdict == .rejected }.map(\.signatureID))
        XCTAssertTrue(rejected.contains("rothr-oth"))
        XCTAssertTrue(rejected.contains("jorn-oth"))
        XCTAssertTrue(rejected.contains("kontayner-29b6-oth"))
        // Every rejection names the parameter that ruled it out.
        for m in all where m.verdict == .rejected { XCTAssertFalse(m.conflicts.isEmpty, m.signatureID) }
        XCTAssertEqual(all.first { $0.signatureID == "jorn-oth" }?.conflicts.map(\.parameter), ["sweepSpan", "sweepRepetitionFrequency"])
        // Reasoning covers each constrained parameter.
        let params = Set(id.candidates[0].evidence.map(\.parameter))
        XCTAssertTrue(params.isSuperset(of: ["family", "centerFrequency", "sweepSpan", "sweepRepetitionFrequency"]))
    }

    /// The same sweep measured coarsely must not be called: the
    /// uncertainty is too large to separate the radars.
    func testCoarseMeasurementDoesNotClaimAnIdentity() {
        let r = Reports.swept(center: 12e6, span: 17e3, spanU: 6e3, repetition: 40, repetitionU: 10)
        let id = identifier.identify(r)
        XCTAssertNotEqual(id.status, .identified, id.label)
        XCTAssertTrue(id.candidates.allSatisfy { $0.verdict != .match }, id.candidates.map(\.signatureID).description)
        let pluto = identifier.matcher.evaluate(identifier.matcher.library.signatures.first { $0.id == "pluto-ii-oth" }!, against: r)
        XCTAssertTrue(pluto.evidence.contains { $0.parameter == "sweepSpan" && !$0.informative })
    }

    /// Nothing in the library sweeps 25 kHz at 30 Hz: unidentified, with
    /// the full report kept for the log.
    func testUnknownSweepIsUnidentifiedAndLogged() throws {
        let r = Reports.swept(id: 7, center: 12e6, span: 25e3, spanU: 200, repetition: 30, repetitionU: 0.05)
        let id = identifier.identify(r)
        XCTAssertEqual(id.status, .unidentified)
        XCTAssertEqual(id.label, "unidentified swept")
        XCTAssertEqual(id.report, r)

        var log = IdentificationLog()
        log.append(id, at: Date(timeIntervalSince1970: 1_000))
        log.append(identifier.identify(Reports.continuous(center: 10e6, centerU: 0.2)))
        XCTAssertEqual(log.unidentified.count, 1)
        let decoded = try JSONDecoder().decode(IdentificationLog.self, from: log.jsonData())
        XCTAssertEqual(decoded, log)
        XCTAssertEqual(decoded.unidentified.first?.identification.report.sweep?.span.value?.value, 25e3)
    }

    func testTimeStationOnExactCarrier() {
        let id = identifier.identify(Reports.continuous(center: 10e6 + 0.3, centerU: 0.2))
        XCTAssertEqual(id.status, .identified, id.label)
        XCTAssertEqual(id.candidates.first?.signatureID, "wwv-wwvh")
        // 40 Hz off with a 0.2 Hz uncertainty is not WWV (5 Hz allowed for
        // Doppler).
        let off = identifier.identify(Reports.continuous(center: 10e6 + 40, centerU: 0.2))
        XCTAssertFalse(off.candidates.contains { $0.signatureID == "wwv-wwvh" && $0.verdict == .match })
        // With a 30 Hz uncertainty the same reading is only possible.
        let coarse = identifier.identify(Reports.continuous(center: 10e6 + 40, centerU: 30))
        XCTAssertEqual(coarse.candidates.first { $0.signatureID == "wwv-wwvh" }?.verdict, .possible)
    }

    func testPulsedRadarsByPRFAndPulseWidth() {
        let kontayner = identifier.identify(Reports.pulsed(center: 9e6, prf: 40.001, prfU: 0.01, pulseWidth: 10e-3, pulseWidthU: 1e-4,
                                                            occupied: 14.2e3, occupiedU: 500))
        XCTAssertEqual(kontayner.candidates.first?.signatureID, "kontayner-29b6-oth", kontayner.label)
        XCTAssertEqual(kontayner.status, .identified, kontayner.label)

        let digisonde = identifier.identify(Reports.pulsed(center: 5.3e6, prf: 100, prfU: 0.01, pulseWidth: 535e-6, pulseWidthU: 3e-6))
        XCTAssertEqual(digisonde.status, .identified, digisonde.label)
        XCTAssertEqual(digisonde.candidates.first?.signatureID, "digisonde-dps")
    }

    /// An optional parameter that disagrees lowers the score but does not
    /// reject.
    func testOptionalParameterOnlyLowersScore() {
        let good = Reports.pulsed(center: 9e6, prf: 40, prfU: 0.01, pulseWidth: 10e-3, pulseWidthU: 1e-4, occupied: 14e3, occupiedU: 300)
        let splatter = Reports.pulsed(center: 9e6, prf: 40, prfU: 0.01, pulseWidth: 10e-3, pulseWidthU: 1e-4, occupied: 45e3, occupiedU: 300)
        let s = identifier.matcher.library.signatures.first { $0.id == "kontayner-29b6-oth" }!
        let a = identifier.matcher.evaluate(s, against: good)
        let b = identifier.matcher.evaluate(s, against: splatter)
        XCTAssertNotEqual(b.verdict, .rejected)
        XCTAssertLessThan(b.score, a.score)
    }

    /// Limits only rule out: "at most 20 Hz" excludes 30-70 Hz, "at most
    /// 100 Hz" is consistent with it but confirms nothing.
    func testBoundsOnlyRuleOut() {
        let c = ParameterConstraint(.occupiedBandwidth, ranges: [ValueRange(30, 70)])
        let m = identifier.matcher
        XCTAssertEqual(m.compare(Reports.hz(20, 1, bound: .atMost), with: c).outcome, .inconsistent)
        let atMost100 = m.compare(Reports.hz(100, 1, bound: .atMost), with: c)
        XCTAssertEqual(atMost100.outcome, .consistent)
        XCTAssertFalse(atMost100.informative)
        XCTAssertEqual(m.compare(Reports.hz(100, 1, bound: .atLeast), with: c).outcome, .inconsistent)
        XCTAssertEqual(m.compare(Reports.notMeasured, with: c).outcome, .notMeasured)
    }

    func testDeviationUsesUncertainty() {
        let c = ParameterConstraint(.sweepRepetitionFrequency, values: [50], relativeTolerance: 0.02)  // 49 to 51
        let m = identifier.matcher
        XCTAssertEqual(m.compare(Reports.hz(52.5, 1), with: c).deviation ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(m.compare(Reports.hz(52.5, 1), with: c).outcome, .consistent)
        XCTAssertEqual(m.compare(Reports.hz(52.5, 0.6), with: c).outcome, .marginal)
        XCTAssertEqual(m.compare(Reports.hz(52.5, 0.1), with: c).outcome, .inconsistent)
        XCTAssertEqual(m.compare(Reports.hz(50.5, 0), with: c).outcome, .consistent)
        XCTAssertEqual(m.compare(Reports.hz(52.5, 0), with: c).outcome, .inconsistent)
    }

    func testAmbiguityNamesSeparatingParameters() {
        // Two signatures that differ only in a feature the pipeline cannot
        // measure.
        let library = SignatureLibrary(name: "twins", signatures: [
            Signature(id: "a", name: "A", category: "t", summary: "", families: [.swept],
                      constraints: [ParameterConstraint(.centerFrequency, ranges: [ValueRange(10e6, 11e6)]),
                                    ParameterConstraint(.sweepRepetitionFrequency, values: [50], relativeTolerance: 0.02)],
                      unmeasuredFeatures: ["intro tone"]),
            Signature(id: "b", name: "B", category: "t", summary: "", families: [.swept],
                      constraints: [ParameterConstraint(.centerFrequency, ranges: [ValueRange(10e6, 12e6)]),
                                    ParameterConstraint(.sweepRepetitionFrequency, values: [50], relativeTolerance: 0.02)],
                      unmeasuredFeatures: ["no intro tone"]),
        ])
        let id = Identifier(library: library).identify(Reports.swept(center: 10.5e6, span: 20e3, spanU: 100, repetition: 50, repetitionU: 0.1))
        XCTAssertEqual(id.status, .ambiguous)
        XCTAssertEqual(id.label, "A or B")
        XCTAssertEqual(id.separatingParameters.count, 1)
        XCTAssertTrue(id.separatingParameters[0].contains("intro tone"), id.separatingParameters[0])
    }
}

final class AllocationTests: XCTestCase {
    func testBundledTableLoads() throws {
        let t = try AllocationTable.bundledUS()
        XCTAssertEqual(t.validate(), [])
        // Bands do not overlap each other.
        let sorted = t.entries.sorted { $0.lowerHz < $1.lowerHz }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            XCTAssertLessThanOrEqual(a.upperHz, b.lowerHz, "\(a.lowerHz) overlaps \(b.lowerHz)")
        }
    }

    func testLookups() throws {
        let t = try AllocationTable.bundledUS()
        let ft8 = t.lookup(centerHz: 14.0755e6, halfWidthHz: 25)
        XCTAssertEqual(ft8.fit, .withinBand)
        XCTAssertEqual(ft8.allocations.first?.services.first?.name, "Amateur")
        // A narrow signal's two ends read differently, a wide one's stay short.
        XCTAssertTrue(ft8.explanation.hasPrefix("14.07548 MHz to 14.07553 MHz lies in"), ft8.explanation)
        XCTAssertTrue(t.lookup(centerHz: 14.1e6, halfWidthHz: 50e3).explanation.hasPrefix("14.05 MHz to 14.15 MHz"))

        let codar = t.lookup(Reports.swept(center: 4.463e6, span: 25e3, spanU: 100, repetition: 2, repetitionU: 0.01))
        XCTAssertEqual(codar.fit, .withinBand)
        XCTAssertEqual(codar.allocations.first?.reference, "RR 5.132A")

        // 7.300 MHz straddles the 40 m band edge and 41 m broadcasting.
        let edge = t.lookup(Reports.continuous(center: 7.3e6, centerU: 10, occupied: 6e3))
        XCTAssertEqual(edge.fit, .acrossBands)
        XCTAssertEqual(edge.allocations.count, 2)

        let gap = t.lookup(centerHz: 6.9e6)
        XCTAssertEqual(gap.fit, .notInTable)

        let none = t.lookup(SignalReport(id: 1, family: .unknown, familyReason: "", firstSeen: 0, lastSeen: 0,
                                         centerFrequency: Reports.notMeasured, power: Reports.notMeasured, snr: Reports.notMeasured))
        XCTAssertEqual(none.fit, .noFrequency)
    }

    func testLocalEmitters() throws {
        let t = try AllocationTable.bundledUS()
        let locals = [LocalEmitter(name: "Neighbor's plasma TV", frequencyHz: 7.15e6, toleranceHz: 2e3)]
        XCTAssertEqual(t.lookup(centerHz: 7.151e6, localEmitters: locals).localEmitters.count, 1)
        XCTAssertEqual(t.lookup(centerHz: 7.16e6, localEmitters: locals).localEmitters.count, 0)
        XCTAssertTrue(t.lookup(centerHz: 7.151e6, localEmitters: locals).explanation.contains("plasma TV"))
    }
}
