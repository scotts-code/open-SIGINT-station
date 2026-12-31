// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI

/// A slider with an editable number at its right edge: drag for a quick
/// change, type for an exact value. Used for every numeric setting in the
/// sidebar.
struct NumberSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    /// Logarithmic slider travel, for values spanning decades (filter width).
    let logarithmic: Bool
    /// Shown after the number, such as "dB".
    let unit: String
    let decimals: Int
    /// Text for the field when it does not hold the plain number, such as "2.7 kHz".
    let display: ((Double) -> String)?
    let help: String
    /// Slider travel runs the other way (right = lower number), for a
    /// figure where a lower number means more of the thing, so right is
    /// always "more". The field still shows the plain number.
    let reversed: Bool
    /// Width of the text field: sized to the longest value it shows.
    let fieldWidth: CGFloat
    /// When set, the field and unit sit right-aligned in a column this
    /// wide, so the sliders of several rows end at the same place.
    let valueColumn: CGFloat?

    @State private var text = ""
    @FocusState private var editing: Bool

    init(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, logarithmic: Bool = false,
         unit: String = "", decimals: Int = 0, display: ((Double) -> String)? = nil, help: String = "",
         reversed: Bool = false, fieldWidth: CGFloat = 64, valueColumn: CGFloat? = nil) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.logarithmic = logarithmic
        self.unit = unit
        self.decimals = decimals
        self.display = display
        self.help = help
        self.reversed = reversed
        self.fieldWidth = fieldWidth
        self.valueColumn = valueColumn
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .frame(minWidth: 56, alignment: .leading)
            // The slider gives up room first, so the field and its unit
            // ("dB less") always fit in the sidebar.
            Slider(value: sliderValue, in: sliderRange)
                .frame(minWidth: 40, maxWidth: .infinity)
            if let valueColumn {
                valueArea.frame(width: valueColumn, alignment: .trailing).layoutPriority(1)
            } else {
                valueArea.layoutPriority(1)
            }
        }
        .help(help)
        .onAppear(perform: sync)
        .onChange(of: value) { if !editing { sync() } }
        .onChange(of: editing) { if !editing { commit() } }
    }

    private var valueArea: some View {
        HStack(spacing: 4) {
            TextField(title, text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: fieldWidth)
                .focused($editing)
                .onSubmit(commit)
                .accessibilityLabel(title)
            if !unit.isEmpty {
                // Never broken mid-word ("dB / les / s" in a narrow
                // sidebar): the slider gives up the room instead.
                Text(unit).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .frame(minWidth: valueColumn == nil ? 22 : 0, alignment: .leading)
            }
        }
    }

    private var sliderRange: ClosedRange<Double> {
        logarithmic ? log10(max(range.lowerBound, 1e-9)) ... log10(max(range.upperBound, 1e-9)) : range
    }

    private var sliderValue: Binding<Double> {
        Binding(
            get: {
                if logarithmic { return log10(max(value, 1e-9)) }
                return reversed ? range.lowerBound + range.upperBound - value : value
            },
            set: { raw in
                let plain: Double = logarithmic ? pow(10, raw) : (reversed ? range.lowerBound + range.upperBound - raw : raw)
                value = clampAndRound(plain)
            }
        )
    }

    private func clampAndRound(_ x: Double) -> Double {
        var v = min(max(x, range.lowerBound), range.upperBound)
        if let step, step > 0 {
            v = (v / step).rounded() * step
        } else if logarithmic {
            // Two significant figures.
            let magnitude = pow(10, floor(log10(max(v, 1e-9))) - 1)
            v = (v / magnitude).rounded() * magnitude
        }
        return v
    }

    private func sync() {
        text = display?(value) ?? String(format: "%.\(decimals)f", value)
    }

    /// Accepts a plain number, or one with a k/M suffix ("2.7k").
    private func commit() {
        let cleaned = text.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "hz", with: "").trimmingCharacters(in: .whitespaces)
        var multiplier = 1.0
        var digits = cleaned
        if digits.hasSuffix("k") { multiplier = 1e3; digits.removeLast() }
        else if digits.hasSuffix("m") { multiplier = 1e6; digits.removeLast() }
        if let number = Double(digits.trimmingCharacters(in: .whitespaces)) {
            value = min(max(number * multiplier, range.lowerBound), range.upperBound)
        }
        sync()
    }
}
#endif
