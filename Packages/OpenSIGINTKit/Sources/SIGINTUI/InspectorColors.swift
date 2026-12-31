// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay

/// Averages the inspector's waterfall over neighboring frequencies and
/// times. Noise jumps from cell to cell by 5 dB or more and hides a burst 2
/// or 3 dB stronger, whatever the colors. Averaged over a patch the noise
/// settles, and a burst at least as large as the patch stands out.
public enum WaterfallSmoothing: String, CaseIterable, Identifiable, Sendable {
    case off, light, medium, strong

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .medium: return "Medium"
        case .strong: return "Strong"
        }
    }

    /// The patch: lines high in a picture of up to 400, and its width as a
    /// part of the box's.
    var patch: (lines: Int, width: Double) {
        switch self {
        case .off: return (1, 0)
        case .light: return (3, 0.002)
        case .medium: return (7, 0.006)
        case .strong: return (15, 0.015)
        }
    }

    /// The patch's height in a picture of `rows` lines: the same part of a
    /// taller picture. Always odd, to have a middle.
    func height(rows: Int) -> Int {
        rows <= 400 ? patch.lines : 2 * Int((Double(patch.lines * rows) / 800).rounded(.down)) + 1
    }

    /// The patch in hertz and seconds, for a box shown in `rows` lines.
    func size(bandwidth: Double, lineInterval: Double, rows: Int) -> (hertz: Double, seconds: Double) {
        (patch.width * bandwidth, Double(height(rows: rows)) * lineInterval)
    }
}

/// How an inspector draws its waterfall. It changes the picture only, never
/// what is measured. A new inspector starts as the last one was left.
public struct WaterfallLook: Sendable, Equatable {
    /// Nil: the main display's.
    public var colorMap: ColorMap?
    public var smoothing = WaterfallSmoothing.off
    /// Takes each frequency's usual level away (see `NoiseLeveling`).
    public var levelsNoise = false
    public var shape = PictureShape.asOnWaterfall

    public init(colorMap: ColorMap? = nil, smoothing: WaterfallSmoothing = .off, levelsNoise: Bool = false,
                shape: PictureShape = .asOnWaterfall) {
        self.levelsNoise = levelsNoise
        self.colorMap = colorMap
        self.smoothing = smoothing
        self.shape = shape
    }
}

extension InspectorMath {
    /// Mean power around each cell, dBFS, over `height` lines and `width`
    /// bins (fewer at the edges). Lines of another length are left alone.
    static func smoothed(_ lines: [[Float]], height: Int, width: Int) -> [[Float]] {
        guard let count = lines.first?.count, count > 0, height > 1 || width > 1, lines.allSatisfy({ $0.count == count }) else { return lines }
        /// Running mean over `reach` values each side.
        let side = max(width, 1) / 2, above = max(height, 1) / 2
        let across = lines.map { line -> [Float] in
            var sums = [Double](repeating: 0, count: count + 1)
            for i in 0 ..< count { sums[i + 1] = sums[i] + pow(10, Double(line[i]) / 10) }
            return (0 ..< count).map { i in
                let a = max(i - side, 0), b = min(i + side + 1, count)
                return Float((sums[b] - sums[a]) / Double(b - a))
            }
        }
        var sum = [Double](repeating: 0, count: count)
        var from = 0, to = 0
        return lines.indices.map { row in
            let first = max(row - above, 0), last = min(row + above + 1, lines.count)
            while to < last {
                for i in 0 ..< count { sum[i] += Double(across[to][i]) }
                to += 1
            }
            while from < first {
                for i in 0 ..< count { sum[i] -= Double(across[from][i]) }
                from += 1
            }
            let n = Double(last - first)
            return (0 ..< count).map { Float(10 * log10(max(sum[$0] / n, 1e-30))) }
        }
    }

    static func smoothed(_ lines: [[Float]], _ smoothing: WaterfallSmoothing) -> [[Float]] {
        guard smoothing != .off, let count = lines.first?.count else { return lines }
        let width = max(Int((smoothing.patch.width * Double(count)).rounded()), 1)
        return smoothed(lines, height: smoothing.height(rows: lines.count), width: width)
    }

    /// Colors for a smoothed picture. The noise takes up only a decibel or
    /// two, so the range is narrow, and set by all but the strongest 2% of
    /// cells: one strong carrier would otherwise use up the colors.
    static func fittedScale(smoothed lines: [[Float]]) -> DisplayScale? {
        guard let levels = levels(lines) else { return nil }
        let noise = levels[Int(Double(levels.count - 1) * 0.2)], high = levels[Int(Double(levels.count - 1) * 0.98)]
        return DisplayScale(floorDB: noise - 1, ceilingDB: max(high + 1, noise + 4))
    }

    /// The levels the color sliders run over: all there is in the picture,
    /// in whole decibels, and a little beyond.
    static func sliderRange(_ lines: [[Float]]) -> ClosedRange<Double>? {
        guard let levels = levels(lines), let last = levels.last else { return nil }
        let low = Double(levels[levels.count / 100].rounded(.down)) - 5
        return low ... max(Double(last.rounded(.up)) + 5, low + 20)
    }

    /// Up to about 60,000 of the levels, sorted.
    private static func levels(_ lines: [[Float]]) -> [Float]? {
        let step = max(1, lines.reduce(0) { $0 + $1.count } / 60_000)
        var values: [Float] = []
        var i = 0
        for line in lines {
            for v in line {
                if i % step == 0, v.isFinite, v > -299 { values.append(v) }
                i += 1
            }
        }
        return values.count >= 2 ? values.sorted() : nil
    }
}

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI

/// Colors and smoothing for the inspector's waterfall, right above it.
struct InspectorColorControls: View {
    let station: StationController
    @Bindable var inspector: InspectorController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Two rows in a narrow window.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    colorPickers
                    shapeAndRange
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) { colorPickers }
                    HStack(spacing: 14) { shapeAndRange }
                }
            }
            if let range = inspector.colorRange {
                HStack(spacing: 14) {
                    NumberSlider(title: "Darkest", value: limit(\.floorDB), range: range, step: 0.5, unit: "dBFS", decimals: 1,
                                 help: "Levels at or below this get the darkest color. Set it just under the noise.")
                    NumberSlider(title: "Brightest", value: limit(\.ceilingDB), range: range, step: 0.5, unit: "dBFS", decimals: 1,
                                 help: "Levels at or above this get the brightest color. Bring it down towards the noise to show faint signals.")
                }
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var colorPickers: some View {
        Picker("Smoothing", selection: $inspector.look.smoothing) {
            ForEach(WaterfallSmoothing.allCases) { Text($0.name).tag($0) }
        }
        .frame(width: 170)
        .help(smoothingHelp)
        Toggle("Level noise", isOn: $inspector.look.levelsNoise)
            .help("Makes the background equally bright at every frequency, so steady lines don't use up the colors. A signal that is on for more than about three quarters of the box's time fades too: draw the box with some time before and after a burst. It changes the picture only, not the measurements.")
        Picker("Colors", selection: $inspector.look.colorMap) {
            Text("As main display").tag(ColorMap?.none)
            Divider()
            ForEach(ColorMap.allCases) { Text($0.name).tag(Optional($0)) }
        }
        .frame(width: 210)
        .help("Color map for this waterfall only.")
    }

    @ViewBuilder private var shapeAndRange: some View {
        if inspector.source == .region {
            Picker("Shape", selection: $inspector.look.shape) {
                ForEach(PictureShape.allCases) { Text($0.name).tag($0) }
            }
            .frame(width: 180)
            .help("As on waterfall: the box keeps the shape it had on the main waterfall when this inspector opened. Fill window: stretched to the window's width.")
        }
        Toggle("Auto range", isOn: $inspector.autoScale)
            .help("On: fits the colors to this box. Moving Darkest or Brightest turns it off.")
    }

    private var smoothingHelp: String {
        let text = "Averages neighboring frequencies and times, so a faint signal wider and longer than the averaged patch stands out from the noise. Narrow lines and short clicks blur. It changes the picture only, not the measurements."
        guard inspector.look.smoothing != .off, inspector.lineInterval > 0 else { return text }
        let size = inspector.look.smoothing.size(bandwidth: inspector.bandwidth, lineInterval: inspector.lineInterval, rows: inspector.lines.count)
        return text + " Patch now: \(FrequencyFormatting.string(hertz: size.hertz, decimals: 0)) by \(HistoryFormat.seconds(size.seconds))."
    }

    private func limit(_ key: WritableKeyPath<DisplayScale, Float>) -> Binding<Double> {
        Binding(get: { Double(inspector.colorScale[keyPath: key]) }, set: { inspector.setColorLimit(key, to: Float($0)) })
    }
}
#endif
