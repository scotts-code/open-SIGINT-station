// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Averages short spectra of a source whose rate wanders, such as an LED
/// light's supply, without blurring its lines.
///
/// Every line of such a source is a multiple of one rate, so all of them
/// move by the same share of their frequency. That share is found for each
/// moment by comparing it with the others, and taken out before averaging.
/// A line that keeps its frequency blurs instead: the plain average has it.
public struct SpectrumStraightener: Sendable {
    /// Largest wander looked for, as a share of the frequency.
    static let largestWander = 1.2e-3
    /// Most a source wanders from one frame to the next.
    static let largestStep = 1e-3
    /// Above this the lines would move by more than their spacing.
    static let highestFrequency = 32e6
    /// Height above the floor up to which a bin counts, dB: a strong line
    /// must not decide alone.
    private static let highest: Float = 25

    public let range: ClosedRange<Double>
    private var frames: [[Float]] = []
    private var lowest = 0.0
    private var width = 0.0

    /// - Parameter range: the part of the spectrum inside the filters, hertz.
    public init?(range: ClosedRange<Double>) {
        guard range.lowerBound > 0, range.upperBound <= Self.highestFrequency else { return nil }
        self.range = range
    }

    /// Adds the spectrum of one moment: about 10 ms, as an LED light's lines
    /// move by more than their width in 20.
    public mutating func add(_ spectrum: AveragedSpectrum) {
        let first = Int(max(spectrum.bin(of: range.lowerBound).rounded(.up), 0))
        let last = Int(min(spectrum.bin(of: range.upperBound).rounded(.down), Double(spectrum.levelsDB.count - 1)))
        guard last - first >= 1_024, frames.isEmpty || frames[0].count == last - first + 1 else { return }
        lowest = spectrum.frequency(ofBin: Double(first))
        width = spectrum.binWidth
        frames.append(Array(spectrum.levelsDB[first ... last]))
    }

    /// The average with the wander taken out. Nil when nothing wanders
    /// enough to blur.
    public func straightened() -> AveragedSpectrum? {
        guard frames.count >= 8, let wander = wander() else { return nil }
        let count = frames[0].count
        var sum = [Double](repeating: 0, count: count), added = [Double](repeating: 0, count: count)
        for (frame, share) in zip(frames, wander) {
            for i in 0 ..< count {
                let place = self.place(i, scaledBy: share)
                let j = Int(place.rounded(.down))
                guard j >= 0, j + 1 < count else { continue }
                let part = place - Double(j)
                sum[i] += (1 - part) * pow(10, Double(frame[j]) / 10) + part * pow(10, Double(frame[j + 1]) / 10)
                added[i] += 1
            }
        }
        var levels = [Float](repeating: -300, count: count)
        for i in 0 ..< count where added[i] > 0 { levels[i] = Float(10 * log10(max(sum[i] / added[i], 1e-30))) }
        // The very edges were not seen all the time.
        return AveragedSpectrum(levelsDB: levels, lowestFrequency: lowest, binWidth: width, averages: frames.count)
    }

    /// Bin that a line at bin `i` of the average has in a frame whose
    /// frequencies are higher by `share`.
    private func place(_ i: Int, scaledBy share: Double) -> Double {
        Double(i) + (lowest / width + Double(i)) * share
    }

    /// Each frame's frequencies against the average of all, as a share. Nil
    /// when nothing wanders together.
    func wander() -> [Double]? {
        let peaks = peaks()
        let count = frames[0].count
        let step = width / range.upperBound
        var out = [Double](repeating: 0, count: frames.count)

        /// Adds a frame's peaks, moved back by its wander, `times` over.
        func put(_ t: Int, into sum: inout [Float], times: Float = 1) {
            for (bin, height) in peaks[t] {
                let j = Int(place(bin, scaledBy: -out[t]).rounded())
                if j >= 0, j < count { sum[j] += times * height }
            }
        }
        /// Best wander of a frame against the sum of others.
        func best(_ t: Int, _ sum: [Float], near: Double, within reach: Double) -> Double {
            let mean = sum.reduce(0, +) / Float(count)
            var smooth = [Float](repeating: 0, count: count)
            for i in 1 ..< count - 1 { smooth[i] = 0.25 * sum[i - 1] + 0.5 * sum[i] + 0.25 * sum[i + 1] - mean }
            var best = (share: near, match: -Float.infinity)
            var share = max(near - reach, -Self.largestWander)
            while share <= min(near + reach, Self.largestWander) {
                var match: Float = 0
                for (bin, height) in peaks[t] {
                    let j = Int(place(bin, scaledBy: -share).rounded())
                    if j >= 0, j < count { match += height * smooth[j] }
                }
                if match > best.match { best = (share, match) }
                share += step
            }
            return best.share
        }

        // From the middle outwards, each next to one already known.
        let middle = frames.count / 2
        var sum = [Float](repeating: 0, count: count)
        put(middle, into: &sum)
        for distance in 1 ..< frames.count {
            for (t, known) in [(middle - distance, middle - distance + 1), (middle + distance, middle + distance - 1)] where frames.indices.contains(t) {
                out[t] = best(t, sum, near: out[known], within: Self.largestStep)
                put(t, into: &sum)
            }
        }
        // Then each against all the others.
        for t in frames.indices {
            put(t, into: &sum, times: -1)
            out[t] = best(t, sum, near: out[t], within: Self.largestStep)
            put(t, into: &sum)
        }
        /// What the frames have in the same bins, against what each has alone.
        func shared(_ sum: [Float]) -> Double {
            let mean = Double(sum.reduce(0, +)) / Double(count)
            var alone = 0.0, together = 0.0
            for frame in peaks { for peak in frame { alone += Double(peak.height * peak.height) } }
            for value in sum { together += (Double(value) - mean) * (Double(value) - mean) }
            return (together - alone) / max(alone, 1)
        }
        let aligned = shared(sum)
        let mean = out.reduce(0, +) / Double(out.count)
        let found = out.map { $0 - mean }
        out = [Double](repeating: 0, count: frames.count)
        sum = [Float](repeating: 0, count: count)
        for t in frames.indices { put(t, into: &sum) }
        // Measured: 11 to 30 for lights, 0.07 at most for noise, and no
        // gain for lines that keep still.
        return aligned > 0.5 && aligned > 1.5 * shared(sum) ? found : nil
    }

    /// What stands out in each frame: bins with their height, dB.
    private func peaks() -> [[(bin: Int, height: Float)]] {
        let count = frames[0].count
        let block = 128
        let excess: [[Float]] = frames.map { frame in
            let floors = stride(from: 0, to: count, by: block).map { start -> Float in
                let part = frame[start ..< min(start + block, count)].sorted()
                return part[part.count / 2]
            }
            return frame.indices.map { min(max(frame[$0] - floors[$0 / block], 0), Self.highest) }
        }
        var out = [[(bin: Int, height: Float)]](repeating: [], count: frames.count)
        var column = [Float](repeating: 0, count: frames.count)
        for i in 0 ..< count {
            for t in frames.indices { column[t] = excess[t][i] }
            let steady = column.sorted()[frames.count / 2]
            // A station or a line that stays where it is.
            guard steady < 10 else { continue }
            for t in frames.indices where column[t] > steady + 4 { out[t].append((i, column[t])) }
        }
        return out
    }
}
