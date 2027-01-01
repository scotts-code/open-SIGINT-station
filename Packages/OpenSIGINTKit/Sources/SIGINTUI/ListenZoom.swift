// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTAudio
import SIGINTDisplay

/// Lines of the listening zoom on their way from the processing task to the
/// zoom display. The processing task appends; the display reads a snapshot
/// at its own frame rate, so neither waits for the other or for the main
/// actor.
public final class VFOZoomFeed: @unchecked Sendable {
    /// Lines kept for the zoom waterfall: one point each, so enough to fill
    /// a tall Listen window (about 35 s at 25 lines a second).
    public static let depth = 900

    private let lock = NSLock()
    private var rows: [VFOZoomRow] = []
    private var displays = 0
    private var spanChoice: Double?
    private var autoSpan: Double?
    private var counter = 0
    /// Number of the next line appended; lines are numbered in order, so a
    /// display can keep work done for a line until it ages out.
    private var nextNumber = 0
    /// Live lines that came in a group wait here for their turn
    /// (`append(_:time:now:)`).
    private var pacer = LinePacer<VFOZoomRow>()
    private var lastTime = 0.0
    private var lastAxis: (center: Double, span: Double)?

    public init() {}

    /// Whether a zoom display is on screen; the processing task skips the
    /// work otherwise.
    public var wanted: Bool { lock.withLock { displays > 0 } }

    /// A zoom display came on screen. Counted, so a display closing while
    /// another opens (docking and undocking) leaves the feed running.
    public func displayAppeared() {
        lock.withLock { displays += 1 }
    }

    public func displayDisappeared() {
        lock.withLock { displays = max(displays - 1, 0) }
    }

    /// The span picked by the user, nil for Auto.
    public var span: Double? {
        get { lock.withLock { spanChoice } }
        set { lock.withLock { spanChoice = newValue } }
    }

    /// The span to compute for these listening settings. Auto keeps its
    /// last span while the filter still fits it
    /// (`VFOZoomAnalyzer.autoSpan(bandwidth:sampleRate:keeping:)`), so the
    /// zoom does not rescale with every filter nudge.
    public func span(for demod: DemodSettings, sampleRate: Double) -> Double {
        lock.withLock {
            let chosen: Double
            if let spanChoice {
                chosen = spanChoice
            } else {
                chosen = VFOZoomAnalyzer.autoSpan(bandwidth: demod.bandwidth, sampleRate: sampleRate, keeping: autoSpan)
                // Before the first line the rate is not known yet (0): don't
                // remember a span picked without it.
                if sampleRate > 0 { autoSpan = chosen }
            }
            return sampleRate > 0 ? min(chosen, sampleRate) : chosen
        }
    }

    /// Adds a line, shown at once. Lines of another span or bin count stay:
    /// the display draws each line at its own frequencies, so changing the
    /// filter or the span keeps the waterfall's history instead of blanking
    /// it.
    public func append(_ row: VFOZoomRow) {
        lock.withLock { show(pacer.takeAll() + [row]) }
    }

    /// Adds a live line whose samples ended at `time`, in seconds by the
    /// count of samples. Lines that come in groups are shown at an even
    /// pace, like the main waterfall's (`LinePacer`). The first line at
    /// another VFO or span shows at once, so tuning feels direct.
    public func append(_ row: VFOZoomRow, time: Double, now: Double = VFOZoomFeed.clock()) {
        lock.withLock {
            let moved = lastAxis.map { $0 != (row.centerFrequency, row.span) } ?? true
            lastAxis = (row.centerFrequency, row.span)
            if time < lastTime {
                // The count of samples started over: another stream.
                show(pacer.takeAll())
                pacer.reset()
            }
            lastTime = time
            if moved {
                show(pacer.takeAll() + [row])
            } else {
                pacer.add(row, time: time, now: now)
                show(pacer.take(now: now))
            }
        }
    }

    /// Seconds on a clock that only goes forward.
    public static func clock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// Puts lines among those shown. Call with the lock held.
    private func show(_ new: [VFOZoomRow]) {
        guard !new.isEmpty else { return }
        rows += new
        if rows.count > Self.depth { rows.removeFirst(rows.count - Self.depth) }
        counter += new.count
        nextNumber += new.count
    }

    /// The newest line shown, without copying the rest.
    public var latest: VFOZoomRow? { lock.withLock { rows.last } }

    public func clear() {
        lock.withLock {
            pacer.reset()
            lastAxis = nil
            rows.removeAll()
            counter += 1
        }
    }

    /// The lines shown by now, oldest first; a count that changes with every append or
    /// clear; and the number of the first line (numbers run on by one a
    /// line, never reused).
    /// The display asks at the screen's rate, so that is also when waiting
    /// lines get their turn.
    public func snapshot(now: Double = VFOZoomFeed.clock()) -> (rows: [VFOZoomRow], generation: Int, firstNumber: Int) {
        lock.withLock {
            show(pacer.take(now: now))
            return (rows, counter, nextNumber - rows.count)
        }
    }
}

/// Counters behind the Listen Zoom timing readout: what the processing task
/// and the screen did with the zoom over the last second, so a lag on a Mac
/// shows where its time goes. Thread-safe: the processing task, the zoom
/// layer and the readout all write or read it.
public final class ZoomTiming: @unchecked Sendable {
    private struct Window {
        var blocks = 0
        var droppedBlocks = 0
        var lines = 0
        var workSeconds = 0.0
        var workMax = 0.0
        var pictures = 0
        var pictureSeconds = 0.0
        var pictureMax = 0.0
        var ageSeconds = 0.0
        var ages = 0
        var longestWait = 0.0
        var swiftUIFrames = 0
    }

    /// Lines made, pictures and SwiftUI frames since launch, for the
    /// self-test.
    public struct Totals: Sendable, Equatable {
        public var lines = 0
        public var pictures = 0
        public var swiftUIFrames = 0
    }

    private let lock = NSLock()
    private var current = Window()
    private var sum = Totals()
    private var started = Date()
    private var summary = "Timing: measuring…"
    private var lastAppend: Date?

    public init() {}

    /// One capture block through the listening work: whether blocks were
    /// skipped just before it, how long the channel, demodulator and zoom
    /// took, and how many zoom lines it gave.
    public func block(dropped: Bool, work: Double, lines: Int) {
        lock.withLock {
            current.blocks += 1
            if dropped { current.droppedBlocks += 1 }
            current.lines += lines
            sum.lines += lines
            current.workSeconds += work
            current.workMax = max(current.workMax, work)
            if lines > 0 { lastAppend = Date() }
        }
    }

    /// A new picture went to the screen, made in `seconds`.
    public func picture(seconds: Double) {
        lock.withLock {
            current.pictures += 1
            sum.pictures += 1
            current.pictureSeconds += seconds
            current.pictureMax = max(current.pictureMax, seconds)
            if let lastAppend {
                current.ageSeconds += Date().timeIntervalSince(lastAppend)
                current.ages += 1
            }
        }
    }

    /// Time between two ticks of the zoom layer's main-thread timer (1/60 s
    /// when the main thread is free).
    public func mainThreadTick(gap: Double) {
        lock.withLock { current.longestWait = max(current.longestWait, gap) }
    }

    public func swiftUIFrame() {
        lock.withLock {
            current.swiftUIFrames += 1
            sum.swiftUIFrames += 1
        }
    }

    public var totals: Totals { lock.withLock { sum } }

    /// The readout for the last whole second.
    public func text(now: Date = Date()) -> String {
        lock.withLock {
            let elapsed = now.timeIntervalSince(started)
            if elapsed >= 1 {
                let w = current
                func ms(_ seconds: Double) -> String { String(format: "%.1f", seconds * 1_000) }
                let perSecond = { (count: Int) in Int((Double(count) / elapsed).rounded()) }
                summary = "Timing: engine \(perSecond(w.lines)) lines/s, \(w.droppedBlocks) blocks skipped, "
                    + "work \(ms(w.blocks > 0 ? w.workSeconds / Double(w.blocks) : 0)) ms/block (max \(ms(w.workMax))) · "
                    + "screen \(perSecond(w.pictures)) pictures/s, \(ms(w.pictures > 0 ? w.pictureSeconds / Double(w.pictures) : 0)) ms "
                    + "(max \(ms(w.pictureMax))), shown \(ms(w.ages > 0 ? w.ageSeconds / Double(w.ages) : 0)) ms after made, "
                    + "longest main-thread wait \(ms(w.longestWait)) ms · SwiftUI \(perSecond(w.swiftUIFrames)) frames/s"
                current = Window()
                started = now
            }
            return summary
        }
    }
}

/// The listening zoom's settings: where it is shown and what it spans.
@MainActor
@Observable
public final class ListenZoomState {
    @ObservationIgnored public let feed = VFOZoomFeed()
    /// Counters for the timing readout on the zoom.
    @ObservationIgnored public let timing = ZoomTiming()
    /// Shows the timing readout on the zoom: an aid for finding where a lag
    /// comes from, off in normal builds (the counters keep running, cheaply).
    public static let showsTiming = false
    @ObservationIgnored private let defaults: UserDefaults

    /// The span picked by the user, nil for Auto.
    public var span: Double? {
        didSet {
            feed.span = span
            defaults.set(span ?? 0, forKey: Keys.span)
        }
    }
    /// The docked strip is folded to its header.
    public var folded: Bool {
        didSet { defaults.set(folded, forKey: Keys.folded) }
    }
    /// Plain clicks on a display put the VFO on the nearest strong signal
    /// within a few points, placed for the mode (see `snapShape(for:bandwidth:)`).
    public var snapClicks: Bool {
        didSet { defaults.set(snapClicks, forKey: Keys.snap) }
    }
    /// Receiver follows Listen: tuning Listen beyond the clean span, or onto
    /// the center spike, retunes the receiver to keep it beside the signal;
    /// retuning the receiver carries Listen along.
    public var receiverFollowsListen: Bool {
        didSet { defaults.set(receiverFollowsListen, forKey: Keys.follow) }
    }
    /// Height of the docked strip, points.
    public var dockedHeight: Double {
        didSet { defaults.set(dockedHeight, forKey: Keys.height) }
    }
    /// The Listen window is open: the zoom and the Listen controls are in
    /// it, and the main window shows neither.
    public var poppedOut = false

    private enum Keys {
        static let span = "listenZoom.span"
        static let folded = "listenZoom.folded"
        static let snap = "listenZoom.snapClicks"
        static let height = "listenZoom.height"
        static let follow = "listen.receiverFollowsListen"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.double(forKey: Keys.span)
        span = saved > 0 ? saved : nil
        folded = defaults.bool(forKey: Keys.folded)
        snapClicks = defaults.object(forKey: Keys.snap) as? Bool ?? true
        receiverFollowsListen = defaults.bool(forKey: Keys.follow)
        let height = defaults.double(forKey: Keys.height)
        dockedHeight = height > 0 ? height : Self.defaultHeight
        feed.span = span
    }

    public static let defaultHeight = 190.0
    public static let minimumHeight = 110.0
    public static let maximumHeight = 520.0
}

// MARK: Fine tuning

extension StationController {
    /// One fine-tuning step for the current mode, Hz: what the arrow keys,
    /// the scroll wheel over the zoom and the zoom's buttons move the VFO.
    public static func tuningStep(for mode: DemodMode) -> Double {
        switch mode {
        case .am: return 1_000
        case .usb, .lsb: return 100
        case .cw: return 10
        case .nfm: return 2_500
        case .wfm: return 50_000
        }
    }

    public var vfoStep: Double { Self.tuningStep(for: audio.demod.mode) }

    /// Moves the VFO by whole steps, landing on the step grid (so 7.0743 MHz
    /// stepped up in USB goes to 7.0744, not 7.0744 and a bit). Stays inside
    /// the capture.
    public func stepVFO(by steps: Int) {
        guard audio.enabled, steps != 0 else { return }
        let step = vfoStep
        var target = audio.demod.vfoFrequency
        for _ in 0 ..< abs(steps) {
            target = TuningStep.stepped(target, by: steps > 0 ? step : -step)
        }
        setVFOInsideCapture(target)
    }

    /// Makes the filter wider (positive) or narrower by about 12% a step,
    /// rounded to two significant figures.
    public func stepFilter(by steps: Int) {
        guard audio.enabled, steps != 0 else { return }
        let factor = pow(1.12, Double(steps))
        let current = audio.demod.bandwidth
        var next = Self.roundedWidth(current * factor)
        // Rounding must not undo a small step.
        if steps > 0 && next <= current { next = Self.roundedWidth(current * 1.25) }
        if steps < 0 && next >= current { next = Self.roundedWidth(current / 1.25) }
        setFilterWidth(next)
    }

    /// Usual filter widths for a mode, for the Listen Zoom's Filter
    /// pop-up button.
    public static func usualFilterWidths(for mode: DemodMode) -> [Double] {
        let widths: [Double]
        switch mode {
        case .am: widths = [3_000, 4_000, 6_000, 8_000, 10_000, 12_000]
        case .usb, .lsb: widths = [1_800, 2_100, 2_400, 2_700, 3_000, 3_600]
        case .cw: widths = [100, 200, 300, 500, 1_000]
        case .nfm: widths = [6_250, 8_330, 12_500, 16_000, 25_000]
        case .wfm: widths = [100_000, 150_000, 180_000, 200_000, 220_000]
        }
        return widths.filter { mode.bandwidthRange.contains($0) }
    }

    /// Steps the Listen Zoom's span through the offered spans: +1 wider
    /// (zoom out), -1 narrower (zoom in). Leaves Auto for a fixed span.
    public func stepZoomSpan(by steps: Int) {
        let spans = VFOZoomAnalyzer.spans
        guard steps != 0, !spans.isEmpty else { return }
        let rate = captureRate > 0 ? captureRate : 2_000_000
        let current = listenZoom.feed.span(for: audio.demod, sampleRate: rate)
        let nearest = spans.indices.min { abs(Foundation.log(spans[$0] / current)) < abs(Foundation.log(spans[$1] / current)) } ?? 0
        let usable = spans.lastIndex { $0 <= rate } ?? spans.count - 1
        let next = min(max(nearest + steps, 0), usable)
        listenZoom.span = spans[next]
    }

    /// Two significant figures.
    static func roundedWidth(_ hertz: Double) -> Double {
        let magnitude = pow(10, floor(log10(max(hertz, 1))) - 1)
        return (hertz / magnitude).rounded() * magnitude
    }

    /// Sets the listening passband to cover `a` to `b` (absolute Hz, either
    /// order), as dragged across a display: the VFO goes to the middle (for
    /// SSB, to the carrier side) and the filter to the width.
    public func setPassband(from a: Double, to b: Double) {
        guard audio.enabled else { return }
        let low = min(a, b)
        let high = max(a, b)
        let mode = audio.demod.mode
        switch mode {
        case .usb:
            setFilterWidth(high - low)
            setVFOInsideCapture(low - AudioDemodulator.ssbLowCut)
        case .lsb:
            setFilterWidth(high - low)
            setVFOInsideCapture(high + AudioDemodulator.ssbLowCut)
        default:
            setFilterWidth(high - low)
            setVFOInsideCapture((low + high) / 2)
        }
    }

    /// A plain click on a display: moves the VFO there, or, when snapping
    /// is on, onto the signal the click was aimed at, placed the way the
    /// mode needs (`snapShape`): AM and CW on the carrier, NFM and WFM in
    /// the middle of the signal, USB and LSB at the suppressed carrier just
    /// outside the voice. Lands where clicked when nothing there looks like
    /// such a signal. `spectrum` and `span` are what the click was aimed at
    /// (the main spectrum or the zoom's line).
    public func clickVFO(at frequency: Double, tolerance: Double, spectrum: [Float]? = nil, span: ClosedRange<Double>? = nil) {
        guard audio.enabled else { return }
        let shown: (levels: [Float], span: ClosedRange<Double>)
        if let spectrum {
            let range = span ?? viewport.span
            shown = (withoutReceiverCenter(spectrum, span: range), range)
        } else {
            shown = snapSpectrum(near: frequency, reach: tolerance)
        }
        // The bins as they are without the finer zoomed part: its bins are
        // so narrow that a wavering signal would never count as the same spot.
        let bins = (spectrum ?? self.spectrum).count
        let range = spectrum == nil ? viewport.span : shown.span
        let bin = bins == 0 ? 1 : (range.upperBound - range.lowerBound) / Double(bins)
        let demod = audio.demod
        let passband = demod.mode.passband(bandwidth: demod.bandwidth)
        let insidePassband = frequency >= demod.vfoFrequency + passband.low && frequency <= demod.vfoFrequency + passband.high
        if listenZoom.snapClicks,
           let snapped = SignalSnap.find(snapShape, in: shown.levels, span: shown.span, near: frequency, tolerance: tolerance),
           !(insidePassband && Self.alreadyOn(snapped, vfo: demod.vfoFrequency, tolerance: max(bin / 4, 1))) {
            setVFOInsideCapture(snapped)
        } else {
            // Nothing to snap to, or the VFO is already where Snap would put
            // it (within a quarter bin) and the click is inside the passband: a
            // click inside the signal you're on goes to the exact point,
            // instead of snapping back and seeming to do nothing.
            setVFOInsideCapture(frequency)
        }
    }

    /// To carrier center: puts the VFO on the signal in or beside the passband, placed
    /// by the mode's shape, from the zoom's latest line if there is one,
    /// else the main spectrum. Leaves the VFO alone when nothing fits.
    public func snapVFOToSignal() {
        guard audio.enabled else { return }
        let demod = audio.demod
        let band = demod.mode.passband(bandwidth: demod.bandwidth)
        // Look around the passband's middle: for SSB that is the voice,
        // not the suppressed carrier at the VFO.
        let middle = demod.vfoFrequency + (band.low + band.high) / 2
        let reach = max(demod.bandwidth, 500)
        if let row = listenZoom.feed.latest {
            let span = (row.centerFrequency - row.span / 2) ... (row.centerFrequency + row.span / 2)
            if let snapped = SignalSnap.find(snapShape, in: withoutReceiverCenter(row.powerDB, span: span), span: span,
                                             near: middle, tolerance: reach) {
                setVFOInsideCapture(snapped)
                return
            }
        }
        let shown = snapSpectrum(near: middle, reach: reach)
        if let snapped = SignalSnap.find(snapShape, in: shown.levels, span: shown.span, near: middle, tolerance: reach) {
            setVFOInsideCapture(snapped)
        }
    }

    /// The main display's spectrum to look for a signal in: the finer zoomed
    /// part when it reaches a filter and a half past where the signal may
    /// be, so a wide signal is seen whole with the noise beside it, else the
    /// whole capture.
    private func snapSpectrum(near frequency: Double, reach: Double) -> (levels: [Float], span: ClosedRange<Double>) {
        let room = reach + 1.5 * audio.demod.bandwidth
        return peakSearchSpectrum(covering: (frequency - room) ... (frequency + room))
    }

    /// Whether the VFO already sits on the spot Snap picked, within
    /// `tolerance` Hz.
    nonisolated static func alreadyOn(_ snapped: Double, vfo: Double, tolerance: Double) -> Bool {
        abs(snapped - vfo) <= tolerance
    }

    /// The listening mode's signal shape, for snapping.
    var snapShape: SignalShape { Self.snapShape(for: audio.demod.mode, bandwidth: audio.demod.bandwidth) }

    /// AM: the carrier. CW: a narrow tone (300 Hz at 10 dB down). NFM and
    /// WFM: the middle of a signal at least a fifth of the filter wide. USB
    /// and LSB: 300 Hz outside the voice's edge, where a transmitter's
    /// audio usually starts above its suppressed carrier.
    static func snapShape(for mode: DemodMode, bandwidth: Double) -> SignalShape {
        switch mode {
        case .am: return .carrier(maximumWidth: nil)
        case .cw: return .carrier(maximumWidth: 300)
        case .nfm, .wfm: return .centered(minimumWidth: 0.2 * bandwidth)
        case .usb: return .upperSideband(carrierOffset: ssbVoiceOffset)
        case .lsb: return .lowerSideband(carrierOffset: ssbVoiceOffset)
        }
    }

    /// Hz between a suppressed carrier and the lowest voice it carries.
    static let ssbVoiceOffset = 300.0

    /// Zooms the main display in around the VFO so the filter is easy to
    /// see and grab; pressed again (still zoomed there), zooms back out.
    public func toggleZoomToVFO() {
        guard audio.enabled else { return }
        let vfo = audio.demod.vfoFrequency
        let width = max(8 * audio.demod.bandwidth, 10_000)
        if isZoomedOnVFO {
            if canZoomBack { zoomBack() } else { zoomToFullSpan() }
        } else {
            zoom(to: (vfo - width / 2) ... (vfo + width / 2))
        }
    }

    /// The display is zoomed in with the VFO in view and the filter at least
    /// a twentieth of the width.
    public var isZoomedOnVFO: Bool {
        guard audio.enabled, isZoomed else { return false }
        return viewport.visible.contains(audio.demod.vfoFrequency)
            && viewport.visibleWidth <= 20 * max(audio.demod.bandwidth, 500)
    }

    /// The waterfall switched tuners: listening and the zoom follow it, since
    /// they work on the tuner shown. The VFO goes back to where it was last
    /// used on the new tuner, or to its middle if that is outside its
    /// coverage now; the old tuner's VFO is kept for the way back. The zoom's
    /// lines were of the other tuner, so they go.
    func moveListeningToTuner(from old: Int, to new: Int) {
        vfoByTuner[old] = audio.demod.vfoFrequency
        listenZoom.feed.clear()
        guard channelSettings.indices.contains(new) else { return }
        let settings = channelSettings[new]
        let center = settings.centerFrequencyHz
        let half = settings.sampleRate / 2
        if let remembered = vfoByTuner[new], abs(remembered - center) < half {
            audio.demod.vfoFrequency = remembered
        } else if abs(audio.demod.vfoFrequency - center) >= half {
            audio.demod.vfoFrequency = center
        }
    }

    /// What the Listen Zoom covers now, for marking it on the main display:
    /// nil when no zoom display is on screen.
    public var listenZoomRange: ClosedRange<Double>? {
        guard audio.enabled, listenZoom.feed.wanted else { return nil }
        let vfo = audio.demod.vfoFrequency
        // The span the zoom is computing for these settings (not the newest
        // line's), so the mark moves with the filter at once.
        _ = listenZoom.span
        let span = listenZoom.feed.span(for: audio.demod, sampleRate: captureRate)
        guard span > 0 else { return nil }
        return (vfo - span / 2) ... (vfo + span / 2)
    }

    /// Puts the VFO back at a remembered frequency, if the span the receiver
    /// is set to (which the stream may not have reached yet) holds it.
    func setVFOInTunedSpan(_ frequency: Double) {
        guard let settings = displayedSettings,
              abs(frequency - settings.centerFrequencyHz) < settings.sampleRate / 2 else { return }
        setVFO(frequency)
    }

    /// Moves the VFO, kept inside the capture.
    ///
    /// Dragging, clicking and stepping stop at the edge of the clean span
    /// ("Receiver hears", `listenRange`), not the capture's raw edge, where
    /// the filtered edge leaves nothing to hear. A frequency typed further
    /// out goes through the Listen section's note instead.
    func setVFOInsideCapture(_ frequency: Double) {
        var target = frequency
        if followsListenNow && receiverCanReach(frequency) {
            // The receiver comes along (Receiver follows Listen).
            setVFO(frequency)
            return
        }
        if let range = listenRange {
            target = min(max(target, range.lowerBound), range.upperBound)
        } else if let center = captureCenter, captureRate > 0 {
            let half = captureRate / 2
            target = min(max(target, center - half), center + half)
        }
        setVFO(target)
    }
}
#endif
