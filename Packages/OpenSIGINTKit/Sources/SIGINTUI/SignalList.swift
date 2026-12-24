// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
            let label = RegionMeasurement.label(report)
            func text(_ parameter: Parameter?) -> String {
                guard let parameter, parameter.value != nil else { return missing }
                return RegionMeasurement.format(parameter).value
            }
            items.append(SignalListItem(id: label, signalID: report.id, label: label, frequency: text(report.centerFrequency),
                                        width: text(report.sweep?.span ?? report.bandwidth?.occupied99),
                                        power: text(report.power), snr: text(report.snr), rows: byLabel[label] ?? []))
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
