// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTMeasure
import XCTest

final class TuningResponseTests: XCTestCase {
    private let center = 222.8e6
    private let centers = [222.8e6 + 7_940, 222.8e6 - 4_750]

    /// A line at `frequency` that moves by `multiple`, among `others` that
    /// keep their frequencies.
    private func see(_ c: Double, time: Double, frequency: Double, multiple: Int, others: [Double] = [], drift: Double = 0,
                     level: Float = -50) -> TuningObservation {
        let own = frequency + Double(multiple + 1) * (c - center) + drift * time
        let lines = ([own] + others).filter { abs($0 - c) < 768_000 }.map { SpectralLine(frequency: $0, levelDB: level, heightDB: 30) }
        return TuningObservation(center: c, time: time, lines: lines.sorted { $0.frequency < $1.frequency },
                                 range: (c - 768_000) ... (c + 768_000), binWidth: 30.5)
    }

    private func judge(_ frequency: Double, multiple: Int, others: [Double] = [], drift: Double = 0) -> Result<TuningResponse, TuningResponse.Doubt> {
        let all = [center] + centers + [center]
        let seen = all.enumerated().map { see($1, time: Double($0), frequency: frequency, multiple: multiple, others: others, drift: drift) }
        return TuningResponse.judge(target: (frequency - 500) ... (frequency + 500), before: seen[0], moved: [seen[1], seen[2]], after: seen[3])
    }

    func testEveryMultipleIsTold() throws {
        for k in -13 ... 13 {
            let found = try judge(center + 210_000, multiple: k).get()
            XCTAssertEqual(found.multiple, k)
        }
        XCTAssertEqual(try judge(center + 210_000, multiple: -1).get().kind, .real)
        XCTAssertEqual(try judge(center + 210_000, multiple: 1).get().kind, .mirror)
        XCTAssertEqual(try judge(center + 210_000, multiple: 1).get().source ?? 0, center - 210_000, accuracy: 1)
        XCTAssertEqual(try judge(center + 210_000, multiple: 0).get().kind, .fixed)
    }

    /// The lines of a comb must not stand in for one that moved.
    func testCombsDoNotConfuseIt() throws {
        for spacing in [1_000.0, 5_000, 8_000, 9_000, 10_000, 12_500, 25_000, 50_000, 66_660] {
            let comb = stride(from: 222.0e6, to: 223.6e6, by: spacing).map { $0 + 310 }
            let line = comb[comb.count / 2 + 3]
            XCTAssertEqual(try judge(line, multiple: -1, others: comb).get().multiple, -1, "\(spacing)")
        }
    }

    func testDrift() throws {
        XCTAssertEqual(try judge(center + 210_000, multiple: -1, drift: 100).get().drift, 300, accuracy: 1)
        XCTAssertEqual(try judge(center + 210_000, multiple: 7, drift: -100).get().multiple, 7)
        XCTAssertEqual(judge(center + 210_000, multiple: -1, drift: 215), .failure(.drifts))
    }

    func testDoubts() {
        // Near the edge a line that moves seven times as far leaves the view.
        XCTAssertEqual(judge(center + 760_000, multiple: 7), .failure(.lost))
        let here = see(center, time: 0, frequency: center + 1e5, multiple: -1)
        XCTAssertEqual(TuningResponse.judge(target: (center + 2e5) ... (center + 2.1e5), before: here, moved: [here], after: here), .failure(.noLine))
        var gone = here
        gone.lines = []
        XCTAssertEqual(TuningResponse.judge(target: (center + 99_000) ... (center + 101_000), before: here, moved: [here], after: gone),
                       .failure(.cameAndWent))
        // Two rules fitted by two different lines.
        let a = see(centers[0], time: 1, frequency: center + 1e5, multiple: -1, others: [center + 1e5 + 8 * 7_940])
        let b = see(centers[1], time: 2, frequency: center + 1e5, multiple: -1, others: [center + 1e5 - 8 * 4_750])
        XCTAssertEqual(TuningResponse.judge(target: (center + 99_000) ... (center + 101_000), before: here, moved: [a, b], after: here),
                       .failure(.severalFit))
    }

    /// Read off two screenshots of a real RSPduo, to about a kilohertz.
    func testTheLineSeenOnTheAir() throws {
        let found = try XCTUnwrap(TuningResponse.compare(first: (222.333e6, 222.791571e6), second: (223.161e6, 222.895081e6), uncertainty: 1_000))
        XCTAssertEqual(found.multiple, 7)
        XCTAssertEqual(found.kind, .oscillatorMultiple(7))
        XCTAssertEqual(found.source ?? 0, 1_560e6, accuracy: 2_000)
        XCTAssertEqual(found.clockMultiple(24e6, toleranceHz: 2_000), 65)
        XCTAssertNil(found.clockMultiple(25e6, toleranceHz: 2_000))
        XCTAssertEqual(found.expectedFrequency(center: 222.895081e6), 223.161e6, accuracy: 1_000)
    }

    /// A second line of a real RSPduo, as Check Signal measured it.
    func testTheThirdMultipleSeenOnTheAir() throws {
        let found = try XCTUnwrap(TuningResponse.compare(first: (224.257065e6, 224.064267e6), second: (224.288825e6, 224.072207e6), uncertainty: 61))
        XCTAssertEqual(found.kind, .oscillatorMultiple(3))
        XCTAssertEqual(found.clockMultiple(24e6), 28)
    }

    func testByHandNeedsAClearMove() {
        XCTAssertNil(TuningResponse.compare(first: (100e6, 100e6), second: (100e6, 100.001e6), uncertainty: 400), "too small a move")
        XCTAssertNil(TuningResponse.compare(first: (100e6, 100e6), second: (100.05e6, 100.1e6), uncertainty: 400), "half a multiple")
        XCTAssertEqual(TuningResponse.compare(first: (100e6, 100e6), second: (100e6, 100.05e6), uncertainty: 400)?.kind, .real)
        XCTAssertEqual(TuningResponse.compare(first: (100.01e6, 100e6), second: (100.11e6, 100.05e6), uncertainty: 400)?.kind, .mirror)
    }

    /// Two unrelated signals, 214 MHz apart, once passed for one line that
    /// kept its distance from the center: it was off by 260 kHz.
    func testUnrelatedSignalsFarApart() {
        XCTAssertNil(TuningResponse.compare(first: (224.257192e6, 224.064267e6), second: (9.914863e6, 9.982051e6), uncertainty: 366))
        XCTAssertNil(TuningResponse.compare(first: (100e6, 100e6), second: (100.203e6, 100.1e6), uncertainty: 366), "3 kHz off")
    }

    func testConfirmingMoveKeepsTheLineInView() throws {
        for k in [-13, -3, -1, 0, 1, 7, 13] {
            for offset in [-600_000.0, -100_000, 5_000, 600_000] {
                let r = TuningResponse(multiple: k, frequency: center + offset, center: center)
                let move = try XCTUnwrap(r.confirmingMove(most: 153_600, halfWidth: 691_200, atLeast: 11_910))
                XCTAssertLessThanOrEqual(abs(offset + Double(k) * move), 691_201)
                XCTAssertLessThanOrEqual(abs(move), 153_600)
            }
        }
        // Moving away takes the line to the edge.
        let r = TuningResponse(multiple: 7, frequency: center + 266_000, center: center)
        XCTAssertEqual(r.moveToAvoid(halfWidth: 768_000) ?? 0, 71_714, accuracy: 1)
        XCTAssertNil(TuningResponse(multiple: 0, frequency: center, center: center).moveToAvoid(halfWidth: 768_000))
    }
}

final class ClockPatternTests: XCTestCase {
    private let pattern = ClockPattern(multiple: 7, clockHz: 24e6, centers: 108e6 ..< 330e6, confirmedFrequency: 222.333e6, confirmedCenter: 222.791571e6)

    /// The third screenshot: predicted from the first two.
    func testPredictsTheLineSeenAt226() throws {
        let lines = pattern.lines(center: 226.3e6, halfWidth: 768_000)
        XCTAssertEqual(lines.map(\.clockMultiple), [66])
        XCTAssertEqual(try XCTUnwrap(lines.first).frequency, 226.4e6, accuracy: 1)
        XCTAssertTrue(pattern.lines(center: 224.5e6, halfWidth: 768_000).isEmpty)
        XCTAssertTrue(pattern.lines(center: 98.0e6, halfWidth: 5e6).isEmpty, "not confirmed there")
    }

    func testNegativeMultiples() throws {
        let line = try XCTUnwrap(ClockPattern(multiple: -5, clockHz: 24e6, centers: 108e6 ..< 330e6, confirmedFrequency: 0, confirmedCenter: 0)
            .lines(center: 201.61e6, halfWidth: 768_000).first)
        XCTAssertEqual(line.frequency, 201.61e6 - 50_000, accuracy: 1)
        XCTAssertEqual(line.clockMultiple, 42)
    }

    func testOldFilesOpen() throws {
        var known = try JSONDecoder().decode(ReceiverOwnLines.self, from: Data(#"{"byReceiver": {}}"#.utf8))
        known.add(pattern, receiver: "r")
        known.add(pattern, receiver: "r")
        XCTAssertEqual(known.patterns["r"], [pattern])
        XCTAssertEqual(try JSONDecoder().decode(ReceiverOwnLines.self, from: JSONEncoder().encode(known)), known)
        known.remove(pattern: pattern.id, receiver: "r")
        XCTAssertTrue(known.patterns.isEmpty)
    }

    /// The first move is chosen so that a comb's other lines can't fit.
    func testClearestMoveAvoidsAnEightKilohertzComb() throws {
        let lines = stride(from: -700_000.0, through: 700_000, by: 8_000).map { SpectralLine(frequency: 100e6 + $0, levelDB: -50, heightDB: 20) }
        let seen = TuningObservation(center: 100e6, time: 0, lines: lines, range: 99.2e6 ... 100.8e6, binWidth: 30.5)
        let move = try XCTUnwrap(TuningResponse.clearestMove(of: 100.084e6, in: seen, candidates: [7_940, 8_000, 5_170]))
        XCTAssertEqual(move, 5_170)
    }
}
