// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What a number field holds while it is edited. Leaving a field, or closing
/// the popover it is in, sets its number only if something else was typed:
/// the number may have moved on by itself meanwhile, and setting it by hand
/// turns off what moves it (Auto range).
struct NumberEntry: Equatable {
    var text = ""
    private var shown = ""
    /// What was typed when the number was last set from it.
    private var taken: String?

    mutating func show(_ text: String) {
        self.text = text
        shown = text
        taken = nil
    }

    /// The number was set from what is typed so far, and typing goes on.
    /// Typing the first number again then counts as a change.
    mutating func take() { taken = text }

    /// Nothing was typed since the number was shown.
    var isUntouched: Bool { taken == nil && text == shown }

    /// The number typed: plain, or with a k/M suffix ("2.7k"). Nil when
    /// nothing was typed, or no number.
    var typed: Double? { typed(plainUnit: 1) }

    /// The same, where a plain number counts `plainUnit` each: 1e6 in a
    /// field that shows MHz. A unit typed after the number wins.
    func typed(plainUnit: Double) -> Double? {
        guard text != taken ?? shown else { return nil }
        let entered = text.trimmingCharacters(in: .whitespaces).lowercased()
        var digits = entered.replacingOccurrences(of: "hz", with: "").trimmingCharacters(in: .whitespaces)
        var multiplier = entered.hasSuffix("hz") ? 1 : plainUnit
        if digits.hasSuffix("k") { multiplier = 1e3; digits.removeLast() }
        else if digits.hasSuffix("m") { multiplier = 1e6; digits.removeLast() }
        guard let number = Double(digits.trimmingCharacters(in: .whitespaces)), number.isFinite else { return nil }
        return number * multiplier
    }
}

#if canImport(SwiftUI)
import SwiftUI

private struct AppliesNumbersWhileTypingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Number sliders take a typed number at once, not only on Return or
    /// when the field is left. For plans that a button starts: clicking the
    /// button doesn't leave the field. Not for settings that act right away,
    /// which would pass through 1 on the way to 10.
    var appliesNumbersWhileTyping: Bool {
        get { self[AppliesNumbersWhileTypingKey.self] }
        set { self[AppliesNumbersWhileTypingKey.self] = newValue }
    }
}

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
    /// The value is set automatically. Turning that on drops a number that
    /// was typed but not entered, so leaving the field doesn't turn it off.
    let isAutomatic: Bool

    @State private var entry = NumberEntry()
    @FocusState private var editing: Bool
    @Environment(\.appliesNumbersWhileTyping) private var appliesWhileTyping

    init(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil, logarithmic: Bool = false,
         unit: String = "", decimals: Int = 0, display: ((Double) -> String)? = nil, help: String = "",
         reversed: Bool = false, fieldWidth: CGFloat = 64, valueColumn: CGFloat? = nil, isAutomatic: Bool = false) {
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
        self.isAutomatic = isAutomatic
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
        .onChange(of: shownText) { if !editing || entry.isUntouched { sync() } }
        .onChange(of: isAutomatic) { if isAutomatic { sync() } }
        .onChange(of: editing) { if !editing { commit() } }
        .onChange(of: entry.text) {
            guard appliesWhileTyping, editing, let number = entry.typed, range.contains(number) else { return }
            value = number
            entry.take()
        }
    }

    private var valueArea: some View {
        HStack(spacing: 4) {
            TextField(title, text: $entry.text)
                // A grouped form would show the title a second time.
                .labelsHidden()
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

    private var shownText: String { display?(value) ?? String(format: "%.\(decimals)f", value) }

    private func sync() { entry.show(shownText) }

    private func commit() {
        if let number = entry.typed { value = min(max(number, range.lowerBound), range.upperBound) }
        sync()
    }
}
#endif
