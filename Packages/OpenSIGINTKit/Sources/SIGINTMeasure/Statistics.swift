// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Small descriptive statistics used across the measurement code.
public enum Statistics {
    public static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    public static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }

    /// Sample standard deviation (n - 1 in the denominator).
    public static func standardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        return (values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count - 1)).squareRoot()
    }

    /// Standard error of the mean: s / sqrt(n).
    public static func standardError(_ values: [Double]) -> Double {
        values.count > 1 ? standardDeviation(values) / Double(values.count).squareRoot() : 0
    }

    /// The indices of the values that agree with the rest: within five
    /// robust standard deviations (from the median absolute deviation), or
    /// `floor` if that is more, of the median. All of them when more than a
    /// quarter disagree, since the values then have no one center.
    public static func agreeing(_ values: [Double], floor: Double) -> [Int] {
        let middle = median(values)
        let deviations = values.map { abs($0 - middle) }
        let limit = max(5 * 1.4826 * median(deviations), floor)
        let kept = values.indices.filter { deviations[$0] <= limit }
        return 4 * kept.count >= 3 * values.count ? kept : Array(values.indices)
    }

    /// Splits `run` wherever the profile between two peaks dips below
    /// `fraction` of the lower peak.
    public static func splitAtValleys(_ run: ClosedRange<Int>, profile: [Double], fraction: Double) -> [ClosedRange<Int>] {
        guard run.count >= 3 else { return [run] }
        var cuts: [Int] = []
        var peak = profile[run.lowerBound]
        var valley = (bin: run.lowerBound, value: profile[run.lowerBound])
        var seenValley = false
        for k in run.dropFirst() {
            let v = profile[k]
            if seenValley {
                if v < valley.value {
                    valley = (k, v)
                } else if valley.value < fraction * min(peak, v) {
                    // Rising out of a deep valley past the threshold: cut there.
                    cuts.append(valley.bin)
                    peak = v
                    seenValley = false
                } else if v > peak {
                    // The dip was shallow; this is the same peak.
                    peak = v
                    seenValley = false
                }
            } else if v >= peak {
                peak = v
            } else {
                seenValley = true
                valley = (k, v)
            }
        }
        var out: [ClosedRange<Int>] = []
        var lo = run.lowerBound
        for c in cuts where c > lo && c < run.upperBound {
            out.append(lo ... c)
            lo = c + 1
        }
        out.append(lo ... run.upperBound)
        return out
    }
}
