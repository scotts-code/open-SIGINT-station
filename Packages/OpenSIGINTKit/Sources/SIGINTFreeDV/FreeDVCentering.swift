// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Finds the middle of a RADE signal from the shape of its spectrum. The V2
/// receiver has to be within about 30 Hz: 60 Hz or more off, it can lock on and
/// give garbled speech. People click signals much less closely than that.
struct FreeDVCentering {
    struct Fit: Equatable {
        /// The middle of the signal, Hz.
        var centerHz: Double
        /// How well the shape fits, up to 1.
        var score: Double
    }

    static let size = 512
    static let binHz = FreeDVReceiver.inputRate / Double(size)
    /// Seconds the average looks back over.
    static let memory = 2.0
    /// Seconds heard before there is anything to say.
    static let least = 1.0
    /// Where the middle may be: from a click on the signal itself (0 Hz) to a
    /// dial set for upper sideband (1500 Hz), and some to spare.
    static let range = -600.0 ... 2_600.0

    private var average = [Double](repeating: 0, count: size)
    private var weight = 0.0
    private var heard = 0.0
    private var waiting: [Float] = []

    mutating func add(_ iq: [Float]) {
        waiting += iq
        let hop = Self.size / 2
        let frames = (waiting.count / 2 - Self.size) / hop + 1
        guard waiting.count / 2 >= Self.size, frames > 0 else { return }
        var rows = [Float](repeating: 0, count: frames * Self.size)
        guard dsp_spectrogram(waiting, waiting.count / 2, Int32(Self.size), Int32(hop), &rows, Int32(frames)) > 0 else { return }
        let keep = exp(-Double(hop) / FreeDVReceiver.inputRate / Self.memory)
        for frame in 0 ..< frames {
            for bin in 0 ..< Self.size { average[bin] = keep * average[bin] + Double(rows[frame * Self.size + bin]) }
            weight = keep * weight + 1
        }
        heard += Double(frames * hop) / FreeDVReceiver.inputRate
        waiting.removeFirst(2 * frames * hop)
    }

    /// The best place for a signal of `version`; nil while too little was heard.
    func fit(_ version: FreeDVVersion) -> Fit? {
        guard heard >= Self.least, weight > 0 else { return nil }
        let heights = average.map { ($0 / weight).squareRoot() }
        let shape = version == .v2 ? Self.v2Shape : Self.v1Shape
        let middle = Double(shape.count - 1) / 2
        let half = (middle - 1) * Self.binHz
        var best: Fit?
        for center in stride(from: Self.range.lowerBound, through: Self.range.upperBound, by: 5) {
            let first = Int(((center - half) / Self.binHz).rounded(.up)) + Self.size / 2
            let last = Int(((center + half) / Self.binHz).rounded(.down)) + Self.size / 2
            guard first >= 0, last < Self.size else { continue }
            // The correlation of the two outlines, whatever their levels.
            var n = 0.0, a = 0.0, b = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
            for bin in first ... last {
                let at = (Double(bin - Self.size / 2) * Self.binHz - center) / Self.binHz + middle
                let left = min(max(Int(at), 0), shape.count - 2)
                let x = shape[left] + (at - Double(left)) * (shape[left + 1] - shape[left]), y = heights[bin]
                n += 1; a += x; b += y; aa += x * x; bb += y * y; ab += x * y
            }
            let spread = ((aa - a * a / n) * (bb - b * b / n)).squareRoot()
            guard spread > 0, spread.isFinite else { continue }
            let score = (ab - a * b / n) / spread
            if score > best?.score ?? 0 { best = Fit(centerHz: center, score: score) }
        }
        return best
    }

    /// V1's outline: 30 carriers 50 Hz apart at one level, each on for 24 ms.
    static let v1Shape: [Double] = {
        let bins = 151
        return (0 ..< bins).map { bin in
            let f = (Double(bin) - Double(bins - 1) / 2) * binHz
            let power = (0 ..< 30).reduce(0.0) { sum, carrier in
                let x = Double.pi * (f - (Double(carrier) - 14.5) * 50) * 0.024
                return sum + (abs(x) < 1e-9 ? 1 : pow(sin(x) / x, 2))
            }
            return power.squareRoot()
        }
    }()

    /// V2's outline, measured on signals made with the library: its network
    /// puts more power in the middle carriers. Height per bin, from 718.75 Hz
    /// below the middle to 718.75 Hz above it.
    static let v2Shape: [Double] = [
        0, 0, 0, 0, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.02, 0.02, 0.03,
        0.03, 0.04, 0.07, 0.12, 0.14, 0.13, 0.13, 0.19, 0.23, 0.21, 0.22, 0.37, 0.38, 0.36,
        0.33, 0.42, 0.59, 0.45, 0.43, 0.57, 0.67, 0.71, 0.54, 0.65, 0.84, 0.66, 0.58, 0.87,
        0.83, 0.83, 0.69, 0.74, 0.81, 0.59, 0.49, 0.63, 0.7, 0.7, 0.55, 0.67, 0.97, 0.7,
        0.6, 0.72, 0.74, 0.75, 0.5, 0.53, 0.67, 0.49, 0.38, 0.44, 0.43, 0.43, 0.26, 0.25,
        0.28, 0.21, 0.14, 0.07, 0.06, 0.06, 0.04, 0.04, 0.04, 0.03, 0.02, 0.03, 0.02, 0.02,
        0.02, 0.02, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0,
    ]
}
