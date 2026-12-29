// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What a signal looks like on the spectrum for the mode it is heard in,
/// and so where the listening frequency belongs on it.
public enum SignalShape: Equatable, Sendable {
    /// A carrier (AM, CW): the VFO goes on its strongest point. With a
    /// maximum width, only a narrow peak counts (a CW tone, not a broadcast
    /// carrier with its sidebands mistaken for one).
    case carrier(maximumWidth: Double?)
    /// A block of energy centered on its carrier (NFM, WFM): the VFO goes
    /// to the middle of the occupied band. Narrower blocks don't count.
    case centered(minimumWidth: Double)
    /// Voice above a suppressed carrier (USB): the VFO goes
    /// `carrierOffset` below the low edge of the occupied band.
    case upperSideband(carrierOffset: Double)
    /// Voice below a suppressed carrier (LSB): `carrierOffset` above the
    /// high edge.
    case lowerSideband(carrierOffset: Double)
}

/// Finds where the listening frequency belongs on the signal near a point,
/// by the signal's shape for the mode (`SignalShape`), or nil when nothing
/// there looks like such a signal: callers then leave the VFO alone (or
/// where the user clicked) rather than jump somewhere odd.
public enum SignalSnap {
    /// The narrowest a sideband voice block may be, Hz; narrower energy is
    /// a carrier or a data tone, not speech.
    public static let minimumVoiceWidth = 600.0

    /// - Parameters:
    ///   - spectrum: dB, covering `span` lowest frequency first, in equal bins.
    ///   - frequency, tolerance: the signal must reach within `tolerance`
    ///     of `frequency`.
    public static func find(_ shape: SignalShape, in spectrum: [Float], span: ClosedRange<Double>,
                            near frequency: Double, tolerance: Double) -> Double? {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0, tolerance >= 0 else { return nil }
        let binWidth = width / Double(count)

        switch shape {
        case .carrier(let maximumWidth):
            guard let peak = PeakSnap.nearest(in: spectrum, span: span, near: frequency, tolerance: tolerance) else {
                return nil
            }
            if let maximumWidth {
                // Energy within 10 dB of the peak, counted over twice the
                // limit each side (counted, not followed, so ragged
                // sidebands still count): a tone is a few bins at most.
                let index = min(max(Int((peak - span.lowerBound) / binWidth), 0), count - 1)
                let floor = spectrum[index] - 10
                let reach = max(Int((2 * maximumWidth / binWidth).rounded(.up)), 2)
                let window = max(index - reach, 0) ... min(index + reach, count - 1)
                let measured = Double(window.filter { spectrum[$0] >= floor }.count) * binWidth
                // A bin wider than the limit can't tell: allow three bins.
                if measured > max(maximumWidth, 3 * binWidth) { return nil }
            }
            return peak

        case .centered(let minimumWidth):
            guard let block = occupied(spectrum, binWidth: binWidth, span: span, near: frequency,
                                       tolerance: tolerance, smoothing: minimumWidth / 4, bridge: minimumWidth / 4),
                  block.width >= max(minimumWidth, 2 * binWidth) else { return nil }
            return block.centroid

        case .upperSideband(let offset), .lowerSideband(let offset):
            guard let block = occupied(spectrum, binWidth: binWidth, span: span, near: frequency,
                                       tolerance: tolerance, smoothing: 150, bridge: 300),
                  block.width >= max(Self.minimumVoiceWidth, 3 * binWidth) else { return nil }
            if case .upperSideband = shape { return block.low - offset }
            return block.high + offset
        }
    }

    /// An occupied band: its edges, width and power-weighted middle, Hz.
    struct Block {
        var low: Double
        var high: Double
        var centroid: Double
        var width: Double { high - low }
    }

    /// The strongest stretch of spectrum standing at least `prominenceDB`
    /// over the noise (the median) after smoothing over `smoothing` Hz,
    /// with gaps up to `bridge` Hz joined, among those reaching within
    /// `tolerance` of `frequency`.
    static func occupied(_ spectrum: [Float], binWidth: Double, span: ClosedRange<Double>, near frequency: Double,
                         tolerance: Double, smoothing: Double, bridge: Double,
                         prominenceDB: Float = 6) -> Block? {
        let count = spectrum.count
        // No smoothing when bins are already wider than the window.
        let half = max(Int((smoothing / binWidth / 2).rounded()), 0)
        // Moving average in dB over 2 * half + 1 bins (a running sum).
        var smoothed = [Float](repeating: 0, count: count)
        var sum: Float = 0
        var inWindow = 0
        var finite = spectrum.map { $0.isFinite ? $0 : -300 }
        for k in 0 ..< min(half, count) { sum += finite[k]; inWindow += 1 }
        for i in 0 ..< count {
            let entering = i + half
            if entering < count { sum += finite[entering]; inWindow += 1 }
            let leaving = i - half - 1
            if leaving >= 0 { sum -= finite[leaving]; inWindow -= 1 }
            smoothed[i] = sum / Float(max(inWindow, 1))
        }
        finite.removeAll()
        let sorted = smoothed.sorted()
        let noise = sorted[count / 2]
        let threshold = noise + prominenceDB

        // Runs above the threshold, short gaps joined.
        let gap = Int((bridge / binWidth).rounded(.down))
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        var lastAbove = -1
        for i in 0 ..< count {
            if smoothed[i] >= threshold {
                if let s = start, i - lastAbove - 1 > gap {
                    runs.append(s ... lastAbove)
                    start = i
                } else if start == nil {
                    start = i
                }
                lastAbove = i
            }
        }
        if let s = start { runs.append(s ... lastAbove) }

        func edgeHz(_ bin: Int) -> Double { span.lowerBound + Double(bin) * binWidth }
        let reachLow = frequency - tolerance
        let reachHigh = frequency + tolerance
        let near = runs.filter { edgeHz($0.upperBound + 1) >= reachLow && edgeHz($0.lowerBound) <= reachHigh }
        guard let best = near.max(by: { a, b in
            (smoothed[a].max() ?? -300) < (smoothed[b].max() ?? -300)
        }) else { return nil }

        var weight = 0.0
        var moment = 0.0
        for i in best {
            let power = spectrum[i].isFinite ? pow(10, Double(spectrum[i]) / 10) : 0
            weight += power
            moment += power * (span.lowerBound + (Double(i) + 0.5) * binWidth)
        }
        let low = edgeHz(best.lowerBound)
        let high = edgeHz(best.upperBound + 1)
        return Block(low: low, high: high, centroid: weight > 0 ? moment / weight : (low + high) / 2)
    }
}
