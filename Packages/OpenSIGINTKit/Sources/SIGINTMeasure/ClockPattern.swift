// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A rule for false lines a receiver makes from its own clock: a multiple of
/// the tuning oscillator picks up every multiple of the clock. Confirmed at
/// one tuning, it gives the place of the others.
public struct ClockPattern: Sendable, Equatable, Codable, Hashable, Identifiable {
    /// As in `TuningResponse`: how many times the center's own move the
    /// line's distance from it changes.
    public var multiple: Int
    public var clockHz: Double
    /// Receiver centers the rule is used at, hertz: the stretch the tuning
    /// oscillator covers in the same way as where it was confirmed.
    public var lowestCenter: Double
    public var highestCenter: Double
    /// The line it was confirmed on and the receiver's center then, hertz.
    public var confirmedFrequency: Double
    public var confirmedCenter: Double

    public var id: String { "\(multiple) \(clockHz) \(lowestCenter)" }

    public init(multiple: Int, clockHz: Double, centers: Range<Double>, confirmedFrequency: Double, confirmedCenter: Double) {
        self.multiple = multiple
        self.clockHz = clockHz
        lowestCenter = centers.lowerBound
        highestCenter = centers.upperBound
        self.confirmedFrequency = confirmedFrequency
        self.confirmedCenter = confirmedCenter
    }

    public struct Line: Sendable, Equatable {
        /// Where the line shows, hertz.
        public var frequency: Double
        /// The multiple of the clock behind it.
        public var clockMultiple: Int
    }

    /// Where the rule puts lines within `halfWidth` of a center.
    public func lines(center: Double, halfWidth: Double) -> [Line] {
        guard abs(multiple) >= 2, clockHz > 0, halfWidth > 0, center >= lowestCenter, center < highestCenter else { return [] }
        let side = multiple > 0 ? 1.0 : -1.0
        let picked = Double(abs(multiple)) * center
        let first = max((picked - halfWidth) / clockHz, 1).rounded(.up), last = ((picked + halfWidth) / clockHz).rounded(.down)
        // A clock slower than the view would mark everything.
        guard first <= last, last - first < 50 else { return [] }
        return (Int(first) ... Int(last)).map { n in Line(frequency: center + side * (picked - Double(n) * clockHz), clockMultiple: n) }
            .sorted { $0.frequency < $1.frequency }
    }
}
