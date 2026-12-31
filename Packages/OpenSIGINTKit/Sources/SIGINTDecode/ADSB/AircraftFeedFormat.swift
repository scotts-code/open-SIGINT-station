// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The two formats map programs and feeders read aircraft data in.
public enum AircraftFeedFormat {
    private static let escape: UInt8 = 0x1A

    /// One frame in the Beast binary format: the frame as it was received,
    /// with its time and level. The marker byte 1A is doubled inside.
    public static func beast(_ frame: ModeSFrame, at time: Date, powerDBFS: Double?) -> [UInt8] {
        // A 48-bit counter at 12 MHz; only differences between frames mean something.
        let ticks = UInt64(max(0, time.timeIntervalSince1970) * 12e6) & 0xFFFF_FFFF_FFFF
        var body = (0 ..< 6).map { UInt8(truncatingIfNeeded: ticks >> UInt64(40 - 8 * $0)) }
        // Amplitude, 255 at full scale.
        let level = powerDBFS.map { 255 * pow(10, $0 / 20) } ?? 0
        body.append(UInt8(min(255, max(0, level.rounded()))))
        body += frame.bytes
        var out: [UInt8] = [escape, frame.bytes.count == 7 ? 0x32 : 0x33]
        for byte in body {
            out.append(byte)
            if byte == escape { out.append(byte) }
        }
        return out
    }

    /// One line in the BaseStation (SBS) text format: what the frame said,
    /// with the position worked out by the tracker. Dates and times are in
    /// `timeZone`; programs expect the computer's own.
    /// - Parameter aircraft: the aircraft after the frame was added to it.
    public static func baseStation(_ frame: ModeSFrame, of aircraft: Aircraft, at time: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let t = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: time)
        let date = String(format: "%04d/%02d/%02d", t.year ?? 0, t.month ?? 0, t.day ?? 0)
        let clock = String(format: "%02d:%02d:%02d.%03d", t.hour ?? 0, t.minute ?? 0, t.second ?? 0, (t.nanosecond ?? 0) / 1_000_000)

        var kind = 8
        var flight = "", altitude = "", speed = "", track = "", latitude = "", longitude = "", climb = "", squawk = "", emergency = ""
        func whole(_ x: Double?) -> String { x.map { String(Int($0.rounded())) } ?? "" }
        /// Blank until the tracker believes it.
        func believed(_ feet: Int?) -> String { feet.flatMap { $0 == aircraft.altitudeFeet ? String($0) : nil } ?? "" }
        func place() {
            guard aircraft.positionTime == time, let p = aircraft.position else { return }
            latitude = String(format: "%.5f", p.latitude)
            longitude = String(format: "%.5f", p.longitude)
        }
        switch frame.content {
        case let .flight(name, _):
            kind = 1
            flight = name
        case let .position(position, feet, gps, knots, direction):
            kind = position.onGround ? 2 : 3
            // The format's altitude is the barometric one.
            if !gps { altitude = believed(feet) }
            speed = whole(knots)
            track = whole(direction)
            place()
        case let .velocity(v):
            kind = 4
            // Speed through the air has no place in the format.
            if v.kind == .ground {
                speed = whole(v.knots)
                track = whole(v.direction)
            }
            climb = whole(v.verticalRate)
        case let .altitude(feet):
            kind = frame.format == 0 || frame.format == 16 ? 7 : 5
            altitude = believed(feet)
        case .squawk:
            kind = 6
            // The one the tracker believes, not the one just heard.
            squawk = aircraft.squawk ?? ""
            emergency = aircraft.emergency == nil ? "0" : "-1"
        case .presence:
            break
        }
        let fields = ["MSG", String(kind), "1", "1", aircraft.id, "1", date, clock, date, clock, flight, altitude, speed, track, latitude, longitude,
                      climb, squawk, "", emergency, "", aircraft.onGround ? "-1" : "0"]
        return fields.joined(separator: ",") + "\r\n"
    }
}
