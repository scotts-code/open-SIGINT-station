// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

extension DecoderController {
    /// Puts the frames of weather balloons together.
    nonisolated static func track(_ list: [DecodeLogEntry], in sondes: inout SondeTracker) {
        for entry in list {
            sondes.add(type: entry.fields["type"], raw: entry.fields["raw"], frequencyHz: entry.frequencyHz, at: entry.time, snrDB: entry.snrDB)
        }
    }

    /// One log line per balloon for the frames of a box.
    nonisolated static func perBalloon(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        var sondes = SondeTracker()
        track(list, in: &sondes)
        return sondes.all.compactMap { sonde in
            guard var line = list.first else { return nil }
            line.time = sonde.firstHeard
            line.frequencyHz = sonde.frequencyHz
            line.snrDB = sonde.snrDB
            line.text = sonde.summary
            line.fields = sonde.serial.map { ["serial": $0] } ?? [:]
            return line
        }
    }

    /// The balloon list as CSV (UTC and local times).
    public func balloonsCSV(timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        let local = DecodeClock.csvFormatter(timeZone)
        var lines = ["type,serial,frequency_hz,latitude,longitude,height_m,height_above,highest_m,climb_m_s,speed_m_s,direction_deg,"
            + "temperature_c,humidity_percent,pressure_hpa,battery_v,encrypted,snr_db,frames,"
            + "first_heard_utc,first_heard_local,last_heard_utc,last_heard_local"]
        func number(_ x: Double?, _ digits: Int) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "" }
        for s in balloons {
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
}

/// A weather balloon as the table shows it, with values it can sort by.
struct BalloonRow: Identifiable {
    let sonde: Radiosonde
    /// Not heard for a minute.
    let isOld: Bool
    var id: String { sonde.id }

    init(_ sonde: Radiosonde, now: Date) {
        self.sonde = sonde
        isOld = now.timeIntervalSince(sonde.lastHeard) > 60
    }

    private static let unknown = -1e9

    var serial: String { sonde.serial ?? "" }
    var frequency: Double { sonde.frequencyHz }
    var height: Double { sonde.heightMeters ?? Self.unknown }
    var climb: Double { sonde.climb ?? 0 }
    var speed: Double { sonde.speed ?? Self.unknown }
    var direction: Double { sonde.direction ?? Self.unknown }
    var temperature: Double { sonde.temperature ?? Self.unknown }
    var humidity: Double { sonde.humidity ?? Self.unknown }
    var pressure: Double { sonde.pressure ?? Self.unknown }
    var lastHeard: Date { sonde.lastHeard }

    var frequencyText: String { String(format: "%.3f MHz", sonde.frequencyHz / 1e6) }
    var heightText: String {
        if sonde.isEncrypted { return "encrypted" }
        return sonde.heightMeters.map { "\(Int($0.rounded()).formatted()) m" } ?? ""
    }
    var climbText: String {
        guard let climb = sonde.climb else { return "" }
        if abs(climb) < 0.5 { return "level" }
        return String(format: "%@ %.1f m/s", climb > 0 ? "rising" : "falling", abs(climb))
    }
    var speedText: String { sonde.speed.map { String(format: "%.0f m/s", $0) } ?? "" }
    var directionText: String { sonde.direction.map { "\(Int($0.rounded()) % 360)°" } ?? "" }
    var positionText: String {
        guard let latitude = sonde.latitude, let longitude = sonde.longitude else { return "" }
        return String(format: "%.4f, %.4f", latitude, longitude)
    }
    var temperatureText: String { sonde.temperature.map { String(format: "%.1f °C", $0) } ?? waiting }
    var humidityText: String {
        if let humidity = sonde.humidity { return String(format: "%.0f%%", humidity) }
        return sonde.maker == .graw ? "not read" : waiting
    }
    var pressureText: String { sonde.pressure.map { String(format: "%.1f hPa", $0) } ?? "" }
    private var waiting: String { sonde.isEncrypted || sonde.waitingFor == nil ? "" : "waiting" }

    var typeHelp: String {
        var text = sonde.type + "."
        if let volts = sonde.batteryVolts { text += String(format: " Battery %.1f V.", volts) }
        if sonde.hasInstruments { text += " Carries more instruments, such as an ozone sensor." }
        if sonde.isEncrypted { text += " A military kind: only its serial number is sent in the clear." }
        return text
    }
    var heightHelp: String {
        guard let height = sonde.heightMeters else { return "" }
        let feet = Int((height / 0.3048).rounded()).formatted()
        let highest = sonde.highestMeters.map { " Highest so far: \(Int($0.rounded()).formatted()) m." } ?? ""
        // Between the two lie up to 100 m, and about 30 m over most of the US.
        let level = sonde.heightIsAboveSeaLevel ? "above sea level" : "above the GPS reference ellipsoid, not exactly sea level"
        return "\(feet) ft, \(level).\(highest)"
    }
    var sensorHelp: String {
        switch sonde.maker {
        case .vaisala:
            return "An RS41 sends its calibration in \(Radiosonde.calibrationPieces) pieces, one a second. "
                + "Received: \(sonde.calibrationHeld). Until then values cannot be worked out."
        case .graw:
            return "GRAW does not publish how its sondes send humidity, so it is not read. "
                + "The temperature is right for a DFM-17; the older DFM-09 can look the same on the air and would read about 10 °C off."
        }
    }
    var heardHelp: String {
        let level = sonde.snrDB.map { String(format: ", the last one %.0f dB above the noise", $0) } ?? ""
        return DecodeClock.shared.full(sonde.lastHeard) + "\n\(sonde.frames) frames\(level)."
    }
}
