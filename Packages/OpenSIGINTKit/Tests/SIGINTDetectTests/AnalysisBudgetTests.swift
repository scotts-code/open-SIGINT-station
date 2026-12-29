// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import XCTest

/// A crowded band (impulse noise, or the comb of lines a switching supply
/// makes) must not keep the analyzer busy without end, and what it leaves
/// out has to be said.
final class AnalysisBudgetTests: XCTestCase {
    private static let fs = 1e6
    private static let center = 7e6

    /// 30 carriers 20 kHz apart, each 1 dB stronger than the one below it.
    private static func comb() -> [Float] {
        var scene = IQFixture(sampleRate: fs, duration: 0.05, noiseDBFS: -70, seed: 3)
        for i in 0 ..< 30 {
            scene.addTone(frequency: -295e3 + 20e3 * Double(i), powerDBFS: -60 + Double(i), phase: Double(i * i))
        }
        return scene.samples
    }

    private static func analyze(_ samples: [Float], budget: AnalysisBudget) throws -> SignalAnalyzer.Output {
        var analyzer = SignalAnalyzer()
        analyzer.budget = budget
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: fs),
                                       settings: ReceiverSettings(sampleRate: fs, centerFrequencyHz: center))
        return try analyzer.analyze(samples: samples, sampleRate: fs, centerFrequency: center, accuracy: accuracy).get()
    }

    func testTheDefaultBudgetMeasuresEveryLineOfAShortComb() throws {
        let samples = Self.comb()
        let out = try Self.analyze(samples, budget: AnalysisBudget())
        XCTAssertEqual(out.unmeasuredCandidates, 0)
        XCTAssertEqual(out.reports.filter { $0.family == .continuous }.count, 30)
        XCTAssertEqual(out.reports, try Self.analyze(samples, budget: .unlimited).reports)
    }

    func testASpentBudgetKeepsTheStrongestAndSaysWhatIsMissing() throws {
        var budget = AnalysisBudget()
        budget.filteredSamples = 0
        budget.minimumCandidates = 10
        let out = try Self.analyze(Self.comb(), budget: budget)
        XCTAssertEqual(out.unmeasuredCandidates, 20)
        XCTAssertTrue(out.notes.contains { $0.contains("30 separate frequencies") && $0.contains("20 were not") }, "\(out.notes)")
        let found = out.reports.compactMap { $0.centerFrequency.value?.value }
        XCTAssertEqual(found.count, 10)
        XCTAssertGreaterThan(found.min() ?? 0, Self.center + 100e3, "the ten strongest are the ten highest")
    }

    func testTheBudgetCountsPassesTimesSamples() {
        var budget = AnalysisBudget()
        budget.filteredSamples = 1000
        budget.minimumCandidates = 1
        var asked: [Int] = []
        let results = budget.run(strengths: [1, 5, 3, 4, 2], samples: 100) { i -> (result: Int, passes: Int) in
            asked.append(i)
            return (10 * i, 4)
        }
        // 400 samples each: the third one passes 1000, and there it ends.
        XCTAssertEqual(asked, [1, 3, 2])
        XCTAssertEqual(results, [nil, 10, 20, 30, nil])
    }

    func testCancellingEndsTheAnalysis() async throws {
        let samples = Self.comb()
        let task = Task { () throws -> SignalAnalyzer.Output in
            while !Task.isCancelled { await Task.yield() }
            return try Self.analyze(samples, budget: .unlimited)
        }
        task.cancel()
        let out = try await task.value
        XCTAssertTrue(out.reports.isEmpty)
        XCTAssertNil(out.spectrogram)
        XCTAssertEqual(out.notes.last, "stopped before it finished")
    }
}
