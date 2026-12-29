// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// One line of the inspector's signal list, which opens to its measurements.
public struct SignalListItem: Sendable, Equatable, Identifiable {
    public var id: String
    /// Nil for measurements that belong to no signal on the plots.
    public var signalID: Int?
    /// "Signal 3 (burst)".
    public var label: String
    public var frequency: String
    public var width: String
    public var power: String
    public var snr: String
    /// Why the width is missing or only rough, for its help tag.
    public var widthNote: String?
    public var rows: [MeasurementRow]
    /// The numbers behind the columns, for sorting.
    var values: [SignalListColumn: Double] = [:]

    /// Shown where a value was not measured; the opened line says why.
    static let missing = "–"

    /// The signals strongest first: by power, with those that have no
    /// carrier of their own (noise clicks) after the others, then rows that
    /// belong to no report.
    public static func items(reports: [SignalReport], rows: [MeasurementRow]) -> [SignalListItem] {
        let sorted = reports.sorted { a, b in
            let carriers = (a.centerFrequency.value != nil, b.centerFrequency.value != nil)
            if carriers.0 != carriers.1 { return carriers.0 }
            let powers = (a.power.value?.value ?? -.infinity, b.power.value?.value ?? -.infinity)
            return powers.0 != powers.1 ? powers.0 > powers.1 : a.id < b.id
        }
        let byLabel = Dictionary(grouping: rows, by: \.signal)
        var items: [SignalListItem] = []
        for report in sorted {
            // As its rows name it.
            let label = rows.first { $0.signalID == report.id }?.signal ?? "Signal \(report.id) (\(report.family.rawValue))"
            func text(_ parameter: Parameter?) -> String {
                guard let parameter, parameter.value != nil else { return missing }
                return RegionMeasurement.format(parameter).value
            }
            items.append(SignalListItem(id: label, signalID: report.id, label: label, frequency: text(report.centerFrequency),
                                        width: text(report.sweep?.span ?? report.bandwidth?.occupied99),
                                        power: text(report.power), snr: text(report.snr), rows: byLabel[label] ?? []))
            let width = Self.width(report)
            items[items.count - 1].width = width.text
            items[items.count - 1].widthNote = width.note
            var values: [SignalListColumn: Double] = [.signal: Double(report.id)]
            values[.frequency] = report.centerFrequency.value?.value
            values[.width] = (report.sweep?.span ?? report.bandwidth?.occupied99)?.value?.value
            values[.power] = report.power.value?.value
            values[.snr] = report.snr.value?.value
            items[items.count - 1].values = values
        }
        let known = Set(items.map(\.label))
        for row in rows where !known.contains(row.signal) {
            if items.last?.label == row.signal {
                items[items.count - 1].rows.append(row)
            } else {
                items.append(SignalListItem(id: row.signal, signalID: nil, label: row.signal, frequency: missing, width: missing,
                                            power: missing, snr: missing, rows: [row]))
            }
        }
        return items
    }
}

extension SignalListItem {
    /// The width column: rounded, with a sign for "about", when it is only
    /// known to a tenth or worse, and "too weak" when that is the reason
    /// there is none.
    static func width(_ report: SignalReport) -> (text: String, note: String?) {
        guard let parameter = report.sweep?.span ?? report.bandwidth?.occupied99 else { return (missing, nil) }
        let formatted = RegionMeasurement.format(parameter)
        guard let v = parameter.value else {
            let weak = report.sweep == nil && (report.bandwidth?.peakSNRDB ?? .infinity) < 10
            return (weak ? "too weak" : missing, formatted.reason)
        }
        guard v.bound == .estimate, v.value > 0, v.standardUncertainty > 0.1 * v.value else { return (formatted.value, nil) }
        let step = pow(10, floor(log10(v.value)) - 1)
        return ("\u{2248} " + RegionMeasurement.format((v.value / step).rounded() * step, .hertz),
                "Uncertain by \(formatted.uncertainty) (one standard deviation). A weak signal's edges are lost in the noise, so it is probably wider.")
    }
}

/// A column of the signal list.
public enum SignalListColumn: String, Sendable, CaseIterable {
    case signal, frequency, width, power, snr

    public var title: String {
        switch self {
        case .signal: return "Signal"
        case .frequency: return "Center frequency"
        case .width: return "Width (99%)"
        case .power: return "Power"
        case .snr: return "SNR"
        }
    }
}

/// How the signal list is sorted. Nil stands for strongest first, with
/// noise after the signals.
public struct SignalListOrder: Sendable, Equatable {
    public var column: SignalListColumn
    public var ascending: Bool

    /// The order after a click on a heading: high to low first (the signal
    /// numbers count up first), then the other way round.
    public static func clicking(_ column: SignalListColumn, from current: SignalListOrder?) -> SignalListOrder {
        guard let current, current.column == column else { return SignalListOrder(column: column, ascending: column == .signal) }
        return SignalListOrder(column: column, ascending: !current.ascending)
    }

    /// Lines without a value in the column stay last either way.
    public func sort(_ items: [SignalListItem]) -> [SignalListItem] {
        let valued = items.enumerated().filter { $0.element.values[column] != nil }
        let rest = items.filter { $0.values[column] == nil }
        return valued.sorted { a, b in
            let x = a.element.values[column]!, y = b.element.values[column]!
            if x == y { return a.offset < b.offset }
            return ascending ? x < y : x > y
        }.map(\.element) + rest
    }
}

/// How far a pulse must rise above the noise to be counted. The slider in
/// the inspector runs the other way: more sensitive to the right.
public enum PulseSensitivity {
    public static let standardDB = 13.0
    /// Below 10 dB plain noise crosses the threshold often enough to look
    /// like pulses.
    public static let range = 10.0 ... 30.0

    public static func thresholdDB(slider: Double) -> Double {
        let clamped = min(max(slider, 0), 1)
        return (range.upperBound - clamped * (range.upperBound - range.lowerBound)).rounded()
    }

    public static func slider(thresholdDB: Double) -> Double {
        min(max((range.upperBound - thresholdDB) / (range.upperBound - range.lowerBound), 0), 1)
    }
}
