// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A histogram of time-of-arrival differences, the basic tool of PRI
/// analysis.
///
/// The level-c difference of a sorted TOA list is t[i + c] - t[i]. For a
/// pulse train with a constant PRI, every level-1 difference falls on the
/// PRI; for several interleaved trains, the PRIs show up at low levels and
/// their sums at higher ones.
///
/// - CDIF (cumulative difference histogram) adds levels 1...c together
///   (Mardia, "New techniques for the deinterleaving of repetitive sequences",
///   IEE Proc. F 136(4), 1989).
/// - SDIF (sequential difference histogram) uses level c alone, which avoids
///   the build-up of harmonics, and compares it with a threshold that falls
///   with the interval (Milojevic and Popovic, "Improved algorithm for the
///   deinterleaving of radar pulses", IEE Proc. F 139(1), 1992).
public struct DifferenceHistogram: Sendable, Equatable {
    /// Width of each bin, seconds.
    public let binWidth: Double
    /// counts[k] covers [k binWidth, (k + 1) binWidth).
    public private(set) var counts: [Int]
    /// Sum of the differences that fell in each bin, to refine peak positions
    /// below the bin width.
    public private(set) var sums: [Double]
    /// Number of pulses the histogram was built from.
    public let pulseCount: Int
    /// The highest level included.
    public let level: Int

    public var binCount: Int { counts.count }

    /// Center of bin `index`, seconds.
    public func center(of index: Int) -> Double { (Double(index) + 0.5) * binWidth }

    /// Builds the histogram of levels `levels` (for example 1...1 for SDIF at
    /// level 1, 1...3 for CDIF up to level 3) of sorted TOAs, over intervals
    /// up to `maxInterval`.
    public init(toas: [Double], levels: ClosedRange<Int>, binWidth: Double, maxInterval: Double) {
        precondition(binWidth > 0 && maxInterval > 0 && levels.lowerBound >= 1)
        self.binWidth = binWidth
        pulseCount = toas.count
        level = levels.upperBound
        let bins = max(1, Int((maxInterval / binWidth).rounded(.up)))
        counts = [Int](repeating: 0, count: bins)
        sums = [Double](repeating: 0, count: bins)
        for c in levels where c < toas.count {
            for i in 0 ..< (toas.count - c) {
                let d = toas[i + c] - toas[i]
                guard d >= 0, d < maxInterval else { continue }
                let k = Int(d / binWidth)
                counts[k] += 1
                sums[k] += d
            }
        }
    }

    public static func sdif(toas: [Double], level: Int, binWidth: Double, maxInterval: Double) -> DifferenceHistogram {
        DifferenceHistogram(toas: toas, levels: level ... level, binWidth: binWidth, maxInterval: maxInterval)
    }

    public static func cdif(toas: [Double], upToLevel level: Int, binWidth: Double, maxInterval: Double) -> DifferenceHistogram {
        DifferenceHistogram(toas: toas, levels: 1 ... level, binWidth: binWidth, maxInterval: maxInterval)
    }

    /// The SDIF detection threshold T(tau) = x (E - c) exp(-tau / (k N)), with
    /// E pulses, level c, N bins and tau the bin index (Milojevic and Popovic
    /// 1992, eq. 3). They choose x and k by experiment; the defaults here
    /// were tuned on synthetic trains in the tests.
    public func threshold(at index: Int, x: Double = 0.3, k: Double = 0.4) -> Double {
        x * Double(max(pulseCount - level, 0)) * exp(-Double(index) / (k * Double(binCount)))
    }

    /// A histogram peak: a run of adjacent bins above threshold.
    public struct Peak: Sendable, Equatable {
        /// Count-weighted mean difference in the peak, seconds.
        public var interval: Double
        public var count: Int
        /// Half the width of the run of bins, seconds.
        public var halfWidth: Double
    }

    /// Peaks whose bins exceed `max(threshold(at:), minimumCount)`, lowest
    /// interval first. Adjacent bins above threshold form one peak, which
    /// keeps a jittered PRI as one peak.
    public func peaks(x: Double = 0.3, k: Double = 0.4, minimumCount: Int = 2) -> [Peak] {
        var result: [Peak] = []
        var i = 0
        while i < binCount {
            guard counts[i] >= minimumCount, Double(counts[i]) > threshold(at: i, x: x, k: k) else {
                i += 1
                continue
            }
            var j = i
            var n = 0
            var s = 0.0
            while j < binCount, counts[j] >= 1, Double(counts[j]) > threshold(at: j, x: x, k: k) * 0.5 || j == i {
                n += counts[j]
                s += sums[j]
                j += 1
            }
            result.append(Peak(interval: s / Double(n), count: n, halfWidth: Double(j - i) * binWidth / 2))
            i = j
        }
        return result
    }
}
