// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// One remembered zoom level, kept relative to the capture so that it still
/// makes sense after a retune: the offset of the visible middle from the
/// capture center, and the visible width, both in hertz.
public struct ZoomStep: Equatable, Sendable {
    public var offset: Double
    public var width: Double

    public init(offset: Double, width: Double) {
        self.offset = offset
        self.width = width
    }

    init(_ viewport: FrequencyViewport) {
        let spanCenter = (viewport.span.lowerBound + viewport.span.upperBound) / 2
        let visibleCenter = (viewport.visible.lowerBound + viewport.visible.upperBound) / 2
        self.init(offset: visibleCenter - spanCenter, width: viewport.visibleWidth)
    }

    func range(in viewport: FrequencyViewport) -> ClosedRange<Double> {
        let center = (viewport.span.lowerBound + viewport.span.upperBound) / 2 + offset
        return (center - width / 2) ... (center + width / 2)
    }
}

/// Zooming the display, with a history so that every zoom can be undone.
/// Zooms that follow each other closely (a pinch, a run of scroll steps)
/// count as one step.
extension StationController {
    static let zoomHistoryLimit = 20
    static let zoomCoalesceSeconds = 0.6

    /// True when the display shows less than the whole capture.
    public var isZoomed: Bool { viewport.zoomFactor > 1.001 }

    /// Zooms by `factor` (above 1 zooms in), keeping `anchor` in place.
    public func zoom(by factor: Double, around anchor: Double, now: Date = Date()) {
        var view = viewport
        view.zoom(by: factor, around: anchor)
        apply(view, now: now)
    }

    /// Zooms by `factor` (the buttons and ⌘= / ⌘-) and centers the display on
    /// what you are working on: the listening frequency if it is on screen,
    /// else a manual analysis band or the active box on screen, else the
    /// middle of the display.
    public func zoom(by factor: Double) {
        guard factor > 0 else { return }
        let target = zoomTarget
        let width = viewport.visibleWidth / factor
        zoom(to: (target - width / 2) ... (target + width / 2))
    }

    /// The frequency that button zooms center on.
    public var zoomTarget: Double {
        let visible = viewport.visible
        if audio.enabled, visible.contains(audio.demod.vfoFrequency) {
            return audio.demod.vfoFrequency
        }
        if let band = chosenBand {
            let middle = (band.lowerBound + band.upperBound) / 2
            if visible.contains(middle) { return middle }
        }
        return viewport.frequency(atFraction: 0.5)
    }

    /// Shows `range` (clamped to the capture).
    public func zoom(to range: ClosedRange<Double>, now: Date = Date()) {
        var view = viewport
        view.show(range)
        apply(view, now: now)
    }

    /// Shows the whole capture.
    public func zoomToFullSpan() {
        guard isZoomed else { return }
        var view = viewport
        view.showAll()
        apply(view, now: Date(), coalesce: false)
    }

    public var canZoomBack: Bool { !zoomHistory.isEmpty }

    /// Returns to the zoom before the last one.
    public func zoomBack() {
        guard let step = zoomHistory.popLast() else { return }
        var view = viewport
        view.show(step.range(in: view))
        viewport = view
        lastZoomRecord = .distantPast
        log("Zoom back to " + describeVisible())
    }

    /// Short text for the visible range, such as "7.000–7.300 MHz".
    public func describeVisible() -> String {
        let low = viewport.visible.lowerBound / 1e6
        let high = viewport.visible.upperBound / 1e6
        let decimals = viewport.visibleWidth < 100_000 ? 4 : 3
        return String(format: "%.\(decimals)f–%.\(decimals)f MHz", low, high)
    }

    // MARK: Sliding sideways

    /// The middle of the view, counted from the receiver's center as set.
    /// The display follows a retune a moment later, so this, not the
    /// viewport, is where the view is going.
    public var slideCenter: Double {
        (displayedSettings?.centerFrequencyHz ?? captureMiddle) + viewOffset
    }

    private var captureMiddle: Double { (viewport.span.lowerBound + viewport.span.upperBound) / 2 }
    private var viewOffset: Double { (viewport.visible.lowerBound + viewport.visible.upperBound) / 2 - captureMiddle }

    private func slide(to target: Double, from center: Double) -> ViewSlide {
        ViewSlide(target: target, receiverCenter: center, viewOffset: viewOffset,
                  viewWidth: viewport.visibleWidth, usableWidth: min(usableWidth, viewport.spanWidth))
    }

    /// Whether moving the middle of the view to `target` retunes the
    /// receiver.
    public func slideRetunes(to target: Double) -> Bool {
        guard receiver != nil, let center = displayedSettings?.centerFrequencyHz else { return false }
        return slide(to: target, from: center).receiverCenter != center
    }

    /// Moves the middle of the view to `target`, as a plain drag or a
    /// sideways scroll does: a zoomed view moves inside the capture first,
    /// and the receiver follows only past its edge. A recording's view stops
    /// at the edge.
    public func slideView(to target: Double) {
        guard receiver != nil, let center = displayedSettings?.centerFrequencyHz else {
            viewport.pan(by: target - (captureMiddle + viewOffset))
            return
        }
        let slide = slide(to: target, from: center)
        let shift = slide.viewOffset - viewOffset
        if shift != 0 { viewport.pan(by: shift) }
        if slide.receiverCenter != center { slideTuner(by: slide.receiverCenter - center) }
    }

    private func apply(_ view: FrequencyViewport, now: Date, coalesce: Bool = true) {
        guard view.visible != viewport.visible else { return }
        if !coalesce || now.timeIntervalSince(lastZoomRecord) > Self.zoomCoalesceSeconds {
            zoomHistory.append(ZoomStep(viewport))
            if zoomHistory.count > Self.zoomHistoryLimit {
                zoomHistory.removeFirst(zoomHistory.count - Self.zoomHistoryLimit)
            }
        }
        lastZoomRecord = coalesce ? now : .distantPast
        viewport = view
    }
}

extension StationController {
    /// Keeps the display sensible after a retune or rate change. A small
    /// retune (a band step, scroll or drag tuning) keeps the zoom and moves it
    /// with the tuner. A jump to a capture that doesn't overlap what was on
    /// screen (a typed frequency, the band menu) shows the full span; Zoom
    /// Back returns to the old zoom level. A manual analysis band that ends up
    /// wholly outside the new capture goes back to Auto.
    func followRetune(centerFrequency: Double, sampleRate: Double) {
        let oldVisible = viewport.visible
        let wasZoomed = isZoomed
        let half = sampleRate / 2
        let newSpan = (centerFrequency - half) ... (centerFrequency + half)
        viewport.setCapture(centerFrequency: centerFrequency, sampleRate: sampleRate)
        if wasZoomed && !newSpan.overlaps(oldVisible) {
            var step = ZoomStep(viewport)
            step.width = oldVisible.upperBound - oldVisible.lowerBound
            zoomHistory.append(step)
            if zoomHistory.count > Self.zoomHistoryLimit { zoomHistory.removeFirst() }
            viewport.showAll()
            lastZoomRecord = .distantPast
        }
        if case .manual(let lower, let upper) = analysisBand.mode, !newSpan.overlaps(lower ... upper) {
            analysisBand.mode = .auto
            log("Analysis band left the capture after retune; back to Auto")
        }
    }
}
