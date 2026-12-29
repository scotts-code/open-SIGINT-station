// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import Charts
import SIGINTProfiles
import SwiftUI

/// The chain over a span of frequencies: gain to the receiver, and
/// optionally each stage's own gain and the system noise figure, with the
/// "At a frequency" point drawn as a cursor that can be dragged.
struct ChainResponseSection: View {
    let controller: StationController
    @Binding var probeMHz: Double
    @State private var lowerMHz: Double?
    @State private var upperMHz: Double?
    @State private var logScale: Bool?
    @State private var showStages = false
    @State private var showNoiseFigure = true

    private static let points = 240

    var body: some View {
        Section("Over a frequency range") {
            if let analysis = controller.chainAnalysis {
                let span = currentSpan
                HStack(spacing: 8) {
                    Text("From")
                    TextField("From", value: lowerBinding, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                    Text("to")
                    TextField("To", value: upperBinding, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                    Text("MHz").foregroundStyle(.secondary)
                    Spacer()
                    Button("Whole Input") { lowerMHz = nil; upperMHz = nil; logScale = nil }
                        .help("Show the full tuning range of this receiver input.")
                }
                HStack(spacing: 16) {
                    Toggle("Log frequency scale", isOn: logBinding)
                    Toggle("Each stage", isOn: $showStages)
                    Toggle("System noise figure", isOn: $showNoiseFigure)
                }
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
                chart(analysis, span: span)
                    .frame(height: 240)
                Text("Drag on the graph to move the frequency used under At a frequency. Order does not change the gain, but it does change the noise figure: a preamp before a long cable keeps the noise figure low, after it the cable's loss adds straight on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Open a receiver to see the chain over frequency.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Chart

    private struct Point: Identifiable {
        let id: Int
        let series: String
        let mhz: Double
        let db: Double
    }

    private func chart(_ analysis: ChainAnalysis, span: ClosedRange<Double>) -> some View {
        let useLog = logBinding.wrappedValue && span.lowerBound > 0
        let freqs = Self.frequencies(span, log: useLog)
        let total = freqs.enumerated().map { i, f in
            Point(id: i, series: "Gain to the receiver", mhz: f, db: analysis.gainDB(atHz: f * 1e6))
        }
        let noise: [Point] = showNoiseFigure ? freqs.enumerated().compactMap { i, f in
            analysis.systemNoiseFigureDB(atHz: f * 1e6).map {
                Point(id: i, series: "System noise figure", mhz: f, db: $0)
            }
        } : []
        let stages: [Point] = showStages ? analysis.components.enumerated().flatMap { n, part in
            freqs.enumerated().map { i, f in
                Point(id: n * Self.points + i, series: "\(n + 1). \(part.name)", mhz: f, db: part.gainDB(atHz: f * 1e6))
            }
        } : []
        let probe = min(max(probeMHz, span.lowerBound), span.upperBound)
        let probeGain = analysis.gainDB(atHz: probe * 1e6)

        return Chart {
            ForEach(stages) { p in
                LineMark(x: .value("Frequency", p.mhz), y: .value("dB", p.db), series: .value("Series", p.series))
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ForEach(noise) { p in
                LineMark(x: .value("Frequency", p.mhz), y: .value("dB", p.db), series: .value("Series", p.series))
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(total) { p in
                LineMark(x: .value("Frequency", p.mhz), y: .value("dB", p.db), series: .value("Series", p.series))
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            RuleMark(x: .value("Frequency", probe))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1))
                .annotation(position: .top, alignment: .center) {
                    Text("\(String(format: "%g", probe)) MHz: \(CalibrationFormat.db(probeGain))")
                        .font(.caption)
                        .padding(.horizontal, 4)
                        .background(.background.opacity(0.8))
                }
        }
        .chartXScale(domain: span, type: useLog ? .log : .linear)
        .chartXAxisLabel("MHz")
        .chartYAxisLabel("dB")
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                guard let frame = proxy.plotFrame else { return }
                                let x = drag.location.x - geometry[frame].origin.x
                                if let mhz: Double = proxy.value(atX: x) {
                                    probeMHz = Self.rounded(min(max(mhz, span.lowerBound), span.upperBound))
                                }
                            }
                    )
            }
        }
    }

    // MARK: Span

    /// The receiver input's tuning range, in MHz.
    private var inputSpan: ClosedRange<Double> {
        guard let profile = controller.activeProfile else { return 0.1...30 }
        let inputName = controller.displayedSettings?.inputName
        let ranges = profile.inputs.first(where: { $0.name == inputName }).map { [$0.range] } ?? profile.frequencyRanges
        guard let lower = ranges.map(\.lowerHz).min(), let upper = ranges.map(\.upperHz).max(), upper > lower else {
            return 0.1...30
        }
        return max(lower, 1e3) / 1e6 ... upper / 1e6
    }

    private var currentSpan: ClosedRange<Double> {
        let whole = inputSpan
        let lower = lowerMHz ?? whole.lowerBound
        let upper = upperMHz ?? whole.upperBound
        return upper > lower ? lower...upper : whole
    }

    private var lowerBinding: Binding<Double> {
        Binding(get: { currentSpan.lowerBound }, set: { lowerMHz = max($0, 0) })
    }

    private var upperBinding: Binding<Double> {
        Binding(get: { currentSpan.upperBound }, set: { upperMHz = max($0, 0) })
    }

    /// Log scale by default when the span covers more than a decade.
    private var logBinding: Binding<Bool> {
        Binding(get: {
            if let logScale { return logScale }
            let span = currentSpan
            return span.lowerBound > 0 && span.upperBound / span.lowerBound > 10
        }, set: { logScale = $0 })
    }

    private static func frequencies(_ span: ClosedRange<Double>, log: Bool) -> [Double] {
        (0..<points).map { i in
            let t = Double(i) / Double(points - 1)
            if log {
                return span.lowerBound * Foundation.pow(span.upperBound / span.lowerBound, t)
            }
            return span.lowerBound + t * (span.upperBound - span.lowerBound)
        }
    }

    /// Three significant figures, so a dragged frequency reads cleanly.
    private static func rounded(_ mhz: Double) -> Double {
        guard mhz > 0 else { return mhz }
        let scale = Foundation.pow(10, 2 - Foundation.floor(Foundation.log10(mhz)))
        return (mhz * scale).rounded() / scale
    }
}
#endif
