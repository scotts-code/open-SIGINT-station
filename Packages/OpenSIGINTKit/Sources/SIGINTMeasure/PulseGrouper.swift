// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Sorts pulses into emitters ("deinterleaving"), as the requirements'
/// analysis pipeline describes: first cluster on the stable parameters
/// (carrier frequency, then pulse width), then separate trains inside each
/// cluster by their PRI (`PRIDeinterleaver`).
///
/// Clustering is single-linkage on one parameter at a time: sort the
/// pulses by the parameter and cut wherever two neighbours differ by more
/// than the tolerance. It is simple, deterministic and easy to explain,
/// which matters more here than handling every case. Known limits:
/// frequency-agile emitters split into one group per frequency, and two
/// emitters that share frequency, pulse width and PRI cannot be told apart
/// without angle of arrival.
public struct PulseGrouper: Sendable {
    /// Frequency tolerance: this many combined standard uncertainties of two
    /// neighbouring pulses' frequencies, plus `frequencyFloorHz`.
    public var frequencySigmas: Double = 5
    public var frequencyFloorHz: Double = 0
    /// Share of a pulse's intrapulse sweep (chirp rate times width) taken
    /// as the uncertainty of its mean frequency.
    public var chirpShare: Double = 0.02
    /// Pulse-width tolerance: this fraction of the width, plus this many
    /// combined standard uncertainties.
    public var widthFraction: Double = 0.15
    public var widthSigmas: Double = 5
    /// Histogram bin, in decades, for splitting a width cluster at its modes.
    public var widthModeBin: Double = 0.02
    public var deinterleaver = PRIDeinterleaver()
    public var priAnalyzer = PRIAnalyzer()
    /// A cluster reading as jitter is kept whole only up to this jitter;
    /// two interleaved trains can also look like a wide jitter.
    public var maximumWholeJitterPercent = 15.0

    public init() {}

    /// One emitter's pulses.
    public struct Group: Sendable, Equatable {
        /// Indices into the input array, in time order.
        public var pulses: [Int]
        /// How the group was formed, for the report.
        public var basis: String
    }

    public func group(_ pulses: [PulseDescriptor], accuracy: some AccuracyModeling) -> [Group] {
        guard !pulses.isEmpty else { return [] }
        // Per-pulse frequency uncertainty: the model's (noise) term, the
        // scatter of the pulse's own segment frequencies about its fit, and
        // for a chirped pulse a share of its sweep (the mean frequency of a
        // chirp moves with where its edges are cut).
        let fu = pulses.map { p in
            let model = accuracy.frequency(atHz: p.frequency, snrDB: p.snrDB,
                                           samples: max(2, Int(p.pulseWidth * accuracy.sampleRate))).standard ?? accuracy.sampleRate
            let residual = p.frequencyResidual
            let chirp = chirpShare * abs(p.chirpRate * p.pulseWidth)
            return quadratureSum(quadratureSum(model, residual), chirp)
        }
        let wu = pulses.map { p in
            accuracy.pulseWidth(p.pulseWidth, snrDB: p.snrDB, riseTime: p.riseTime).standard
                ?? 1 / accuracy.sampleRate
        }
        let byFrequency = split(Array(pulses.indices), key: { pulses[$0].frequency }) { a, b in
            frequencySigmas * quadratureSum(fu[a], fu[b]) + frequencyFloorHz
        }
        var groups: [Group] = []
        for fGroup in byFrequency {
            let byWidth = split(fGroup, key: { pulses[$0].pulseWidth }) { a, b in
                widthFraction * max(pulses[a].pulseWidth, pulses[b].pulseWidth) + widthSigmas * quadratureSum(wu[a], wu[b])
            }.flatMap { splitWidthModes($0, pulses: pulses) }
            // Width sub-clusters with no pulse train in them (bursts of varying
            // length) are put back together: width only separates emitters
            // when it is a stable parameter.
            var loose: [Int] = []
            for cluster in byWidth {
                let ordered = cluster.sorted { pulses[$0].timeOfArrival < pulses[$1].timeOfArrival }
                let toas = ordered.map { pulses[$0].timeOfArrival }
                let snr = PRIAnalyzer.median(ordered.map { pulses[$0].snrDB })
                let edge = accuracy.timeOfArrival(snrDB: snr, riseTime: nil).standard ?? 1 / accuracy.sampleRate
                let tolerance = 4 * 2.0.squareRoot() * edge + 1 / accuracy.sampleRate
                // One radar's PRI pattern (a dwell switch, a stagger, jitter)
                // looks like several trains to the deinterleaver; when the
                // whole cluster already reads as one pattern, keep it whole.
                if ordered.count >= deinterleaver.minimumTrainPulses {
                    let pri = priAnalyzer.analyze(toas: toas, snrDB: snr, riseTime: nil, accuracy: accuracy)
                    if Self.isSingleEmitter(pri, maximumJitterPercent: maximumWholeJitterPercent) {
                        groups.append(Group(pulses: ordered, basis: "frequency and pulse width (one \(pri.pattern.rawValue) PRI pattern)"))
                        continue
                    }
                }
                let separated = deinterleaver.separate(toas: toas, tolerance: tolerance)
                if separated.trains.isEmpty {
                    loose += ordered
                    continue
                }
                if separated.trains.count == 1 {
                    groups.append(Group(pulses: ordered, basis: "frequency and pulse width"))
                    continue
                }
                for train in separated.trains {
                    groups.append(Group(pulses: train.map { ordered[$0] }, basis: "frequency, pulse width and PRI"))
                }
                if separated.unassigned.count >= 3 {
                    groups.append(Group(pulses: separated.unassigned.map { ordered[$0] },
                                        basis: "frequency and pulse width; pulses left after PRI separation"))
                }
            }
            if !loose.isEmpty {
                groups.append(Group(pulses: loose.sorted { pulses[$0].timeOfArrival < pulses[$1].timeOfArrival },
                                    basis: "frequency (no stable pulse width or PRI)"))
            }
        }
        return groups.sorted { pulses[$0.pulses[0]].timeOfArrival < pulses[$1.pulses[0]].timeOfArrival }
    }

    /// True when a PRI analysis explains a cluster as one emitter.
    static func isSingleEmitter(_ pri: PRIAnalysis, maximumJitterPercent: Double) -> Bool {
        switch pri.pattern {
        case .constant, .stagger, .dwellSwitch, .sliding: return true
        case .jitter: return (pri.jitterPercent.value?.value ?? .infinity) <= maximumJitterPercent
        case .irregular: return false
        }
    }

    /// Splits a width cluster between its modes: single linkage chains two
    /// widths together through a scatter of odd pulses in between (broken
    /// pieces of coded pulses, collisions), so cut the histogram of log
    /// width (bins of `widthModeBin` decades, smoothed over three) at
    /// valleys under a fifth of the lower neighbouring peak.
    func splitWidthModes(_ cluster: [Int], pulses: [PulseDescriptor]) -> [[Int]] {
        guard cluster.count >= 20 else { return [cluster] }
        let logs = cluster.map { log10(max(pulses[$0].pulseWidth, 1e-12)) }
        let lo = logs.min()!, hi = logs.max()!
        let bins = Int(((hi - lo) / widthModeBin).rounded(.up)) + 1
        guard bins >= 5 else { return [cluster] }
        var histogram = [Double](repeating: 0, count: bins)
        for l in logs { histogram[min(bins - 1, Int((l - lo) / widthModeBin))] += 1 }
        let smooth = histogram.indices.map { k in
            let a = max(0, k - 1), b = min(bins - 1, k + 1)
            return histogram[a ... b].reduce(0, +) / Double(b - a + 1)
        }
        let pieces = Statistics.splitAtValleys(0 ... bins - 1, profile: smooth, fraction: 0.2)
        guard pieces.count > 1 else { return [cluster] }
        var out = [[Int]](repeating: [], count: pieces.count)
        for (i, l) in zip(cluster, logs) {
            let k = min(bins - 1, Int((l - lo) / widthModeBin))
            out[pieces.firstIndex { $0.contains(k) } ?? 0].append(i)
        }
        return out.filter { !$0.isEmpty }
    }

    /// Single-linkage split of `indices` on `key`.
    private func split(_ indices: [Int], key: (Int) -> Double, tolerance: (Int, Int) -> Double) -> [[Int]] {
        let sorted = indices.sorted { key($0) < key($1) }
        var result: [[Int]] = []
        for i in sorted {
            if let last = result.last?.last, key(i) - key(last) <= tolerance(last, i) {
                result[result.count - 1].append(i)
            } else {
                result.append([i])
            }
        }
        return result
    }
}
