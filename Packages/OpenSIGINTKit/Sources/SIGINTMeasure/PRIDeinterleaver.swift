// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Separates interleaved pulse trains that share frequency and pulse width,
/// using only their arrival times.
///
/// This is the SDIF method of Milojevic and Popovic (IEE Proc. F 139(1),
/// 1992): build the level-c TOA difference histogram for c = 1, 2, ...;
/// take the lowest-interval peak above the threshold as a candidate PRI; run
/// a sequence search that follows pulses spaced by that PRI; if the chain is
/// long enough, remove it and start again on the remaining pulses.
///
/// A staggered train comes out as one chain per stagger position, all with
/// the frame period as their PRI, and a scanning radar as one chain per beam
/// hit. Chains with the same PRI are therefore merged at the end, and PRI
/// analysis of the merged train finds the stagger or the scan gaps.
public struct PRIDeinterleaver: Sendable {
    /// Shortest chain accepted as a pulse train.
    public var minimumTrainPulses: Int = 5
    /// Highest histogram level searched.
    public var maximumLevel: Int = 8
    /// SDIF threshold constants (see `DifferenceHistogram.threshold`). The
    /// sequence search checks every candidate, so the histogram threshold
    /// only needs to keep the candidate list short; a low x finds trains
    /// that make up a small share of the pulses.
    public var thresholdX: Double = 0.1
    public var thresholdK: Double = 0.4
    /// Largest share of a chain's expected pulse slots that may be missing.
    /// Without this limit, a search at a stagger's mean PRI would follow
    /// two of every three pulses of a 3-position stagger.
    public var maximumMissedFraction: Double = 0.2
    /// Consecutive missed pulses the sequence search tolerates.
    public var maximumMissed: Int = 2

    public init() {}

    public struct Result: Sendable, Equatable {
        /// Pulse indices (into the input array) of each train, in time order.
        public var trains: [[Int]]
        /// Pulses not assigned to any train.
        public var unassigned: [Int]
        /// The PRI each train was extracted with, seconds.
        public var searchPRIs: [Double]
    }

    /// `tolerance` is the timing tolerance for one interval, seconds (for
    /// example 4 sqrt(2) sigma_TOA).
    public func separate(toas: [Double], tolerance: Double) -> Result {
        let order = toas.indices.sorted { toas[$0] < toas[$1] }
        var remaining = order
        var chains: [(indices: [Int], pri: Double)] = []

        search: while remaining.count >= minimumTrainPulses {
            let times = remaining.map { toas[$0] }
            let span = times.last! - times.first!
            guard span > 0 else { break }
            let maxInterval = span / Double(minimumTrainPulses - 1)
            let binWidth = max(tolerance, maxInterval / 20000)
            for level in 1 ... maximumLevel {
                let histogram = DifferenceHistogram.sdif(toas: times, level: level, binWidth: binWidth,
                                                         maxInterval: maxInterval)
                for peak in histogram.peaks(x: thresholdX, k: thresholdK, minimumCount: minimumTrainPulses - 1) {
                    let tol = max(tolerance, peak.halfWidth)
                    let chain = sequenceSearch(times: times, pri: peak.interval, tolerance: tol)
                    guard chain.count >= minimumTrainPulses else { continue }
                    let found = chain.map { remaining[$0] }
                    let pri = (times[chain.last!] - times[chain.first!])
                        / max(1, ((times[chain.last!] - times[chain.first!]) / peak.interval).rounded())
                    chains.append((found, pri))
                    let taken = Set(found)
                    remaining.removeAll { taken.contains($0) }
                    continue search
                }
            }
            break
        }

        // Merge chains with the same PRI: stagger positions (which overlap in
        // time) and the beam hits of a scanning radar (which do not).
        var merged: [(indices: [Int], pri: Double)] = []
        for chain in chains {
            if let i = merged.firstIndex(where: { m in abs(m.pri - chain.pri) <= 2 * tolerance }) {
                merged[i].indices = (merged[i].indices + chain.indices).sorted { toas[$0] < toas[$1] }
            } else {
                merged.append(chain)
            }
        }
        return Result(trains: merged.map(\.indices), unassigned: remaining, searchPRIs: merged.map(\.pri))
    }

    /// Longest chain of pulses spaced by `pri` (allowing a few missed
    /// pulses), as indices into `times`. The PRI estimate is refined as the
    /// chain grows so a small error in the histogram peak does not walk the
    /// search off the train.
    func sequenceSearch(times: [Double], pri: Double, tolerance: Double) -> [Int] {
        var best: [Int] = []
        var used = [Bool](repeating: false, count: times.count)
        for start in times.indices where !used[start] {
            var chain = [start]
            var estimate = pri
            var last = times[start]
            var missed = 0
            var missedTotal = 0
            var expected = last + estimate
            while missed <= maximumMissed {
                guard let j = nearest(times, to: expected), abs(times[j] - expected) <= tolerance, j > chain.last! else {
                    missed += 1
                    expected += estimate
                    continue
                }
                chain.append(j)
                last = times[j]
                missedTotal += missed
                missed = 0
                let total = (times[j] - times[start])
                let count = (total / estimate).rounded()
                if count >= 1 { estimate = total / count }
                expected = last + estimate
            }
            let slots = chain.count + missedTotal
            guard Double(missedTotal) <= maximumMissedFraction * Double(slots) else { continue }
            if chain.count >= minimumTrainPulses { for i in chain { used[i] = true } }
            if chain.count > best.count { best = chain }
        }
        return best
    }

    /// Index of the time nearest `t` in a sorted array.
    private func nearest(_ times: [Double], to t: Double) -> Int? {
        guard !times.isEmpty else { return nil }
        var lo = 0, hi = times.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(times[lo - 1] - t) < abs(times[lo] - t) { return lo - 1 }
        return lo
    }
}
