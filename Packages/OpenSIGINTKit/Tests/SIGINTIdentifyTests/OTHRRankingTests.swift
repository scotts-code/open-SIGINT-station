// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIdentify
import SIGINTMeasure
import XCTest

final class OTHRRankingTests: XCTestCase {
    var ranker: OTHRRanker!

    override func setUpWithError() throws {
        ranker = try OTHRRanker.bundled()
    }

    private func sweep(_ center: Double, span: Double, spanU: Double = 100, rate: Double, rateU: Double = 0.03,
                       direction: SweepDirection? = .up, burst: Parameter = .notMeasured(reason: "test"),
                       duty: Parameter = .notMeasured(reason: "test")) -> RepeatingSweepMeasurement {
        RepeatingSweepMeasurement(centerFrequency: Reports.hz(center, 100), span: Reports.hz(span, spanU),
                                  repetitionFrequency: Reports.hz(rate, rateU), direction: direction, burstDuration: burst, duty: duty)
    }

    private func seconds(_ v: Double, _ u: Double, bound: MeasurementBound = .estimate) -> Parameter {
        .measured(MeasuredValue(v, uncertainty: u, unit: .seconds, bound: bound))
    }

    private func share(_ v: Double, _ u: Double = 0.03) -> Parameter {
        .measured(MeasuredValue(v, uncertainty: u, unit: .ratio))
    }

    private func candidate(_ id: String, _ ranking: OTHRRanking) throws -> OTHRCandidate {
        try XCTUnwrap(ranking.candidates.first { $0.id == id })
    }

    private func outcome(_ name: String, _ c: OTHRCandidate) -> OTHREvidence.Outcome? {
        c.evidence.first { $0.characteristic == name }?.outcome
    }

    /// Every entry has details, every figure says where it comes from, and
    /// every gap is listed as one.
    func testEveryRadarNamesItsSourcesAndGaps() throws {
        XCTAssertGreaterThanOrEqual(ranker.profiles.count, 12)
        let bundled = try SignatureLibrary.bundled()
        XCTAssertEqual(Set(ranker.profiles.map(\.signature.id)), Set(bundled.signatures.filter { $0.category == "oth-radar" }.map(\.id)))
        for p in ranker.profiles {
            let s = p.signature, d = p.details
            XCTAssertFalse(s.sources.isEmpty, s.id)
            XCTAssertTrue(s.sources.allSatisfy { $0.url != nil && $0.retrieved != nil }, s.id)
            for c in s.constraints + s.variants.flatMap(\.constraints) { XCTAssertFalse((c.note ?? "").isEmpty, "\(s.id) \(c.parameter)") }
            XCTAssertEqual(d.direction == nil, d.unknown.contains("direction"), s.id)
            XCTAssertEqual(d.direction == nil, d.directionNote == nil, s.id)
            XCTAssertEqual(d.structures == nil, d.structureNote == nil, s.id)
            XCTAssertEqual(d.publishedSpan == nil, d.publishedSpanNote == nil, s.id)
            XCTAssertEqual(d.publishedRate == nil, d.publishedRateNote == nil, s.id)
            XCTAssertEqual(d.burstSweeps == nil, d.burstNote == nil, s.id)
            XCTAssertEqual(d.pause == nil, d.pauseNote == nil, s.id)
            XCTAssertEqual(d.sweepStep == nil, d.sweepStepNote == nil, s.id)
            XCTAssertEqual(d.transmission == nil, d.transmissionNote == nil, s.id)
        }
    }

    /// The first real example: 8.3 kHz, 19.23 per second, rising, 1.65 s.
    /// ROTHR's width and burst fit but its rate is not a listed one, so the
    /// answer is unknown, closest to ROTHR. JORN stays possible.
    func testTheFirstRealExampleIsUnknownClosestToROTHR() throws {
        let r = try XCTUnwrap(ranker.rank(sweep(7.367e6, span: 8.3e3, rate: 19.23, burst: seconds(1.65, 0.03))))
        XCTAssertEqual(r.headline, "Unknown repeating sweep, closest to ROTHR (AN/TPS-71) OTH radar")
        let rothr = try candidate("rothr-oth", r)
        XCTAssertEqual(rothr.level, .partial)
        XCTAssertEqual(outcome("Sweep width", rothr), .fits)
        XCTAssertEqual(outcome("Sweeps per second", rothr), .allowed)
        XCTAssertEqual(outcome("Burst", rothr), .fits)
        XCTAssertEqual(r.standing.map(\.id).prefix(2), ["rothr-oth", "jorn-oth"])
        XCTAssertTrue(r.ruledOut.contains { $0.id == "foghorn-oth" })
        print(r.headline, r.summary, separator: "\n")
        for c in r.candidates { print(" ", c.level.label, c.name, c.evidence.map { "\n    \($0.outcome.rawValue): \($0.explanation)" }.joined()) }
    }

    /// Four sweep lengths measured from recordings. 48.0 ms and 38.4 ms
    /// with 64 sweeps are listed ROTHR settings; the others are not listed.
    func testMeasuredSweepLengths() throws {
        for (milliseconds, count, level) in [(48.0, 64.0, OTHRCandidate.Level.good), (38.4, 64.0, .good), (52.0, 32.0, .partial), (56.8, 32.0, .partial)] {
            let period = milliseconds / 1_000
            var s = sweep(7.331e6, span: 8.3e3, spanU: 200, rate: 1 / period, rateU: 1e-5 / (period * period),
                          burst: seconds(count * period, 0.05), duty: share(0.99, 0.02))
            s.repeatsIdentical = true
            s.delayedCopies = true
            let r = try XCTUnwrap(ranker.rank(s))
            XCTAssertEqual(r.candidates.first?.id, "rothr-oth")
            XCTAssertEqual(r.candidates.first?.level, level, "\(milliseconds) ms")
            XCTAssertEqual(r.candidates.filter { $0.level == .good }.count, level == .good ? 1 : 0)
            XCTAssertEqual(outcome("Sweep length", try candidate("rothr-oth", r)), .allowed)

            // With the pause between bursts, 234 ms, all four name it.
            s.pause = seconds(0.234, 0.002)
            let paired = try XCTUnwrap(ranker.rank(s))
            XCTAssertEqual(paired.headline, "Likely ROTHR (AN/TPS-71) OTH radar")
            // Another pause says nothing either way.
            s.pause = seconds(0.6, 0.002)
            XCTAssertEqual(try XCTUnwrap(ranker.rank(s)).candidates.first?.level, level)
        }
    }

    /// Five long sweeps one after another: slow rates, down to 5.2 a
    /// second, stay inside ROTHR's published range.
    func testLongSweeps() throws {
        for milliseconds in [192.0, 175.2, 160.8, 147.2, 135.2] {
            let period = milliseconds / 1_000
            var s = sweep(7.385e6, span: 8.3e3, spanU: 200, rate: 1 / period, rateU: 1e-5 / (period * period), burst: seconds(32 * period, 0.004))
            s.pause = seconds(0.234, 0.002)
            let r = try XCTUnwrap(ranker.rank(s))
            XCTAssertEqual(r.headline, "Likely ROTHR (AN/TPS-71) OTH radar", "\(milliseconds) ms")
            XCTAssertEqual(outcome("Burst", try candidate("rothr-oth", r)), .fits)
        }
        var off = sweep(7.385e6, span: 8.3e3, rate: 1 / 0.0523, rateU: 0.004)
        off.pause = seconds(0.234, 0.02)
        let c = try candidate("rothr-oth", XCTUnwrap(ranker.rank(off)))
        XCTAssertEqual(outcome("Sweep length", c), .unlisted)
        XCTAssertEqual(outcome("Pause", c), .allowed)
    }

    /// The matcher must not name JORN for it either.
    func testTheMatcherDoesNotNameTheFirstExample() throws {
        let id = try Identifier.bundled().identify(Reports.swept(center: 7.367e6, span: 8.3e3, spanU: 100, repetition: 19.23, repetitionU: 0.03))
        XCTAssertEqual(id.status, .unidentified, id.label)
    }

    func testPublishedFiguresNameARadar() throws {
        let cases: [(String, RepeatingSweepMeasurement)] = [
            ("rothr-oth", sweep(14.4e6, span: 8e3, rate: 20.83)),
            ("pluto-ii-oth", sweep(21.35e6, span: 20e3, rate: 25, direction: nil)),
            ("foghorn-oth", sweep(14.17e6, span: 10e3, rate: 66.7)),
            ("china-wideband-oth", sweep(7.07e6, span: 160e3, spanU: 2e3, rate: 10)),
            ("oth-sw", sweep(7.59e6, span: 80e3, spanU: 1e3, rate: 43)),
        ]
        for (id, s) in cases {
            let r = try XCTUnwrap(ranker.rank(s))
            XCTAssertTrue(r.candidates.filter { $0.level == .good }.contains { $0.id == id }, "\(id): \(r.headline)")
        }
    }

    /// JORN's published rates run from 4 to 80 per second. Being inside
    /// that range must never be enough to name it.
    func testAWideRangeIsNotEnough() throws {
        let r = try XCTUnwrap(ranker.rank(sweep(12e6, span: 69e3, spanU: 700, rate: 37)))
        XCTAssertEqual(try candidate("jorn-oth", r).level, .weak)
        XCTAssertEqual(r.headline, "Unknown repeating sweep")
    }

    func testGapsSeparateKontaynerFromContinuousRadars() throws {
        let gated = try XCTUnwrap(ranker.rank(sweep(7.06e6, span: 12e3, rate: 40, duty: share(0.4))))
        XCTAssertEqual(gated.candidates.first?.id, "kontayner-29b6-oth")
        XCTAssertEqual(try candidate("foghorn-oth", gated).level, .ruledOut)
        let steady = try XCTUnwrap(ranker.rank(sweep(7.06e6, span: 12e3, rate: 40, duty: share(0.98, 0.02))))
        XCTAssertEqual(try candidate("kontayner-29b6-oth", steady).level, .ruledOut)
    }

    func testDirectionRulesOut() throws {
        let r = try XCTUnwrap(ranker.rank(sweep(14.4e6, span: 8e3, rate: 20.83, direction: .down)))
        XCTAssertEqual(try candidate("rothr-oth", r).level, .ruledOut)
    }

    func testCoarseAndCutOffMeasurementsDoNotConfirm() throws {
        let coarse = try XCTUnwrap(ranker.rank(sweep(14.4e6, span: 8e3, spanU: 2e3, rate: 20.8, rateU: 3)))
        XCTAssertFalse(coarse.candidates.contains { $0.level == .good || $0.level == .partial })
        var cut = sweep(14.4e6, span: 8e3, rate: 20.83, burst: seconds(0.8, 0.01, bound: .atLeast))
        XCTAssertEqual(outcome("Burst", try candidate("rothr-oth", XCTUnwrap(ranker.rank(cut)))), .unknown)
        cut.span = Reports.hz(8e3, 100, bound: .atLeast)
        XCTAssertEqual(outcome("Sweep width", try candidate("rothr-oth", XCTUnwrap(ranker.rank(cut)))), .allowed)
    }

    func testOnlyRepeatingHFSweepsAreRanked() {
        XCTAssertNil(ranker.rank(sweep(145e6, span: 8e3, rate: 20)))
        XCTAssertNil(ranker.rank(sweep(13.5e6, span: 50e3, rate: 2)))
        XCTAssertNil(ranker.rank(Reports.continuous(center: 10e6, centerU: 1)))
        XCTAssertNil(ranker.rank(Reports.pulsed(center: 9e6, prf: 200, prfU: 0.1, pulseWidth: 533e-6, pulseWidthU: 1e-6)))
        XCTAssertNotNil(ranker.rank(Reports.swept(center: 12e6, span: 20e3, spanU: 100, repetition: 50, repetitionU: 0.05)))
    }

    /// Ten blocks read from five waterfall pictures: pairs of 8 to 9 kHz
    /// bursts, 3.1 or 1.7 s long, on three frequencies.
    func testABurstPatternAloneNamesNothing() throws {
        let read: [(Double, Double, Double)] = [
            (0, 3.10, 7.487), (5.9, 3.06, 7.487), (191, 3.09, 7.487), (196.9, 3.07, 7.487), (223.5, 1.76, 7.703),
            (227.4, 1.78, 7.703), (255.5, 1.60, 7.703), (260.8, 1.68, 7.703), (286.2, 2.99, 7.412), (291.9, 3.07, 7.412),
        ]
        let blocks = read.map { BurstBlock(start: $0.0, duration: seconds($0.1, 0.05), centerFrequency: Reports.hz($0.2 * 1e6, 500), width: Reports.hz(8.5e3, 700)) }
        let schedule = BurstSchedule(blocks: blocks.shuffled())
        XCTAssertEqual(schedule.pairs.count, 5)
        XCTAssertEqual(schedule.frequencies.map { ($0 / 1e3).rounded() }, [7412, 7487, 7703])
        XCTAssertEqual(schedule.pairs.map { ($0.spacing * 10).rounded() / 10 }, [5.9, 5.9, 3.9, 5.3, 5.7])
        let r = try XCTUnwrap(ranker.rank(schedule))
        XCTAssertEqual(r.headline, "Unknown bursts")
        XCTAssertFalse(r.candidates.contains { $0.level == .good || $0.level == .partial })
        XCTAssertEqual(r.candidates.first?.id, "rothr-oth")
        let steady = try candidate("kontayner-29b6-oth", r)
        XCTAssertEqual(outcome("On and off", steady), .unlisted)
        print(try candidate("rothr-oth", r).evidence.map(\.explanation).joined(separator: "\n"))
    }

    func testOtherExplanationsUseWhatWasMeasured() throws {
        var s = sweep(7.367e6, span: 8.3e3, rate: 19.23)
        func other(_ name: String) throws -> OTHREvidence.Outcome? { try XCTUnwrap(ranker.rank(s)).others.first { $0.characteristic == name }?.outcome }
        XCTAssertEqual(try other("Ocean radar"), .conflicts)
        XCTAssertEqual(try other("Data link using sweeps"), .unknown)
        s.repeatsIdentical = false
        s.delayedCopies = true
        XCTAssertEqual(try other("Data link using sweeps"), .allowed)
        XCTAssertEqual(try other("Local interference"), .unlisted)
    }

    func testRankingSurvivesSaving() throws {
        let r = try XCTUnwrap(ranker.rank(sweep(7.367e6, span: 8.3e3, rate: 19.23)))
        XCTAssertEqual(try JSONDecoder().decode(OTHRRanking.self, from: JSONEncoder().encode(r)), r)
    }
}
