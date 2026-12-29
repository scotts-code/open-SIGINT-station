// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Finds the signal a click was aimed at, so the VFO can land on its
/// carrier rather than a few hundred hertz off.
public enum PeakSnap {
    /// The frequency of the strongest bin within `tolerance` of `frequency`,
    /// refined between bins with a parabola through the peak and its
    /// neighbors, or nil when nothing there stands at least
    /// `prominenceDB` above the spectrum's noise (its median).
    ///
    /// `spectrum` covers `span`, lowest frequency first, in equal bins.
    public static func nearest(in spectrum: [Float], span: ClosedRange<Double>, near frequency: Double,
                               tolerance: Double, prominenceDB: Float = 10) -> Double? {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0, tolerance >= 0 else { return nil }
        let binWidth = width / Double(count)
        func bin(_ f: Double) -> Int { Int(((f - span.lowerBound) / binWidth).rounded(.down)) }
        let low = max(bin(frequency - tolerance), 0)
        let high = min(bin(frequency + tolerance), count - 1)
        guard low <= high else { return nil }

        var best = low
        for index in low ... high where spectrum[index] > spectrum[best] { best = index }
        let finite = spectrum.filter(\.isFinite).sorted()
        guard !finite.isEmpty, spectrum[best].isFinite else { return nil }
        let noise = finite[finite.count / 2]
        guard spectrum[best] - noise >= prominenceDB else { return nil }

        var offset = 0.0
        if best > 0, best < count - 1 {
            let a = Double(spectrum[best - 1]), b = Double(spectrum[best]), c = Double(spectrum[best + 1])
            let denominator = a - 2 * b + c
            if denominator < 0 { offset = min(max(0.5 * (a - c) / denominator, -0.5), 0.5) }
        }
        return span.lowerBound + (Double(best) + 0.5 + offset) * binWidth
    }
}
