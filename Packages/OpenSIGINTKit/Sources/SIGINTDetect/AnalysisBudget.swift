// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// How much work the measuring step may do.
///
/// Every frequency where energy was found is filtered out of the whole
/// stretch of signal, one to six times, before anything about it can be
/// measured. Impulse noise, or a comb of lines from a switching supply,
/// makes hundreds of such frequencies, and measuring them all would take
/// many minutes. The work is counted in samples filtered rather than in
/// seconds, so the same signal gives the same result on any computer.
public struct AnalysisBudget: Sendable, Equatable {
    /// Input samples to filter, over all frequencies and passes. The default
    /// takes up to about a minute; a selection with a few signals
    /// comes nowhere near it.
    public var filteredSamples = 1_000_000_000
    /// Frequencies that are always measured, however long the signal.
    public var minimumCandidates = 12

    public init() {}

    public static let unlimited: AnalysisBudget = {
        var budget = AnalysisBudget()
        budget.filteredSamples = .max
        return budget
    }()

    /// Runs `measure` on the candidates, strongest first, until the budget
    /// is spent or the task is cancelled. `measure` returns its result and
    /// how many times it filtered the signal. Results are in the order of
    /// the candidates, nil for those not reached.
    func run<T>(strengths: [Double], samples: Int, measure: (Int) -> (result: T, passes: Int)) -> [T?] {
        var results = [T?](repeating: nil, count: strengths.count)
        let order = strengths.indices.sorted { (strengths[$0], $1) > (strengths[$1], $0) }
        var spent = 0
        for (rank, i) in order.enumerated() {
            if Task.isCancelled || rank >= minimumCandidates && spent >= filteredSamples { break }
            let (result, passes) = measure(i)
            results[i] = result
            spent += passes * samples
        }
        return results
    }

    /// What to tell the user when `skipped` of `total` were not measured.
    static func note(skipped: Int, total: Int) -> String {
        "Energy was found at \(total) separate frequencies, more than can be measured in reasonable time. The \(total - skipped) strongest were measured and \(skipped) were not. Use a shorter or narrower selection to measure the rest."
    }
}
