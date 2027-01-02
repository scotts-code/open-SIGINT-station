// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

/// The lists of the Decoders window as CSV text, each time in UTC and in local time.
package enum DecodedCSV {
    /// The log as CSV (UTC and local times), for File > Export in the window.
    package static func messages(_ list: [DecodeLogEntry], timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = localFormatter(timeZone)
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["time_utc,time_local,decoder,source,frequency_hz,snr_db,message"]
        for e in list {
            let snr = e.snrDB.map { String(format: "%.1f", $0) } ?? ""
            lines.append([formatter.string(from: e.time), local.string(from: e.time), e.decoderID, quote(e.source),
                          String(format: "%.1f", e.frequencyHz), snr, quote(e.text)].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The aircraft list as CSV (UTC and local times).
    package static func aircraft(_ list: [Aircraft], timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = localFormatter(timeZone)
        var lines = ["address,flight,registration,type,altitude_ft,altitude_source,on_ground,speed_kn,speed_kind,direction_deg,vertical_rate_ft_min,"
            + "latitude,longitude,position_time_utc,position_time_local,squawk,relayed,snr_db,messages,"
            + "first_heard_utc,first_heard_local,last_heard_utc,last_heard_local"]
        func number(_ x: Double?, _ digits: Int = 0) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "" }
        for a in list {
            var row: [String] = [a.id, a.flight ?? "", a.registration ?? "", a.category.map { "\"\($0)\"" } ?? ""]
            row += [a.altitudeFeet.map(String.init) ?? "", a.altitudeFeet == nil ? "" : a.altitudeIsGPS ? "gps" : "pressure", a.onGround ? "yes" : "no"]
            row += [number(a.velocity?.knots), a.velocity?.knots == nil ? "" : a.velocity?.kind == .ground ? "ground" : "air"]
            row += [number(a.velocity?.direction), number(a.velocity?.verticalRate)]
            row += [number(a.position?.latitude, 5), number(a.position?.longitude, 5)]
            row += [a.positionTime.map(formatter.string) ?? "", a.positionTime.map(local.string) ?? ""]
            row += [a.squawk ?? "", a.origin == .aircraft ? "no" : "yes", number(a.snrDB, 1), String(a.frames)]
            row += [formatter.string(from: a.firstHeard), local.string(from: a.firstHeard)]
            row += [formatter.string(from: a.lastHeard), local.string(from: a.lastHeard)]
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The balloon list as CSV (UTC and local times).
    package static func balloons(_ list: [Radiosonde], timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = localFormatter(timeZone)
        var lines = ["type,serial,frequency_hz,latitude,longitude,height_m,height_above,highest_m,climb_m_s,speed_m_s,direction_deg,"
            + "temperature_c,humidity_percent,pressure_hpa,battery_v,encrypted,snr_db,frames,"
            + "first_heard_utc,first_heard_local,last_heard_utc,last_heard_local"]
        func number(_ x: Double?, _ digits: Int) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "" }
        for s in list {
            var row: [String] = [s.type, s.serial ?? "", number(s.frequencyHz, 0), number(s.latitude, 5), number(s.longitude, 5)]
            row += [number(s.heightMeters, 1), s.heightMeters == nil ? "" : s.heightIsAboveSeaLevel ? "sea level" : "ellipsoid"]
            row += [number(s.highestMeters, 1), number(s.climb, 2), number(s.speed, 2), number(s.direction, 1)]
            row += [number(s.temperature, 2), number(s.humidity, 1), number(s.pressure, 2), number(s.batteryVolts, 1)]
            row += [s.isEncrypted ? "yes" : "no", number(s.snrDB, 1), String(s.frames)]
            row += [formatter.string(from: s.firstHeard), local.string(from: s.firstHeard)]
            row += [formatter.string(from: s.lastHeard), local.string(from: s.lastHeard)]
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The local time for a CSV file, with its distance from UTC:
    /// "2026-12-30T21:49:12-05:00".
    package static func localFormatter(_ zone: TimeZone) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = zone
        return f
    }
}
