// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The F10.7 readings of one UTC day. Penticton measures the flux three
/// times a day; the 20:00 UTC reading (local noon) is the official daily
/// value, so the timeline plots that one and shows the others on hover.
public struct SolarFluxDay: Sendable, Equatable {
    /// Midnight UTC at the start of the day.
    public var day: Date
    /// Every reading of the day, oldest first.
    public var readings: [SolarFluxReading]

    /// The hour (UTC) of the official daily reading.
    public static let officialHour: TimeInterval = 20 * 3600

    /// The reading nearest 20:00 UTC, the official daily value.
    public var daily: SolarFluxReading {
        let noon = day.addingTimeInterval(Self.officialHour)
        // A day is never built empty.
        return readings.min { abs($0.time.timeIntervalSince(noon)) < abs($1.time.timeIntervalSince(noon)) } ?? readings[0]
    }

    /// Groups sorted readings by UTC day.
    public static func days(_ readings: [SolarFluxReading]) -> [SolarFluxDay] {
        var out: [SolarFluxDay] = []
        for reading in readings {
            let day = start(of: reading.time)
            if out.last?.day == day {
                out[out.count - 1].readings.append(reading)
            } else {
                out.append(SolarFluxDay(day: day, readings: [reading]))
            }
        }
        return out
    }

    static func start(of time: Date) -> Date {
        Date(timeIntervalSince1970: (time.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400)
    }
}

extension PropagationArchive {
    /// Days whose official reading falls in the range.
    public func solarFluxDays(in range: ClosedRange<Date>) -> [SolarFluxDay] {
        SolarFluxDay.days(solarFlux).filter { range.contains($0.daily.time) }
    }

    /// The readings of the UTC day that contains a time.
    public func solarFluxDay(containing time: Date) -> SolarFluxDay? {
        let day = SolarFluxDay.start(of: time)
        let readings = solarFlux.filter { SolarFluxDay.start(of: $0.time) == day }
        return readings.isEmpty ? nil : SolarFluxDay(day: day, readings: readings)
    }
}
