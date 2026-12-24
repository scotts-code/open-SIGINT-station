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
