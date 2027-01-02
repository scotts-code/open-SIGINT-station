// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
#if os(macOS)
import AppKit
#endif
import CoreGraphics
import SIGINTCore
import SIGINTDisplay
import SIGINTOperations
import SIGINTScan
import SwiftUI

// MARK: Menu

/// Has a text field that is being typed in take what it holds, as a range's
/// frequencies. A click on a button alone doesn't.
@MainActor
private func endTyping() {
    #if os(macOS)
    if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) }
    #endif
}

/// The Scan menu's items (a submenu of the Analysis menu).
public struct ScanMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        let status = controller.scanStatus
        Button(status.isRunning ? "Stop Scan" : "Start Scan") {
            endTyping()
            controller.scanning.toggle()
        }
        .keyboardShortcut("s", modifiers: [.command, .option])
        .disabled(!status.isRunning && controller.scanning.unavailableReason != nil)
        Button(status.isPaused ? "Resume Scan" : "Pause Scan") { controller.scanning.togglePause() }
            .keyboardShortcut("s", modifiers: [.command, .option, .shift])
            .disabled(!status.isRunning)
        Divider()
        Button("Scan Plan and Results…") { openWindow(id: ScanWindow.windowID) }
        Menu("Scan Ranges") {
            ForEach(ScanPreset.all) { preset in
                Button(preset.name) { controller.scans.plan.ranges = preset.ranges }
            }
        }
        .disabled(status.isRunning)
        Button("Add Current Span to Scan Plan") { controller.addCurrentSpanToScanPlan() }
            .disabled(controller.displayedSettings == nil)
    }
}

extension StationController {
    /// Adds the displayed capture's usable span to the plan.
    public func addCurrentSpanToScanPlan() {
        guard let center = displayedSettings?.centerFrequencyHz else { return }
        let half = usableWidth / 2
        let name = currentBand?.name ?? FrequencyFormatting.string(hertz: center, decimals: 3)
        scans.plan.ranges.append(ScanRange(name: name, lowerHz: center - half, upperHz: center + half))
    }
}

enum ScanFormat {
    static func range(_ low: Double, _ high: Double) -> String {
        let a: String = FrequencyFormatting.string(hertz: low, decimals: 3)
        let b: String = FrequencyFormatting.string(hertz: high, decimals: 3)
        return "\(a) to \(b)"
    }
}

// MARK: Window

/// Scan plan, live progress and results.
struct ScanWindow: View {
    static let windowID = "scan"
    let controller: StationController
    @State private var tab: Tab = .plan

    enum Tab: String, CaseIterable, Identifiable {
        case plan = "Plan", spectrum = "Spectrum", bands = "Bands", hits = "Carriers", saved = "Saved Scans"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScanStatusBar(controller: controller)
                .padding(8)
            Divider()
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases) { tab in Text(tab.rawValue).tag(tab) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            switch tab {
            case .plan:
                ScanPlanView(controller: controller, scans: controller.scans)
            case .spectrum:
                ScanSpectrumView(controller: controller)
            case .bands:
                ScanBandsView(controller: controller)
            case .hits:
                ScanHitsView(controller: controller)
            case .saved:
                ScanSavedView(scans: controller.scans)
            }
        }
        .navigationTitle("Scan")
    }
}

/// Start, pause and stop, and where the scan is.
private struct ScanStatusBar: View {
    let controller: StationController

    var body: some View {
        let status = controller.scanStatus
        HStack(spacing: 10) {
            Button(status.isRunning ? "Stop" : "Start") {
                endTyping()
                controller.scanning.toggle()
            }
            .disabled(!status.isRunning && controller.scanning.unavailableReason != nil)
            .help(controller.scanning.unavailableReason ?? "Start or stop the scan (⌥⌘S).")
            Button(status.isPaused ? "Resume" : "Pause") { controller.scanning.togglePause() }
                .disabled(!status.isRunning)
                .help("Pausing holds the receiver on the current step; everything else keeps working (⇧⌥⌘S).")
            VStack(alignment: .leading, spacing: 2) {
                Text(headline(status)).font(.headline).monospacedDigit()
                Text(detail(status)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
        }
    }

    private func headline(_ s: ScanStatus) -> String {
        switch s.phase {
        case .idle:
            return controller.scanning.unavailableReason ?? "Ready: \(controller.scanning.plannedSteps().count) steps"
        case .finished:
            return s.message ?? "Scan finished"
        case .paused:
            let center: String = FrequencyFormatting.string(hertz: s.centerHz, decimals: 3)
            return "Paused on step \(s.stepIndex + 1) of \(s.stepCount), \(center)"
        case .settling, .dwelling:
            let what: String = s.phase == .settling ? "Settling" : (s.holding > 0 ? "Measuring \(s.holding) of \(s.candidates)" : "Surveying")
            let low: String = FrequencyFormatting.string(hertz: s.usableLowHz, decimals: 3)
            let high: String = FrequencyFormatting.string(hertz: s.usableHighHz, decimals: 3)
            let revisit: String = s.revisit ? " (revisit)" : ""
            return "\(what) on step \(s.stepIndex + 1) of \(s.stepCount)\(revisit), \(low) to \(high)"
        }
    }

    private func detail(_ s: ScanStatus) -> String {
        guard s.phase != .idle else {
            let plan = controller.scans.plan
            let steps = controller.scanning.plannedSteps()
            return String(format: "About %@ a pass before extended dwells", HistoryFormat.seconds(ScanStepPlanner.passSeconds(steps: steps.count, plan: plan)))
        }
        var parts: [String] = []
        let planned: Int = controller.scans.plan.passes
        let of: String = planned > 0 ? " of \(planned)" : ""
        parts.append("pass \(max(s.pass, 1))\(of)")
        parts.append("\(s.visits) visits, \(s.revisits) revisits")
        parts.append("\(s.hits) carriers")
        if s.phase == .dwelling { parts.append(String(format: "dwell %.1f s", s.dwellSeconds)) }
        if let last = s.lastPassSeconds {
            parts.append("last pass " + HistoryFormat.seconds(last))
        } else {
            parts.append("planned pass " + HistoryFormat.seconds(s.plannedPassSeconds))
        }
        if let gap = s.longestRevisitGap { parts.append("longest revisit gap " + HistoryFormat.seconds(gap)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: Plan

private struct ScanPlanView: View {
    let controller: StationController
    @Bindable var scans: ScanStore
    @State private var selection: Set<ScanRange.ID> = []

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            rangesPane
                .frame(minWidth: 300, idealWidth: 360)
            settingsPane
                .frame(minWidth: 380, idealWidth: 460)
        }
        .padding([.horizontal, .bottom], 8)
    }

    private var rangesPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ranges").font(.headline)
            List(selection: $selection) {
                ForEach($scans.plan.ranges) { $range in
                    HStack(spacing: 6) {
                        Toggle("On", isOn: $range.enabled).labelsHidden()
                        TextField("Name", text: $range.name)
                            .frame(minWidth: 70)
                        TextField("From", value: megahertz($range.lowerHz), format: .number.precision(.fractionLength(0 ... 6)))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text("to")
                        TextField("To", value: megahertz($range.upperHz), format: .number.precision(.fractionLength(0 ... 6)))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text("MHz").foregroundStyle(.secondary)
                        MarkerRangeMenu { lower, upper in
                            if let lower { range.lowerHz = lower }
                            if let upper { range.upperHz = upper }
                        }
                    }
                    .tag(range.id)
                }
            }
            .frame(minHeight: 160)
            HStack {
                Menu("Add") {
                    Menu("Preset (replaces the list)") {
                        ForEach(ScanPreset.all) { preset in
                            Button(preset.name) { scans.plan.ranges = preset.ranges }
                        }
                    }
                    BandMenuItems(controller: controller, showsRecent: false) { add($0) }
                    Divider()
                    Button("Current Span") { controller.addCurrentSpanToScanPlan() }
                        .disabled(controller.displayedSettings == nil)
                    if let pair = controller.markerPair, let span = controller.markerRange {
                        Button("Between Markers \(pair.reference.name)–\(pair.other.name)") {
                            scans.plan.ranges.append(ScanRange(name: "Markers \(pair.reference.name)–\(pair.other.name)",
                                                               lowerHz: span.lowerBound, upperHz: span.upperBound))
                        }
                    }
                    Button("Empty Range") {
                        scans.plan.ranges.append(ScanRange("New range", lowerMHz: 14, upperMHz: 14.35))
                    }
                }
                .fixedSize()
                Button("Remove") {
                    scans.plan.ranges.removeAll { selection.contains($0.id) }
                    selection = []
                }
                .disabled(selection.isEmpty)
                Spacer()
            }
            Text(stepSummary).font(.caption).foregroundStyle(.secondary)
            if controller.scanStatus.isRunning {
                Text("Changes apply to the next scan.").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var stepSummary: String {
        let steps = controller.scanning.plannedSteps()
        let width = controller.usableWidth
        let span: String = FrequencyFormatting.string(hertz: width, decimals: 3)
        return "\(steps.count) steps of \(span) usable bandwidth (the receiver's clean span at the current sample rate, edges left out). Change the sample rate to change the step."
    }

    private func add(_ band: BandPreset) {
        scans.plan.ranges.append(ScanRange(name: band.name, lowerHz: band.lowerHz, upperHz: band.upperHz))
    }

    private func megahertz(_ hertz: Binding<Double>) -> Binding<Double> {
        Binding(get: { hertz.wrappedValue / 1e6 }, set: { hertz.wrappedValue = $0 * 1e6 })
    }

    private func percent(_ fraction: Binding<Double>) -> Binding<Double> {
        Binding(get: { fraction.wrappedValue * 100 }, set: { fraction.wrappedValue = $0 / 100 })
    }

    private var settingsPane: some View {
        Form {
            Section("Stepping") {
                NumberSlider(title: "Overlap", value: percent($scans.plan.overlapFraction), range: 0 ... 50, step: 1, unit: "%",
                             help: "How much each step overlaps the next. More overlap catches carriers on step edges whole but adds steps, so a pass takes longer.")
                NumberSlider(title: "Settle", value: $scans.plan.settleSeconds, range: 0 ... 2, step: 0.01, unit: "s", decimals: 2,
                             help: "Lines thrown away after each retune while the tuner locks, the filters settle and the spectrum average refills. Too short shows false steps in level; too long slows every step.")
            }
            Section("Dwell") {
                NumberSlider(title: "Survey", value: $scans.plan.surveyDwellSeconds, range: 0.05 ... 10, logarithmic: true, unit: "s",
                             decimals: 2,
                             help: "Time on every step, signal or not. Longer finds weaker and shorter bursts but slows the pass and so the revisit time of every step.")
                Toggle("Stay longer where there are carriers", isOn: $scans.plan.adaptiveDwell)
                    .help("Adaptive dwell: a step with candidate carriers keeps collecting until their level, center and width reach the precision targets below, or the longest dwell runs out. Empty steps still go at the survey pace.")
                NumberSlider(title: "Longest", value: $scans.plan.maximumDwellSeconds, range: 0.5 ... 60, logarithmic: true, unit: "s",
                             decimals: 1,
                             help: "Most time on one step. Longer characterizes busy steps better, at the cost of longer gaps before every other step is seen again.")
                    .disabled(!scans.plan.adaptiveDwell)
                Toggle("Wait for the modulation measurement", isOn: $scans.plan.waitForCharacterization)
                    .help("Also stay until the carrier inventory has measured each candidate's modulation class (about a second of signal after it is confirmed). Needs carrier tracking on.")
                    .disabled(!scans.plan.adaptiveDwell)
                if scans.plan.waitForCharacterization && !controller.historySettings.inventoryEnabled {
                    Text("Carrier tracking is off, so the scan cannot wait for modulation measurements.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Precision targets (one standard uncertainty)") {
                NumberSlider(title: "Level", value: $scans.plan.levelPrecisionDB, range: 0.1 ... 3, step: 0.1, unit: "dB", decimals: 1,
                             help: "Stop extending once the mean level is known this well. Tighter needs more lines on each carrier.")
                NumberSlider(title: "Center", value: $scans.plan.frequencyPrecisionHz, range: 1 ... 10_000, logarithmic: true, unit: "Hz",
                             help: "Stop extending once the center frequency is known this well. Never tighter than the receiver's frequency reference allows: the scan uses the larger of the two.")
                NumberSlider(title: "Width", value: percent($scans.plan.bandwidthPrecisionFraction), range: 2 ... 50, step: 1, unit: "%",
                             help: "Stop extending once the occupied width is known to this share of itself (never finer than half a column).")
                if let note = referenceNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Detection") {
                NumberSlider(title: "Threshold", value: $scans.plan.detectionThresholdDB, range: 3 ... 20, step: 0.5, unit: "dB", decimals: 1,
                             help: "A candidate stands this far above the local noise floor. Lower finds weaker signals and more noise spikes.")
                NumberSlider(title: "Occupied", value: $scans.plan.occupancyThresholdDB, range: 3 ... 20, step: 0.5, unit: "dB", decimals: 1,
                             help: "Occupancy counts the time a frequency is this far above its noise floor.")
            }
            Section("Revisits and passes") {
                NumberSlider(title: "Revisit", value: $scans.plan.revisitSeconds, range: 0 ... 600, step: 1, unit: "s",
                             help: "Come back to steps that had signals at least this often, so intermittent ones are caught between passes. 0 turns revisits off. Shorter revisits spend more time on known signals and slow the sweep of everything else.")
                NumberSlider(title: "Share", value: percent($scans.plan.revisitShare), range: 0 ... 50, step: 1, unit: "%",
                             help: "Most of the visits that may go to revisits, so a busy band cannot stall the sweep.")
                    .disabled(scans.plan.revisitSeconds <= 0)
                NumberSlider(title: "Passes", value: passes, range: 0 ... 100, step: 1,
                             help: "Passes before the scan stops by itself. 0 scans until stopped.")
                Text(passesNote).font(.caption).foregroundStyle(.secondary)
                Toggle("Tune back when done", isOn: $scans.plan.returnWhenDone)
                    .help("When the scan ends or is stopped from the menu, return to the frequency you were on. Retuning by hand also stops a scan, and then the receiver stays where you put it.")
            }
        }
        .formStyle(.grouped)
        .environment(\.appliesNumbersWhileTyping, true)
    }

    private var passesNote: String {
        switch scans.plan.passes {
        case 0: return "0: scans until you click Stop."
        case 1: return "Stops by itself after 1 pass."
        default: return "Stops by itself after \(scans.plan.passes) passes."
        }
    }

    private var passes: Binding<Double> {
        Binding(get: { Double(scans.plan.passes) }, set: { scans.plan.passes = max(Int($0.rounded()), 0) })
    }

    private var referenceNote: String? {
        guard let ppm = controller.activeProfile?.referenceStandardUncertaintyPPM, ppm > 0,
              let high = scans.plan.span?.upperBound else { return nil }
        let floor = ppm * 1e-6 * high
        guard floor > scans.plan.frequencyPrecisionHz else { return nil }
        return String(format: "At %@ the receiver's reference (%.2f ppm) limits the center to about %@.",
                      FrequencyFormatting.string(hertz: high, decimals: 3), ppm, FrequencyFormatting.string(hertz: floor, decimals: 0))
    }
}

// MARK: Spectrum

private struct ScanSpectrumView: View {
    let controller: StationController
    @State private var surveyName = ""

    var body: some View {
        if let display = controller.scanDisplay {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(display.name).font(.headline)
                    Text("Levels in \(display.unit). Yellow: median over visits; band: 10 to 90 %; red: maximum; gray: floor; orange: occupancy.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") { controller.scanning.refreshDisplay() }
                }
                LevelPlaneControl(controller: controller)
                    .onChange(of: controller.levelPlane) { controller.scanning.refreshDisplay() }
                ScanSpectrumPlot(display: display, current: currentRange)
                    .frame(minHeight: 220)
                Text("Passes, newest at the top").font(.caption).foregroundStyle(.secondary)
                ScanPassWaterfall(display: display, colors: controller.waterfall.colors)
                    .frame(minHeight: 120)
                HStack {
                    TextField("Survey name", text: $surveyName)
                        .frame(maxWidth: 240)
                    Button("Save as Background Survey") {
                        let name = surveyName.isEmpty ? display.name : surveyName
                        controller.saveScanAsBackgroundSurvey(name: name)
                    }
                    .help("Keeps the stitched median, spread and occupancy with the background surveys, to compare with other places and times.")
                    Spacer()
                }
            }
            .padding([.horizontal, .bottom], 8)
        } else {
            Text("Start a scan to see the stitched spectrum here. It fills in every few steps and after every pass.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var currentRange: ClosedRange<Double>? {
        let s = controller.scanStatus
        guard s.isRunning, s.usableHighHz > s.usableLowHz else { return nil }
        return s.usableLowHz ... s.usableHighHz
    }
}

private struct ScanSpectrumPlot: View {
    let display: ScanDisplay
    let current: ClosedRange<Double>?

    var body: some View {
        Canvas { context, size in
            draw(&context, size: size)
        }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
        let low: Double = display.span.lowerBound
        let high: Double = display.span.upperBound
        let plotHeight: CGFloat = size.height - 40
        let lows: [Float] = display.floor.filter { $0.isFinite }
        let highs: [Float] = display.maximum.filter { $0.isFinite }
        let bottom: Float = (lows.min() ?? -120) - 3
        let top: Float = (highs.max() ?? -60) + 3
        let xScale: CGFloat = size.width / CGFloat(max(high - low, 1))
        let yScale: CGFloat = plotHeight / CGFloat(max(top - bottom, 1))
        func x(_ f: Double) -> CGFloat { CGFloat(f - low) * xScale }
        func y(_ db: Float) -> CGFloat { plotHeight - CGFloat(db - bottom) * yScale }

        if let current {
            let rect = CGRect(x: x(current.lowerBound), y: 0, width: max(x(current.upperBound) - x(current.lowerBound), 1),
                              height: plotHeight)
            context.fill(Path(rect), with: .color(Color.white.opacity(0.08)))
        }
        // Step edges, faint.
        for step in display.steps {
            let px: CGFloat = x(step.usableLowHz)
            var edge = Path()
            edge.move(to: CGPoint(x: px, y: plotHeight - 6))
            edge.addLine(to: CGPoint(x: px, y: plotHeight))
            context.stroke(edge, with: .color(Color.white.opacity(0.3)), lineWidth: 0.5)
        }
        var area = Path()
        for (i, f) in display.frequencies.enumerated() where display.percentile90[i].isFinite {
            let p = CGPoint(x: x(f), y: y(display.percentile90[i]))
            if area.isEmpty { area.move(to: p) } else { area.addLine(to: p) }
        }
        for (i, f) in display.frequencies.enumerated().reversed() where display.percentile10[i].isFinite {
            area.addLine(to: CGPoint(x: x(f), y: y(display.percentile10[i])))
        }
        area.closeSubpath()
        context.fill(area, with: .color(Color.cyan.opacity(0.25)))
        context.stroke(line(display.floor, x: x, y: y), with: .color(Color.gray), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        context.stroke(line(display.maximum, x: x, y: y), with: .color(Color.red.opacity(0.7)), lineWidth: 0.75)
        context.stroke(line(display.median, x: x, y: y), with: .color(Color.yellow), lineWidth: 1)
        // Carriers found.
        for hit in display.hits {
            let px: CGFloat = x(hit.centerHz)
            var mark = Path()
            mark.move(to: CGPoint(x: px, y: 2))
            mark.addLine(to: CGPoint(x: px - 3, y: 8))
            mark.addLine(to: CGPoint(x: px + 3, y: 8))
            mark.closeSubpath()
            context.fill(mark, with: .color(hit.intermittent || hit.visitDutyCycle < 0.9 ? Color.orange : Color.green))
        }
        // Occupancy bars.
        let barTop: CGFloat = plotHeight + 4
        let barHeight: CGFloat = 18
        let width: CGFloat = size.width / CGFloat(max(display.occupancy.count, 1))
        for (i, share) in display.occupancy.enumerated() where share.isFinite && share > 0 {
            let h = CGFloat(share) * barHeight
            let rect = CGRect(x: CGFloat(i) * width, y: barTop + barHeight - h, width: max(width, 1), height: h)
            context.fill(Path(rect), with: .color(Color.orange.opacity(0.8)))
        }
        let labelColor = Color.white.opacity(0.7)
        context.draw(Text(String(format: "%.0f %@", top, display.unit)).font(.caption2).foregroundColor(labelColor),
                     at: CGPoint(x: 4, y: 10), anchor: .topLeading)
        context.draw(Text(String(format: "%.0f %@", bottom, display.unit)).font(.caption2).foregroundColor(labelColor),
                     at: CGPoint(x: 4, y: plotHeight - 2), anchor: .bottomLeading)
        context.draw(Text(FrequencyFormatting.string(hertz: low, decimals: 3)).font(.caption2).foregroundColor(labelColor),
                     at: CGPoint(x: 4, y: size.height - 2), anchor: .bottomLeading)
        context.draw(Text(FrequencyFormatting.string(hertz: high, decimals: 3)).font(.caption2).foregroundColor(labelColor),
                     at: CGPoint(x: size.width - 4, y: size.height - 2), anchor: .bottomTrailing)
    }

    private func line(_ values: [Float], x: (Double) -> CGFloat, y: (Float) -> CGFloat) -> Path {
        var path = Path()
        var drawing = false
        for (i, f) in display.frequencies.enumerated() {
            guard values[i].isFinite else {
                drawing = false
                continue
            }
            let p = CGPoint(x: x(f), y: y(values[i]))
            if drawing { path.addLine(to: p) } else { path.move(to: p) }
            drawing = true
        }
        return path
    }
}

/// The stitched waterfall: one line per pass, newest at the top, with the
/// pass in progress as the top line.
private struct ScanPassWaterfall: View {
    let display: ScanDisplay
    let colors: WaterfallColors

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            var lines: [[Float]] = [display.currentPass]
            for row in display.passRows.reversed() {
                lines.append(row.map { $0 == 0 ? Float.nan : DisplayHistory.level(byte: $0) })
            }
            let finite: [Float] = lines.flatMap { $0 }.filter { $0.isFinite }
            guard let lowest = finite.min(), let highest = finite.max() else { return }
            let scale = DisplayScale(floorDB: lowest, ceilingDB: highest + 3)
            let shifted: [[Float]] = lines.map { line in line.map { $0.isFinite ? $0 : lowest } }
            guard let image = WaterfallImage.make(lines: shifted, columns: shifted[0].count, scale: scale, colors: colors) else { return }
            let rowHeight: CGFloat = max(size.height / CGFloat(max(lines.count, 40)), 1)
            let picture = Image(decorative: image, scale: 1).interpolation(.none)
            context.draw(picture, in: CGRect(x: 0, y: 0, width: size.width, height: rowHeight * CGFloat(lines.count)))
        }
    }
}

// MARK: Bands

private struct ScanBandsView: View {
    let controller: StationController

    var body: some View {
        if let display = controller.scanDisplay, !display.bands.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Table(display.bands) {
                    TableColumn("Band") { band in Text(band.name) }
                        .width(min: 80, ideal: 110)
                    TableColumn("Range") { band in
                        Text(ScanFormat.range(band.lowerHz, band.upperHz)).monospacedDigit()
                    }
                    .width(min: 140, ideal: 190)
                    TableColumn("Floor") { band in
                        Text(String(format: "%.1f %@", band.floorDB, band.unit)).monospacedDigit()
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Density") { band in
                        Text(band.densityDBmPerHz.map { String(format: "%.1f dBm/Hz", $0) } ?? "").monospacedDigit()
                    }
                    .width(min: 80, ideal: 100)
                    TableColumn("ITU-R P.372") { band in
                        Text(band.noise?.summary ?? "needs calibration")
                            .foregroundStyle(band.noise == nil ? Color.secondary : Color.primary)
                    }
                    .width(min: 120, ideal: 220)
                    TableColumn("Spread") { band in
                        Text(String(format: "%.1f dB", band.floorSpreadDB)).monospacedDigit()
                    }
                    .width(min: 50, ideal: 60)
                    TableColumn("Occupancy") { band in
                        Text(String(format: "%.1f %%", band.occupancy * 100)).monospacedDigit()
                    }
                    .width(min: 60, ideal: 75)
                    TableColumn("Busy") { band in
                        Text(String(format: "%.0f %%", band.busyFraction * 100)).monospacedDigit()
                    }
                    .width(min: 45, ideal: 55)
                    TableColumn("Carriers") { band in
                        Text("\(band.hits)").monospacedDigit()
                    }
                    .width(min: 45, ideal: 55)
                }
                Text("Floor: median of the columns' noise floors. Spread: 10 to 90 % of the floor across the band. Occupancy: share of time above the floor plus the occupancy threshold; busy: share of frequencies occupied over half the time. The P.372 comparison needs an amplitude calibration and fixed gain; its curves are for a short lossless monopole, so a real antenna reads lower.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .bottom], 8)
        } else {
            Text("Band noise and occupancy appear here once a scan has visited its ranges.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Carriers found

private struct ScanHitRow: Identifiable {
    let hit: ScanHit
    var id: Int { hit.id }
    var frequency: Double { hit.centerHz }
    var bandwidth: Double { hit.bandwidthHz }
    var level: Double { hit.peakLevelDB }
    var snr: Double { hit.snrDB }
    var duty: Double { hit.visitDutyCycle }
    var lastSeen: Double { hit.lastSeen }
}

private struct ScanHitsView: View {
    let controller: StationController
    @State private var sortOrder = [KeyPathComparator(\ScanHitRow.frequency)]
    @State private var selection: ScanHitRow.ID?

    var body: some View {
        let hits: [ScanHit] = controller.scanDisplay?.hits ?? []
        let offset: Double = controller.scanDisplay?.unitOffsetDB ?? 0
        let unit: String = controller.scanDisplay?.unit ?? "dBFS"
        let rows: [ScanHitRow] = hits.map { ScanHitRow(hit: $0) }.sorted(using: sortOrder)
        VStack(alignment: .leading, spacing: 6) {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Frequency", value: \.frequency) { row in
                    Text(FrequencyFormatting.string(hertz: row.frequency, decimals: 3)).monospacedDigit()
                }
                .width(min: 100, ideal: 120)
                TableColumn("± (1σ)") { row in
                    Text(row.hit.frequencyUncertaintyHz.map { FrequencyFormatting.string(hertz: $0, decimals: 0) } ?? "").monospacedDigit()
                }
                .width(min: 50, ideal: 65)
                TableColumn("Width", value: \.bandwidth) { row in
                    Text(FrequencyFormatting.string(hertz: row.bandwidth)).monospacedDigit()
                }
                .width(min: 60, ideal: 80)
                TableColumn("Peak", value: \.level) { row in
                    Text(String(format: "%.1f %@", row.level + offset, unit)).monospacedDigit()
                }
                .width(min: 70, ideal: 85)
                TableColumn("SNR", value: \.snr) { row in
                    Text(String(format: "%.0f dB", row.snr)).monospacedDigit()
                }
                .width(min: 45, ideal: 55)
                TableColumn("Seen", value: \.duty) { row in
                    Text("\(row.hit.visitsSeen) of \(max(row.hit.visitsChecked, row.hit.visitsSeen)) visits").monospacedDigit()
                }
                .width(min: 80, ideal: 100)
                TableColumn("Measured") { row in
                    Text(measured(row.hit))
                }
                .width(min: 80, ideal: 120)
                TableColumn("Last seen", value: \.lastSeen) { row in
                    Text(Date(timeIntervalSinceReferenceDate: row.lastSeen), style: .time).monospacedDigit()
                }
                .width(min: 70, ideal: 80)
            }
            .contextMenu(forSelectionType: ScanHitRow.ID.self) { ids in
                if let id = ids.first, let hit = hits.first(where: { $0.id == id }) {
                    Button("Stop Scan and Tune Here") { controller.tune(toScanHit: hit) }
                }
            } primaryAction: { ids in
                if let id = ids.first, let hit = hits.first(where: { $0.id == id }) { controller.tune(toScanHit: hit) }
            }
            Text("Seen: how many visits to its frequency found it, a first look at how intermittent it is. Measured: precision targets met, and the modulation measured by the inventory. Double-click to stop the scan and tune there.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding([.horizontal, .bottom], 8)
    }

    private func measured(_ hit: ScanHit) -> String {
        var parts: [String] = []
        parts.append(hit.converged ? "targets met" : "short")
        if hit.characterized { parts.append("modulation") }
        if hit.intermittent { parts.append("came and went") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Saved

private struct ScanSavedView: View {
    @Bindable var scans: ScanStore

    var body: some View {
        if scans.records.isEmpty {
            Text("Every scan's results are saved here when it stops.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(Array(scans.records.reversed())) { record in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name).font(.headline)
                            Text(summary(record)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { scans.remove(id: record.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete these results")
                    }
                }
            }
        }
    }

    private func summary(_ r: ScanSurveyRecord) -> String {
        var parts: [String] = [ScanRunner.describeRanges(r.plan.mergedRanges)]
        parts.append("\(r.stepCount) steps")
        parts.append("\(r.passes) passes")
        parts.append("\(r.visits) visits")
        parts.append("\(r.hits.count) carriers")
        parts.append(HistoryFormat.seconds(r.ended.timeIntervalSince(r.started)))
        if let model = r.receiverModel { parts.append(model) }
        if let antenna = r.antennaName { parts.append(antenna) }
        return parts.joined(separator: " · ")
    }
}
#endif
