// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SwiftUI

/// The inspector's Background tab: what the noise floor looks like and how
/// it behaves, with surveys saved for comparing places and times.
struct BackgroundPanel: View {
    let station: StationController
    @Bindable var inspector: InspectorController
    @State private var surveyName = ""

    private static let lengths: [Double?] = [60, 300, 900, 3_600, nil]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            controls
            LevelPlaneControl(controller: station)
            if let stats = inspector.background {
                percentileSection(stats)
                floorSection(stats)
            } else {
                Text("Compute to see the percentile spectrum, the noise floor over time, occupancy and amplitude statistics.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let amplitude = inspector.amplitude {
                amplitudeSection(amplitude)
            } else if inspector.background != nil {
                Text("No raw signal for this band, so no amplitude statistics: the IQ buffer may not reach back that far.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            surveySection
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("History", selection: $inspector.backgroundSeconds) {
                    ForEach(Self.lengths, id: \.self) { seconds in
                        Text(seconds.map { "Last " + HistoryFormat.seconds($0) } ?? "All").tag(seconds)
                    }
                }
                .frame(width: 180)
                Stepper(String(format: "Occupied above floor + %.0f dB", inspector.occupancyThresholdDB),
                        value: $inspector.occupancyThresholdDB, in: 1 ... 30, step: 1)
                Spacer()
                Button("Compute") { Task { await inspector.computeBackground() } }
                    .buttonStyle(.borderedProminent)
            }
            HStack {
                Button("Pick Quiet Zones") { station.pickQuietZones() }
                    .help("Finds the steadiest, lowest segments on screen; the floor, trace, impulse marks and modulation spectrum then use them.")
                Button("Add Band as Zone") { station.addBackgroundZone(inspector.band) }
                    .help("Uses this window's band as a background zone.")
                Text(zoneText).font(.caption).foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
    }

    private var zoneText: String {
        let zones = station.activeBackgroundZones
        if zones.isEmpty { return "No background zones: the floor uses the whole span." }
        return "\(zones.count) background zone\(zones.count == 1 ? "" : "s") in use (teal on the waterfall)."
    }

    private var unitText: String {
        if let offset = station.levelCalibrationOffset {
            return String(format: "%@ (calibrated, %+.1f dB from dBFS)", station.calibratedLevelUnit, offset)
        }
        return "dBFS (no amplitude calibration, or gain not fixed)"
    }

    // MARK: Sections

    private func percentileSection(_ stats: BackgroundStatistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Percentile spectrum").font(.headline)
            Text("Each column's level distribution over \(HistoryFormat.seconds(stats.duration)) (\(stats.lineCount) lines): 10–90 % band, median line, 5 % and 95 % thin. Bars below: share of time above the occupancy threshold. Levels in \(unitText).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PercentilePlot(stats: stats, zones: station.activeBackgroundZones, band: inspector.band,
                           comparison: comparisonSurvey, offsetDB: Float(station.levelCalibrationOffset ?? 0))
                .frame(height: 200)
            Text(String(format: "Noise floor %.1f %@. Occupied: %.1f %% of the span on average.",
                        stats.noiseFloorDB + Float(station.levelCalibrationOffset ?? 0),
                        station.levelCalibrationOffset == nil ? "dBFS" : station.calibratedLevelUnit,
                        100 * Self.mean(stats.occupancy)))
                .font(.caption)
                .monospacedDigit()
        }
    }

    private func floorSection(_ stats: BackgroundStatistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Noise floor over time").font(.headline)
            FloorPlot(times: stats.floorTimes, values: stats.floorDB, occupancy: stats.lineOccupancy)
                .frame(height: 120)
            Text(floorText(stats)).font(.caption).monospacedDigit()
        }
    }

    private func floorText(_ stats: BackgroundStatistics) -> String {
        var text = String(format: "Floor varies %.1f dB (10–90 %%).", stats.floorSpreadDB)
        if let drift = stats.floorDriftDBPerHour {
            text += String(format: " Drift %+.1f dB per hour.", drift)
        } else {
            text += " Drift needs at least a minute of history."
        }
        text += " Gray: share of the span occupied, per line."
        return text
    }

    private func amplitudeSection(_ stats: AmplitudeStatistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Amplitude statistics of this band").font(.headline)
            Text("How often the power exceeds each level above its mean (APD/CCDF). Gaussian noise follows the gray Rayleigh line; impulsive noise has a tail to the right of it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CCDFPlot(stats: stats, reference: comparisonSurvey?.amplitude)
                .frame(height: 180)
            Text(amplitudeText(stats)).font(.caption).monospacedDigit()
        }
    }

    private func amplitudeText(_ stats: AmplitudeStatistics) -> String {
        var text = stats.verdict.name + ". "
        text += String(format: "Kurtosis %.2f (Gaussian 3.00), Vd %.2f dB (Gaussian %.2f), peak to average %.1f dB",
                       stats.kurtosis, stats.vdDB, AmplitudeStatistics.gaussianVdDB, stats.peakToAverageDB)
        if let rare = stats.level0_01PercentDB { text += String(format: ", 0.01 %% level %.1f dB above mean", rare) }
        if inspector.amplitudeRate > 0 {
            text += ", over " + HistoryFormat.seconds(Double(stats.sampleCount) / inspector.amplitudeRate)
        }
        return text + "."
    }

    // MARK: Surveys

    private var comparisonSurvey: BackgroundSurvey? { station.backgroundSurveys.survey(id: inspector.compareSurveyID) }

    private var surveySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Surveys").font(.headline)
            Text("Saved with receiver, antenna and gain, never a serial number or location.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Survey name, such as Home, evening", text: $surveyName)
                    .frame(width: 260)
                Button("Save Survey") {
                    inspector.saveSurvey(name: surveyName)
                    surveyName = ""
                }
                .disabled(inspector.background == nil)
                .help("Saves the spectrum statistics (floor, percentiles, occupancy), no I/Q or audio.")
                Picker("Compare with", selection: $inspector.compareSurveyID) {
                    Text("Nothing").tag(UUID?.none)
                    ForEach(station.backgroundSurveys.surveys) { survey in
                        Text(survey.name).tag(Optional(survey.id))
                    }
                }
                .frame(width: 240)
                if let survey = comparisonSurvey {
                    Button("Delete") {
                        inspector.compareSurveyID = nil
                        station.backgroundSurveys.remove(id: survey.id)
                    }
                }
            }
            if let text = comparisonText { Text(text).font(.caption).monospacedDigit() }
        }
    }

    private var comparisonText: String? {
        guard let reference = comparisonSurvey, let stats = inspector.background else { return nil }
        let current = station.makeSurvey(name: "now", statistics: stats,
                                         amplitude: inspector.amplitude.map {
                                             BackgroundSurvey.AmplitudeSummary($0, band: inspector.band, sampleRate: inspector.amplitudeRate)
                                         })
        guard let comparison = SurveyComparison(survey: current, reference: reference) else {
            return "\(reference.name) covers other frequencies: nothing to compare."
        }
        var text = "Against \(reference.name)"
        if let model = reference.receiverModel { text += " (\(model)" + (reference.antennaName.map { ", \($0)" } ?? "") + ")" }
        text += String(format: ": median level %+.1f dB, floor %+.1f dB", comparison.medianDeltaDB, comparison.floorDeltaDB)
        if let k = comparison.kurtosisDelta { text += String(format: ", kurtosis %+.2f", k) }
        text += ". Gray in the plots."
        if !comparison.sameUnits { text += " Units differ (\(current.unit) against \(reference.unit)): compare shapes only." }
        return text
    }

    static func mean(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        var sum: Float = 0
        for v in values { sum += v }
        return sum / Float(values.count)
    }
}

// MARK: Plots

private struct PercentilePlot: View {
    let stats: BackgroundStatistics
    let zones: [ClosedRange<Double>]
    let band: ClosedRange<Double>
    let comparison: BackgroundSurvey?
    let offsetDB: Float

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let low = stats.span.lowerBound, high = stats.span.upperBound
            let plotHeight: CGFloat = size.height - 24
            let median: [Float] = stats.curve(0.5) ?? []
            let p10: [Float] = stats.curve(0.1) ?? median
            let p90: [Float] = stats.curve(0.9) ?? median
            let p5: [Float] = stats.curve(0.05) ?? p10
            let p95: [Float] = stats.curve(0.95) ?? p90
            let finiteLow: [Float] = p5.filter { $0.isFinite }
            let finiteHigh: [Float] = p95.filter { $0.isFinite }
            let bottom: Float = (finiteLow.min() ?? -120) + offsetDB - 3
            let top: Float = (finiteHigh.max() ?? -60) + offsetDB + 3
            func x(_ f: Double) -> CGFloat { CGFloat((f - low) / max(high - low, 1)) * size.width }
            func y(_ db: Float) -> CGFloat {
                let fraction = CGFloat((db + offsetDB - bottom) / max(top - bottom, 1))
                return plotHeight - fraction * plotHeight
            }
            // Zones and this window's band.
            for zone in zones {
                let rect = CGRect(x: x(zone.lowerBound), y: 0, width: max(x(zone.upperBound) - x(zone.lowerBound), 1), height: plotHeight)
                context.fill(Path(rect), with: .color(Color.teal.opacity(0.15)))
            }
            let bandRect = CGRect(x: x(band.lowerBound), y: 0, width: max(x(band.upperBound) - x(band.lowerBound), 1), height: plotHeight)
            context.stroke(Path(bandRect), with: .color(Color.white.opacity(0.25)), lineWidth: 1)
            context.draw(Text("this window's band").font(.caption2).foregroundColor(.white.opacity(0.55)),
                         at: CGPoint(x: bandRect.midX, y: 3), anchor: .top)
            // 10-90 % band.
            var area = Path()
            for (i, f) in stats.frequencies.enumerated() where p90[i].isFinite {
                let p = CGPoint(x: x(f), y: y(p90[i]))
                if area.isEmpty { area.move(to: p) } else { area.addLine(to: p) }
            }
            for (i, f) in stats.frequencies.enumerated().reversed() where p10[i].isFinite {
                area.addLine(to: CGPoint(x: x(f), y: y(p10[i])))
            }
            area.closeSubpath()
            context.fill(area, with: .color(Color.cyan.opacity(0.25)))
            context.stroke(line(p5, x: x, y: y), with: .color(Color.cyan.opacity(0.4)), lineWidth: 0.5)
            context.stroke(line(p95, x: x, y: y), with: .color(Color.cyan.opacity(0.4)), lineWidth: 0.5)
            if let comparison {
                var path = Path()
                for (i, f) in comparison.frequencies.enumerated() {
                    let p = CGPoint(x: x(f), y: y(comparison.median[i] - offsetDB))
                    if path.isEmpty { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(Color.gray), lineWidth: 1)
            }
            context.stroke(line(median, x: x, y: y), with: .color(Color.yellow), lineWidth: 1)
            // Occupancy bars.
            let barTop = plotHeight + 4
            let barHeight: CGFloat = 18
            let width = size.width / CGFloat(max(stats.occupancy.count, 1))
            for (i, share) in stats.occupancy.enumerated() where share > 0 {
                let h = CGFloat(share) * barHeight
                let rect = CGRect(x: CGFloat(i) * width, y: barTop + barHeight - h, width: max(width, 1), height: h)
                context.fill(Path(rect), with: .color(Color.orange.opacity(0.8)))
            }
            let topLabel = Text(String(format: "%.0f dB", top)).font(.caption2).foregroundColor(.white.opacity(0.7))
            context.draw(topLabel, at: CGPoint(x: 4, y: 2), anchor: .topLeading)
            let bottomLabel = Text(String(format: "%.0f dB", bottom)).font(.caption2).foregroundColor(.white.opacity(0.7))
            context.draw(bottomLabel, at: CGPoint(x: 4, y: plotHeight - 2), anchor: .bottomLeading)
        }
    }

    private func line(_ values: [Float], x: (Double) -> CGFloat, y: (Float) -> CGFloat) -> Path {
        var path = Path()
        for (i, f) in stats.frequencies.enumerated() where values[i].isFinite {
            let p = CGPoint(x: x(f), y: y(values[i]))
            if path.isEmpty { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

private struct FloorPlot: View {
    let times: [Double]
    let values: [Float]
    let occupancy: [Float]

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let first = times.first, let last = times.last, last > first else { return }
            let finite: [Float] = values.filter { $0.isFinite }
            let lowest: Float = finite.min() ?? 0
            let highest: Float = finite.max() ?? 0
            // At least 10 dB tall, around the middle of the values, so a
            // fraction of a dB of wobble doesn't look like big jumps.
            let middle: Float = (lowest + highest) / 2
            let half: Float = max((highest - lowest) / 2 + 1, 5)
            let low: Float = middle - half
            let high: Float = middle + half
            func x(_ t: Double) -> CGFloat { CGFloat((t - first) / (last - first)) * size.width }
            var share = Path()
            var floor = Path()
            for i in times.indices {
                let px = x(times[i])
                let sy = size.height - CGFloat(occupancy[i]) * size.height
                let fy = size.height - CGFloat((values[i] - low) / max(high - low, 0.1)) * size.height
                if i == 0 {
                    share.move(to: CGPoint(x: px, y: sy))
                    floor.move(to: CGPoint(x: px, y: fy))
                } else {
                    share.addLine(to: CGPoint(x: px, y: sy))
                    floor.addLine(to: CGPoint(x: px, y: fy))
                }
            }
            context.stroke(share, with: .color(Color.gray.opacity(0.6)), lineWidth: 1)
            context.stroke(floor, with: .color(Color.green), lineWidth: 1)
            let label = Text(String(format: "%.1f to %.1f dB · %@ · plot %.0f dB tall", lowest, highest,
                                    HistoryFormat.seconds(last - first), high - low))
                .font(.caption2).foregroundColor(.white.opacity(0.7))
            context.draw(label, at: CGPoint(x: 4, y: 2), anchor: .topLeading)
        }
    }
}

private struct CCDFPlot: View {
    let stats: AmplitudeStatistics
    let reference: BackgroundSurvey.AmplitudeSummary?

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let lowDB: Double = stats.levelsDB.first ?? -30
            let highDB: Double = stats.levelsDB.last ?? 20
            let minLog: Double = -6
            func x(_ db: Double) -> CGFloat { CGFloat((db - lowDB) / max(highDB - lowDB, 1)) * size.width }
            func y(_ p: Double) -> CGFloat {
                let l = log10(max(p, 1e-6))
                return CGFloat(-l / -minLog) * size.height
            }
            // Decade grid.
            for decade in 1 ... 5 {
                let gy = y(pow(10, Double(-decade)))
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: gy))
                grid.addLine(to: CGPoint(x: size.width, y: gy))
                context.stroke(grid, with: .color(Color.white.opacity(0.12)), lineWidth: 0.5)
            }
            var rayleigh = Path()
            var started = false
            var db = lowDB
            while db <= highDB {
                let p = AmplitudeStatistics.rayleighExceedance(db)
                if p >= 1e-6 {
                    let point = CGPoint(x: x(db), y: y(p))
                    if started { rayleigh.addLine(to: point) } else { rayleigh.move(to: point); started = true }
                }
                db += 0.25
            }
            context.stroke(rayleigh, with: .color(Color.gray), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            if let reference {
                context.stroke(curve(reference.levelsDB, reference.exceedance, x: x, y: y), with: .color(Color.gray), lineWidth: 1)
            }
            context.stroke(curve(stats.levelsDB, stats.exceedance, x: x, y: y), with: .color(Color.orange), lineWidth: 1.5)
            let label = Text(String(format: "dB above mean power, %.0f to %+.0f; probability 1 to 10⁻⁶", lowDB, highDB))
                .font(.caption2).foregroundColor(.white.opacity(0.7))
            context.draw(label, at: CGPoint(x: 4, y: size.height - 2), anchor: .bottomLeading)
        }
    }

    private func curve(_ levels: [Double], _ probabilities: [Double], x: (Double) -> CGFloat, y: (Double) -> CGFloat) -> Path {
        var path = Path()
        for i in levels.indices where probabilities[i] > 0 {
            let point = CGPoint(x: x(levels[i]), y: y(probabilities[i]))
            if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
#endif
