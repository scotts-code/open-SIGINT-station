// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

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
