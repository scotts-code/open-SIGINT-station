// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// The part of the captured span that is on screen: zoom and pan.
///
/// Frequencies are absolute (hertz) when the capture's center is known and
/// relative to the center otherwise, as in `IQBlock.centerFrequency`.
public struct FrequencyViewport: Equatable, Sendable {
    /// The whole captured span.
    public private(set) var span: ClosedRange<Double>
    /// The visible part of it.
    public private(set) var visible: ClosedRange<Double>
    /// Narrowest view, in hertz, so zoom stops at a few FFT bins.
    public var minimumWidth: Double

    public init(centerFrequency: Double, sampleRate: Double, minimumWidth: Double = 100) {
        let half = sampleRate / 2
        span = (centerFrequency - half) ... (centerFrequency + half)
        visible = span
        self.minimumWidth = max(minimumWidth, 1e-9)
    }

    public var visibleWidth: Double { visible.upperBound - visible.lowerBound }
    public var spanWidth: Double { span.upperBound - span.lowerBound }
    public var zoomFactor: Double { spanWidth / visibleWidth }

    /// Follows a retune or sample-rate change, keeping the same zoom and the
    /// same offset from the center where possible.
    public mutating func setCapture(centerFrequency: Double, sampleRate: Double) {
        let oldSpanCenter = (span.lowerBound + span.upperBound) / 2
        let offset = (visible.lowerBound + visible.upperBound) / 2 - oldSpanCenter
        let zoom = zoomFactor
        let half = sampleRate / 2
        span = (centerFrequency - half) ... (centerFrequency + half)
        let width = max(spanWidth / zoom, min(minimumWidth, spanWidth))
        setVisible(center: centerFrequency + offset, width: width)
    }

    /// Shows `range`, clamped to the span.
    public mutating func show(_ range: ClosedRange<Double>) {
        setVisible(center: (range.lowerBound + range.upperBound) / 2, width: range.upperBound - range.lowerBound)
    }

    /// Zooms by `factor` (above 1 zooms in) keeping `anchor` at the same
    /// place on screen, as with a pinch or scroll at the pointer.
    public mutating func zoom(by factor: Double, around anchor: Double) {
        guard factor > 0 else { return }
        let fraction = self.fraction(of: anchor)
        let width = min(max(visibleWidth / factor, min(minimumWidth, spanWidth)), spanWidth)
        let lower = anchor - fraction * width
        setVisible(center: lower + width / 2, width: width)
    }

    /// Moves the view by `hertz`, stopping at the ends of the span.
    public mutating func pan(by hertz: Double) {
        setVisible(center: (visible.lowerBound + visible.upperBound) / 2 + hertz, width: visibleWidth)
    }

    public mutating func showAll() { visible = span }

    /// Frequency at a horizontal position: 0 is the left edge, 1 the right.
    public func frequency(atFraction fraction: Double) -> Double {
        visible.lowerBound + fraction * visibleWidth
    }

    /// Horizontal position of a frequency (may be outside 0 to 1).
    public func fraction(of frequency: Double) -> Double {
        (frequency - visible.lowerBound) / visibleWidth
    }

    /// The FFT bins (lowest frequency first, as `SpectrumAnalyzer` returns
    /// them) that cover the visible range, as fractional bin positions.
    public func binRange(fftSize: Int) -> ClosedRange<Double> {
        let perBin = spanWidth / Double(fftSize)
        let first = (visible.lowerBound - span.lowerBound) / perBin
        let last = (visible.upperBound - span.lowerBound) / perBin
        return first ... last
    }

    private mutating func setVisible(center: Double, width: Double) {
        let width = min(max(width, min(minimumWidth, spanWidth)), spanWidth)
        var lower = center - width / 2
        lower = min(max(lower, span.lowerBound), span.upperBound - width)
        visible = lower ... (lower + width)
    }
}
