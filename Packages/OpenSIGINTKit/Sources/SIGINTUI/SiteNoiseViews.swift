// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI) && canImport(Charts)
import Charts
import SIGINTCore
import SIGINTMeasure
import SwiftUI
import UniformTypeIdentifiers

/// The guided site noise survey: measure with the antenna, unplug it,
/// measure again, and see what came from where.
struct SiteNoiseSurveyView: View {
    let controller: StationController

    var body: some View {
        let interference = controller.interference
        let survey = interference.survey
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Unplugging the antenna shows which noise your receiver makes itself and which arrives from outside.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                obstacle(interference)
                OverloadNote(controller: controller)
                HStack {
                    measureButton(survey.connected == nil ? "1. Measure with Antenna" : "Redo with Antenna", half: .connected, enabled: true)
                    measureButton(survey.unplugged == nil ? "2. Measure Unplugged" : "Redo Unplugged", half: .unplugged,
                                  enabled: survey.connected != nil)
                    Button("Restart Survey") { interference.restartSurvey() }
                        .disabled(survey.connected == nil || survey.measuring != nil)
                        .help("Clears both measurements and starts from step 1.")
                }
                if survey.measuring != nil { ProgressView("Measuring…", value: survey.progress).frame(maxWidth: 260) }
                step(1, "Antenna connected", done: survey.isDone(.connected)) {
                    Text("Tune where you want to survey and leave the tuning and gain alone until both steps are done.")
                    settings(survey.connected, outdated: survey.outdated == .connected)
                }
                step(2, "Antenna unplugged", done: survey.isDone(.unplugged)) {
                    Text("Unplug the antenna cable at the receiver. If you have a 50 Ω terminator, put it on the input instead.")
                    settings(survey.unplugged, outdated: survey.outdated == .unplugged)
                }
                if let problem = survey.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if let report = survey.report, let connected = survey.connected, let unplugged = survey.unplugged {
                    Divider()
                    SiteNoiseReportView(report: report, connected: connected, unplugged: unplugged)
                }
                footer(interference)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func obstacle(_ interference: InterferenceController) -> some View {
        switch interference.surveyObstacle {
        case .noReceiver?:
            Label("Start a receiver first. A recording can't be surveyed.", systemImage: "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(.orange)
        case .automaticGain?:
            HStack {
                Label("Receiver AGC is on. It would change the gain between the two steps and spoil the comparison.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Turn AGC Off") { interference.fixGain() }
            }
        case nil:
            EmptyView()
        }
    }

    private func step(_ number: Int, _ title: String, done: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? Color.green : Color.accentColor)
                .accessibilityLabel(done ? "Step \(number), done" : "Step \(number)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What a half was measured at, so that a difference can be seen.
    @ViewBuilder
    private func settings(_ measurement: SiteNoiseMeasurement?, outdated: Bool) -> some View {
        if let measurement {
            Text((outdated ? "Out of date. Measured at " : "Measured at ") + measurement.conditions)
                .font(.caption)
                .foregroundStyle(outdated ? Color.orange : Color.secondary)
        }
    }

    private func measureButton(_ title: String, half: SiteNoiseSurveyState.Half, enabled: Bool) -> some View {
        let interference = controller.interference
        return Button(title) { half == .connected ? interference.measureConnected() : interference.measureUnplugged() }
            .disabled(!enabled || interference.survey.measuring != nil || interference.surveyObstacle != nil)
            .help(half == .connected ? "Measures with the antenna connected and keeps the unplugged measurement."
                                     : "Measures with the antenna unplugged and keeps the one with the antenna.")
    }

    private func footer(_ interference: InterferenceController) -> some View {
        HStack {
            #if os(macOS)
            if let report = interference.survey.report, let connected = interference.survey.connected {
                Button("Save Report…") {
                    DecoderPanels.save(text: SiteNoiseText.summary(report, measurement: connected), type: .plainText,
                                       name: SiteNoiseText.reportName(center: connected.centerFrequency,
                                                                      date: interference.survey.finished ?? Date()))
                }
            }
            #endif
            Spacer()
            if interference.ownLineCount > 0 {
                Text("\(interference.ownLineCount) of this receiver's own lines known").font(.caption).foregroundStyle(.secondary)
                Button("Forget") { interference.forgetOwnLines() }
                    .controlSize(.small)
                    .help("Forgets the lines learned for this receiver. Survey again to relearn them.")
            }
        }
    }
}

/// What the comparison found.
private struct SiteNoiseReportView: View {
    let report: SiteNoiseReport
    let connected: SiteNoiseMeasurement
    let unplugged: SiteNoiseMeasurement

    /// Most single lines listed in each group.
    private static let shown = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(SiteNoiseText.headline(report)).font(.title3).bold()
                Text(SiteNoiseText.advice(report))
            }
            .fixedSize(horizontal: false, vertical: true)
            SiteNoiseChart(connected: connected, unplugged: unplugged).frame(height: 200)
            group("Local interference", "Evenly spaced lines that go when the antenna does.",
                  report.localCombs.map(describe))
            group("Arrives by the antenna: signals or local noise",
                  "These could be stations or nearby equipment. Listen to them, or move the antenna and see which change.",
                  report.stationCombs.map(describe) + report.wideSignals.map(describe) + lines(report.antennaLines))
            group("The receiver's own", "Still there with nothing connected. The app marks these at this tuning from now on.",
                  report.receiverCombs.map(describe) + lines(report.receiverLines))
        }
    }

    private func group(_ title: String, _ explanation: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if items.isEmpty { Text("None found").font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(items.enumerated()), id: \.offset) { item in Text(item.element).font(.callout).monospacedDigit() }
        }
    }

    private func describe(_ comb: SpectralComb) -> String {
        let cause = CombCauses.suggest(for: comb)[0]
        return "\(InterferenceFormat.title(comb)), \(comb.allLines.count) lines. \(cause.confidence.name): \(cause.name)"
    }

    private func describe(_ wide: WideSignal) -> String {
        String(format: "%.3f MHz, about %.0f kHz wide, %.0f dB above the floor", wide.center / 1e6, wide.width / 1e3, wide.heightDB)
    }

    private func lines(_ lines: [SpectralLine]) -> [String] {
        let strongest = lines.sorted { $0.heightDB > $1.heightDB }.prefix(Self.shown).sorted { $0.frequency < $1.frequency }
        var out = strongest.map { String(format: "%.4f MHz, %.0f dB above the floor", $0.frequency / 1e6, $0.heightDB) }
        if lines.count > Self.shown { out.append("and \(lines.count - Self.shown) weaker lines") }
        return out
    }
}

/// Both spectra, each column showing its strongest bin so thin lines stay visible.
private struct SiteNoiseChart: View {
    private struct Point: Identifiable {
        var id: Int
        var frequency: Double
        var level: Double
        var half: String
    }

    private let points: [Point]
    private let range: ClosedRange<Double>

    init(connected: SiteNoiseMeasurement, unplugged: SiteNoiseMeasurement) {
        range = (connected.range.lowerBound / 1e6) ... (connected.range.upperBound / 1e6)
        points = Self.columns(connected, "Antenna connected", firstID: 0) + Self.columns(unplugged, "Antenna unplugged", firstID: 100_000)
    }

    private static func columns(_ m: SiteNoiseMeasurement, _ name: String, firstID: Int) -> [Point] {
        let count = 400
        let low = max(Int(m.spectrum.bin(of: m.range.lowerBound)), 0)
        let high = min(Int(m.spectrum.bin(of: m.range.upperBound)), m.spectrum.levelsDB.count)
        let per = max((high - low) / count, 1)
        return stride(from: low, to: high - per + 1, by: per).enumerated().map { index, start in
            let top = m.spectrum.levelsDB[start ..< start + per].max() ?? -300
            return Point(id: firstID + index, frequency: m.spectrum.frequency(ofBin: Double(start) + Double(per) / 2) / 1e6,
                         level: Double(top), half: name)
        }
    }

    var body: some View {
        Chart(points) { point in
            LineMark(x: .value("Frequency", point.frequency), y: .value("Level", point.level), series: .value("Antenna", point.half))
                .foregroundStyle(by: .value("Antenna", point.half))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartForegroundStyleScale(["Antenna connected": Color.orange, "Antenna unplugged": Color.blue])
        .chartXScale(domain: range)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxisLabel("MHz")
        .chartYAxisLabel("dBFS")
        .chartLegend(position: .top, alignment: .leading)
        .accessibilityLabel("Spectrum with the antenna connected and unplugged")
    }
}
#endif
