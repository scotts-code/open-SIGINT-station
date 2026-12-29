// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A feed's body could not be read.
public struct FeedFormatError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Parsers for the JSON feeds. They are lenient on purpose: NOAA has changed
/// formats before (the 3-hour Kp product moved from rows with a header to
/// objects in 2025), so both shapes are read, key case is ignored, and a
/// record with a missing or unreadable value is skipped, not fatal.
public enum FeedParsers {
    // MARK: NOAA SWPC

    /// `products/noaa-planetary-k-index.json` (3-hour, official) or
    /// `json/planetary_k_index_1m.json` (1-minute estimate).
    public static func kp(_ data: Data, estimated: Bool) throws -> [KpReading] {
        try records(data).compactMap { record in
            guard let time = date(record["time_tag"]) else { return nil }
            // The 1-minute feed has kp_index (whole) and estimated_kp
            // (thirds); prefer the finer one.
            let value = number(record["estimated_kp"]) ?? number(record["kp"]) ?? number(record["kp_index"])
            guard let kp = value, (0 ... 9).contains(kp) else { return nil }
            return KpReading(time: time, kp: kp, estimated: estimated)
        }
    }

    /// `json/f107_cm_flux.json`. Several readings a day (morning, noon,
    /// afternoon); the noon one is the official daily value, but all are
    /// kept since the timeline shows them as points.
    public static func solarFlux(_ data: Data) throws -> [SolarFluxReading] {
        try records(data).compactMap { record in
            guard let time = date(record["time_tag"]), let flux = number(record["flux"]), flux > 0 else { return nil }
            // Only the 10.7 cm channel (2800 MHz) when the feed says.
            if let frequency = number(record["frequency"]), frequency != 2800 { return nil }
            return SolarFluxReading(time: time, flux: flux)
        }
    }

    /// `json/goes/primary/xrays-*.json`: two records a minute, one per band.
    public static func xrays(_ data: Data) throws -> [XRayReading] {
        var byTime: [Date: XRayReading] = [:]
        for record in try records(data) {
            guard let time = date(record["time_tag"]), let flux = number(record["flux"]), flux > 0,
                  let energy = record["energy"] as? String else { continue }
            var reading = byTime[time] ?? XRayReading(time: time, long: nil, short: nil)
            if energy.hasPrefix("0.1") { reading.long = flux } else if energy.hasPrefix("0.05") { reading.short = flux }
            byTime[time] = reading
        }
        return byTime.values.sorted { $0.time < $1.time }
    }

    /// `json/goes/primary/xray-flares-*.json`.
    public static func flares(_ data: Data) throws -> [FlareEvent] {
        try records(data).compactMap { record in
            guard let begin = date(record["begin_time"]) else { return nil }
            let peakClass = (record["max_class"] as? String) ?? (record["current_class"] as? String)
            guard let peakClass, XRayClass.flux(name: peakClass) != nil else { return nil }
            return FlareEvent(begin: begin, peak: date(record["max_time"]), end: date(record["end_time"]), peakClass: peakClass)
        }
    }

    // MARK: Ionosondes

    /// A station list with the latest scaled values of each station, in the
    /// format of prop.kc2g.com's `api/stations.json` (GIRO data and
    /// others). Positions in the feed are read only by `ionosondeReports`.
    public static func ionosondes(_ data: Data) throws -> [(IonosondeStation, IonosondeReading)] {
        try records(data).compactMap { record in
            guard let station = lowercased(record["station"] as? [String: Any]),
                  let code = station["code"] as? String, !code.isEmpty,
                  let time = date(record["time"]) else { return nil }
            let name = (station["name"] as? String) ?? code
            let reading = IonosondeReading(time: time, station: code,
                                           foF2: number(record["fof2"]), mufD: number(record["mufd"]),
                                           foE: number(record["foe"]), foEs: number(record["foes"]),
                                           hmF2: number(record["hmf2"]), confidence: number(record["cs"]))
            guard reading.foF2 != nil || reading.mufD != nil else { return nil }
            return (IonosondeStation(code: code, name: name), reading)
        }
    }

    /// When each station in the list last reported (whether or not the
    /// record has values) and where the observatory is, by station code.
    public static func ionosondeReports(_ data: Data) throws -> [String: IonosondeStationReport] {
        var out: [String: IonosondeStationReport] = [:]
        for record in try records(data) {
            guard let station = lowercased(record["station"] as? [String: Any]),
                  let code = station["code"] as? String, !code.isEmpty,
                  let time = date(record["time"]) else { continue }
            if let old = out[code], old.lastReport >= time { continue }
            out[code] = IonosondeStationReport(lastReport: time, latitude: number(station["latitude"]),
                                               longitude: number(station["longitude"]))
        }
        return out
    }

    // MARK: Helpers

    /// The records of a feed as dictionaries with lower-case keys, from an
    /// array of objects or from rows under a header row.
    static func records(_ data: Data) throws -> [[String: Any]] {
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: data) } catch { throw FeedFormatError("not JSON") }
        guard let array = object as? [Any] else { throw FeedFormatError("not a JSON array") }
        if let header = array.first as? [Any], header.allSatisfy({ $0 is String }) {
            let keys = header.compactMap { ($0 as? String)?.lowercased() }
            return array.dropFirst().compactMap { row in
                guard let values = row as? [Any] else { return nil }
                var record: [String: Any] = [:]
                for (key, value) in zip(keys, values) { record[key] = value }
                return record
            }
        }
        return array.compactMap { lowercased($0 as? [String: Any]) }
    }

    static func lowercased(_ dictionary: [String: Any]?) -> [String: Any]? {
        guard let dictionary else { return nil }
        var out: [String: Any] = [:]
        for (key, value) in dictionary { out[key.lowercased()] = value }
        return out
    }

    /// A number, also from a string ("3.352", as some feeds send).
    static func number(_ value: Any?) -> Double? {
        if value is NSNull { return nil }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespaces)) }
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        return nil
    }

    /// UTC times as the feeds write them: "2026-12-05T00:00:00",
    /// "2026-12-05 00:00:00", with or without fractional seconds and a
    /// trailing "Z". Times without a zone are UTC.
    static func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let digits = string.unicodeScalars.split { !CharacterSet.decimalDigits.contains($0) }.map { String(String.UnicodeScalarView($0)) }
        guard digits.count >= 5, let year = Int(digits[0]), let month = Int(digits[1]), let day = Int(digits[2]),
              let hour = Int(digits[3]), let minute = Int(digits[4]) else { return nil }
        let second = digits.count > 5 ? Int(digits[5]) ?? 0 : 0
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return utcCalendar.date(from: components)
    }

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }()
}
