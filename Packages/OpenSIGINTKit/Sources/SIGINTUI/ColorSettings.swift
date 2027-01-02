// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay

/// The color settings of one waterfall, for the Colors button. The main
/// display and every inspector use the same controls, and each keeps its own
/// settings. They change the picture only, never what is measured.
@MainActor
struct ColorSettings {
    /// Nil: as on the main display (inspectors only).
    var map: ColorMap?
    /// The color map in use: `map`, or the main display's.
    var shownMap: ColorMap
    var canFollowMain: Bool
    var autoRange: Bool
    var scale: DisplayScale
    /// The levels the sliders run over.
    var range: ClosedRange<Double>
    var midtones: Double
    var rangeHelp: String

    let setMap: (ColorMap?) -> Void
    let setAutoRange: (Bool) -> Void
    let setLimit: (WritableKeyPath<DisplayScale, Float>, Float) -> Void
    let setMidtones: (Double) -> Void

    var colors: WaterfallColors { WaterfallColors(shownMap, midtones: midtones) }

    /// The level of the middle color, dBFS.
    var midtonesLevel: Double { WaterfallColors.level(ofMidtones: midtones, in: scale) }

    func setMidtonesLevel(_ level: Double) { setMidtones(WaterfallColors.midtones(at: level, in: scale)) }

    /// The levels Midtones runs over: from Darkest to Brightest, but for a
    /// little at each end.
    var midtonesLevels: ClosedRange<Double> {
        let ends = WaterfallColors.midtonesRange
        return WaterfallColors.level(ofMidtones: ends.lowerBound, in: scale) ... WaterfallColors.level(ofMidtones: ends.upperBound, in: scale)
    }

    private var standardMap: ColorMap? { canFollowMain ? nil : WaterfallSettings().colorMap }

    var isDefault: Bool { map == standardMap && autoRange && midtones == WaterfallColors.evenMidtones }

    /// Puts back what these controls set, and nothing else.
    func reset() {
        setMap(standardMap)
        setMidtones(WaterfallColors.evenMidtones)
        setAutoRange(true)
    }

    nonisolated static func describe(_ midtones: Double) -> String {
        midtones == WaterfallColors.evenMidtones ? "Even"
            : String(format: "Middle color %.0f%% of the way from darkest to brightest", 100 * midtones)
    }

    static func main(_ controller: StationController) -> ColorSettings {
        let now = controller.waterfall
        return ColorSettings(
            map: now.colorMap, shownMap: now.colorMap, canFollowMain: false, autoRange: now.autoScale, scale: now.scale,
            range: -200 ... 20, midtones: now.midtones,
            rangeHelp: "Auto range\nOn: fits Darkest and Brightest to the noise and the strongest signal, slowly. Each waterfall line keeps the range it was drawn with. Moving Darkest or Brightest, under Colors…, turns it off.",
            setMap: { if let map = $0 { controller.waterfall.colorMap = map } },
            setAutoRange: { controller.waterfall.autoScale = $0 },
            setLimit: { key, level in
                var new = controller.waterfall
                new.autoScale = false
                new.scale.setLimit(key, to: level)
                controller.waterfall = new
            },
            setMidtones: { controller.waterfall.midtones = $0 })
    }

    static func inspector(_ inspector: InspectorController, station: StationController) -> ColorSettings {
        let look = inspector.look, scale = inspector.colorScale
        let low = Double(scale.floorDB), high = Double(scale.ceilingDB)
        let range = inspector.colorRange ?? low ... high
        return ColorSettings(
            map: look.colorMap, shownMap: look.colorMap ?? station.waterfall.colorMap, canFollowMain: true,
            autoRange: inspector.autoScale, scale: scale,
            range: min(range.lowerBound, low) ... max(range.upperBound, high), midtones: look.midtones,
            rangeHelp: "Auto range\nOn: fits Darkest and Brightest to this box. Moving either, under Colors…, turns it off.",
            setMap: { inspector.look.colorMap = $0 },
            setAutoRange: { inspector.autoScale = $0 },
            setLimit: { inspector.setColorLimit($0, to: $1) },
            setMidtones: { inspector.look.midtones = $0 })
    }
}
#endif

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI

/// Auto range, and the button that opens the other color settings of a
/// waterfall in a popover.
struct ColorSettingsRow: View {
    /// Asked for again on every change, so the open popover stays current.
    private let settings: @MainActor () -> ColorSettings
    @State private var isOpen = false

    init(settings: @autoclosure @escaping @MainActor () -> ColorSettings) {
        self.settings = settings
    }

    var body: some View {
        let now = settings()
        HStack(spacing: 12) {
            Toggle("Auto range", isOn: Binding(get: { now.autoRange }, set: { now.setAutoRange($0) }))
                .help(now.rangeHelp)
            Button("Colors…") { isOpen.toggle() }
                .help("Color scheme, darkest and brightest levels, and midtones of this waterfall. They change the picture only, not the measurements.")
                .popover(isPresented: $isOpen) { ColorSettingsView(settings: settings) }
        }
        .fixedSize()
    }
}

private struct ColorSettingsView: View {
    let settings: @MainActor () -> ColorSettings

    var body: some View {
        let now = settings()
        VStack(alignment: .leading, spacing: 10) {
            Picker("Color scheme", selection: Binding(get: { now.map }, set: { now.setMap($0) })) {
                if now.canFollowMain {
                    Text("As main display").tag(ColorMap?.none)
                    Divider()
                }
                ForEach(ColorMap.allCases) { Text($0.name).tag(Optional($0)) }
            }
            ColorScaleBar(colors: now.colors)
                .frame(height: 12)
                .help("The colors from Darkest, at the left, to Brightest.")
            NumberSlider(title: "Darkest", value: limit(\.floorDB), range: now.range, step: 0.5, unit: "dBFS", decimals: 1,
                         help: "Levels at or below this get the darkest color. Set it just under the noise.", isAutomatic: now.autoRange)
            NumberSlider(title: "Midtones", value: Binding(get: { settings().midtonesLevel }, set: { settings().setMidtonesLevel($0) }),
                         range: now.midtonesLevels, unit: "dBFS", decimals: 1,
                         help: "The level that gets the middle color. Further left, weak signals get more of the colors; further right, strong signals do.")
            NumberSlider(title: "Brightest", value: limit(\.ceilingDB), range: now.range, step: 0.5, unit: "dBFS", decimals: 1,
                         help: "Levels at or above this get the brightest color. Bring it down towards the noise to show faint signals.", isAutomatic: now.autoRange)
            HStack {
                Text("Changes only the picture.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") { now.reset() }
                    .disabled(now.isDefault)
                    .help("Puts back the color scheme and even midtones of this waterfall, and turns Auto range on.")
            }
        }
        .controlSize(.small)
        .padding(14)
        .frame(width: 340)
    }

    private func limit(_ key: WritableKeyPath<DisplayScale, Float>) -> Binding<Double> {
        Binding(get: { Double(settings().scale[keyPath: key]) }, set: { settings().setLimit(key, Float($0)) })
    }
}

/// The colors in the order of their levels.
private struct ColorScaleBar: View {
    let colors: WaterfallColors

    var body: some View {
        Canvas { context, size in
            let steps = 128
            let table = colors.rgbaTable(size: steps)
            let width = size.width / CGFloat(steps)
            for i in 0 ..< steps {
                let color = Color(red: Double(table[4 * i]) / 255, green: Double(table[4 * i + 1]) / 255, blue: Double(table[4 * i + 2]) / 255)
                context.fill(Path(CGRect(x: CGFloat(i) * width, y: 0, width: width + 0.5, height: size.height)), with: .color(color))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}
#endif
