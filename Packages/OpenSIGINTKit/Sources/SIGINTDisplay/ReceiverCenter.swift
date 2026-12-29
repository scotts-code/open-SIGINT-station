// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The receiver's center spike. A zero-IF receiver (the RSPduo with one
/// tuner, the HackRF) mixes the tuned frequency down to 0 Hz, and its own DC
/// offset and low-frequency noise pile up there: a line or small hump right
/// at the center that no antenna put there. It is marked on the display,
/// and left out of detections, carriers and peak searches, rather than
/// blanked: a real signal there still shows.
public enum ReceiverCenter {
    /// Half the width left out around the center. The RSPduo's residual
    /// hump measured about 1 to 2 kHz wide (2 MS/s, 14 MHz).
    public static let halfWidthHz = 1_500.0

    /// The frequencies treated as the receiver's own, around `center`.
    public static func zone(center: Double, halfWidth: Double = halfWidthHz) -> ClosedRange<Double> {
        (center - halfWidth) ... (center + halfWidth)
    }

    /// The spectrum with the bins in `zone` (always at least the bin holding
    /// its middle) replaced by the median of the bins just outside it, so the
    /// spike reads as noise to whatever looks at the copy. `spectrum` covers
    /// `span`, lowest frequency first, in equal bins. Unchanged when the
    /// zone is off the span.
    public static func masked(_ spectrum: [Float], span: ClosedRange<Double>, zone: ClosedRange<Double>) -> [Float] {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0, zone.upperBound >= span.lowerBound, zone.lowerBound <= span.upperBound else {
            return spectrum
        }
        let binWidth = width / Double(count)
        func bin(_ f: Double) -> Int { min(max(Int(((f - span.lowerBound) / binWidth).rounded(.down)), 0), count - 1) }
        let middle = bin((zone.lowerBound + zone.upperBound) / 2)
        let low = min(bin(zone.lowerBound), middle)
        let high = max(bin(zone.upperBound), middle)
        // Up to 8 bins on each side, outside the zone.
        var around: [Float] = []
        for index in max(low - 8, 0) ..< low where spectrum[index].isFinite { around.append(spectrum[index]) }
        if high + 1 < count {
            for index in (high + 1) ... min(high + 8, count - 1) where spectrum[index].isFinite { around.append(spectrum[index]) }
        }
        guard !around.isEmpty else { return spectrum }
        around.sort()
        let fill = around[around.count / 2]
        var result = spectrum
        for index in low ... high { result[index] = fill }
        return result
    }

    /// Where the mark's caption starts, in points from the left of a display
    /// `displayWidth` wide: just right of the zone, else just left of it,
    /// else inside it. It stays right of `leftMargin`, where the level
    /// labels are. Nil when the display is too narrow for it.
    public static func captionStart(zone: ClosedRange<Double>, captionWidth: Double, displayWidth: Double,
                                    leftMargin: Double = 40) -> Double? {
        let gap = 4.0
        let last = displayWidth - captionWidth - gap
        guard last >= leftMargin else { return nil }
        let right = zone.upperBound + gap
        if right <= last { return max(right, leftMargin) }
        let left = zone.lowerBound - gap - captionWidth
        if left >= leftMargin { return left }
        return min(max(zone.lowerBound + gap, leftMargin), last)
    }

    /// The span a line covers, from its center and sample rate.
    public static func span(center: Double?, sampleRate: Double) -> ClosedRange<Double> {
        let c = center ?? 0
        return (c - sampleRate / 2) ... (c + sampleRate / 2)
    }
}
