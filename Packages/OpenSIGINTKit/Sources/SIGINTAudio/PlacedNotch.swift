// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A notch the user put on a radio frequency: what lies inside its width is
/// taken out of what is heard.
public struct PlacedNotch: Identifiable, Equatable, Codable, Sendable {
    /// Hz. Below the narrowest, the filter would take seconds to settle.
    public static let widths: ClosedRange<Double> = 10 ... 20_000
    public static let defaultWidth = 120.0

    public var id: Int
    /// The middle, Hz.
    public var frequency: Double
    public var width: Double {
        didSet { width = Self.clamped(width) }
    }
    public var isOn: Bool

    public init(id: Int, frequency: Double, width: Double = PlacedNotch.defaultWidth, isOn: Bool = true) {
        self.id = id
        self.frequency = frequency
        self.width = Self.clamped(width)
        self.isOn = isOn
    }

    public var band: NotchBand { NotchBand(frequency: frequency, width: width) }

    private static func clamped(_ width: Double) -> Double {
        width.isFinite ? min(max(width, widths.lowerBound), widths.upperBound) : defaultWidth
    }
}

/// A stretch of spectrum to take out, Hz.
public struct NotchBand: Hashable, Sendable {
    public var frequency: Double
    public var width: Double

    public init(frequency: Double, width: Double) {
        self.frequency = frequency
        self.width = width
    }

    public var range: ClosedRange<Double> { (frequency - width / 2) ... (frequency + width / 2) }
}

/// Takes bands out of one channel's samples: each band is moved to 0 Hz,
/// run through a fourth-order Butterworth high-pass that cuts from half the
/// width on either side, and moved back. The rest keeps its level.
///
/// Not thread-safe: one per channel.
public final class NotchFilter {
    /// The bands nearest the channel's middle win when there are more.
    public static let mostBands = 12

    private var stages: [Stage] = []
    private var rate = 0.0

    public init() {}

    /// - Parameters:
    ///   - samples: interleaved IQ.
    ///   - center: the frequency at the samples' 0 Hz, on the bands' scale.
    public func process(_ samples: [Float], sampleRate: Double, center: Double, bands: [NotchBand]) -> [Float] {
        if sampleRate != rate {
            stages = []
            rate = sampleRate
        }
        let inside = Self.inside(bands, center: center, sampleRate: sampleRate)
        guard !inside.isEmpty, sampleRate > 0 else {
            stages = []
            return samples
        }
        follow(inside)
        var out = samples
        for i in stages.indices { stages[i].run(&out, offset: stages[i].band.frequency - center, rate: rate) }
        return out
    }

    static func inside(_ bands: [NotchBand], center: Double, sampleRate: Double) -> [NotchBand] {
        let near = bands.filter { (band: NotchBand) -> Bool in abs(band.frequency - center) < sampleRate / 2 && band.width > 0 }
        guard near.count > mostBands else { return near }
        return Array(near.sorted { abs($0.frequency - center) < abs($1.frequency - center) }.prefix(mostBands))
    }

    /// Keeps the filters of bands that stayed or moved a little (an edge
    /// being dragged), so they don't start over at every step.
    private func follow(_ bands: [NotchBand]) {
        guard bands != stages.map(\.band) else { return }
        var old = stages
        stages = bands.map { (band: NotchBand) -> Stage in
            let same = old.firstIndex { $0.band == band } ?? old.firstIndex { !bands.contains($0.band) && abs($0.band.frequency - band.frequency) < band.width }
            guard let same else { return Stage(band: band, rate: rate) }
            var stage = old.remove(at: same)
            stage.set(band, rate: rate)
            return stage
        }
    }

    private struct Stage {
        private(set) var band: NotchBand
        /// Turns done by the mixer, 0 to 1.
        private var phase = 0.0
        private var first = HighPass(), second = HighPass()

        init(band: NotchBand, rate: Double) {
            self.band = band
            set(band, rate: rate)
        }

        mutating func set(_ band: NotchBand, rate: Double) {
            self.band = band
            let cutoff = min(band.width / 2, 0.45 * rate)
            first.set(cutoff: cutoff, q: 0.541196100146197, rate: rate)
            second.set(cutoff: cutoff, q: 1.306562964876377, rate: rate)
        }

        mutating func run(_ samples: inout [Float], offset: Double, rate: Double) {
            let step = offset / rate
            let turn = 2 * Double.pi * step
            let stepRe = cos(turn), stepIm = sin(turn)
            let start = 2 * Double.pi * phase
            var re = cos(start), im = sin(start)
            let count = samples.count / 2
            samples.withUnsafeMutableBufferPointer { (x: inout UnsafeMutableBufferPointer<Float>) in
                for n in 0 ..< count {
                    let i = Double(x[2 * n]), q = Double(x[2 * n + 1])
                    let a = second.i(first.i(i * re + q * im)), b = second.q(first.q(q * re - i * im))
                    x[2 * n] = Float(a * re - b * im)
                    x[2 * n + 1] = Float(a * im + b * re)
                    let next = re * stepRe - im * stepIm
                    im = re * stepIm + im * stepRe
                    re = next
                }
            }
            phase = (phase + step * Double(count)).truncatingRemainder(dividingBy: 1)
        }
    }

    /// Second-order Butterworth section, for I and Q alike.
    private struct HighPass {
        private var b0 = 1.0, b1 = 0.0, a1 = 0.0, a2 = 0.0
        private var i1 = 0.0, i2 = 0.0, q1 = 0.0, q2 = 0.0

        mutating func set(cutoff: Double, q: Double, rate: Double) {
            let k = tan(Double.pi * cutoff / rate)
            b0 = 1 / (1 + k / q + k * k)
            b1 = -2 * b0
            a1 = 2 * (k * k - 1) * b0
            a2 = (1 - k / q + k * k) * b0
        }

        mutating func i(_ x: Double) -> Double {
            let y = b0 * x + i1
            i1 = b1 * x - a1 * y + i2
            i2 = b0 * x - a2 * y
            return y
        }

        mutating func q(_ x: Double) -> Double {
            let y = b0 * x + q1
            q1 = b1 * x - a1 * y + q2
            q2 = b0 * x - a2 * y
            return y
        }
    }
}
