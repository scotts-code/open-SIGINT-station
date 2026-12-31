// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// A Mode S frame, 56 or 112 bits, whose parity check held.
public struct ModeSFrame: Equatable, Sendable {
    /// 7 or 14 bytes.
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard let first = bytes.first, bytes.count == (first >= 0x80 ? 14 : 7) else { return nil }
        self.bytes = bytes
    }

    public init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count % 2 == 0 else { return nil }
        self.init(bytes: stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) })
    }

    public var hex: String {
        let digits = Array("0123456789ABCDEF")
        var text = ""
        for b in bytes {
            text.append(digits[Int(b >> 4)])
            text.append(digits[Int(b & 15)])
        }
        return text
    }

    /// Bits `first` to `last`, counted from 1 as the standard does.
    func bits(_ first: Int, _ last: Int) -> Int {
        var value = 0
        for i in (first - 1) ..< last { value = value << 1 | Int(bytes[i / 8] >> UInt8(7 - i % 8) & 1) }
        return value
    }

    /// Downlink format: 17 is ADS-B.
    public var format: Int { Int(bytes[0] >> 3) }

    /// The parity check's remainder: 0 for an intact ADS-B frame, the
    /// aircraft's address for replies that hide it there.
    public var parity: UInt32 { bytes.withUnsafeBufferPointer { dsp_modes_parity($0.baseAddress, Int32(bytes.count)) } }

    /// The 24-bit address, sent openly or hidden in the parity.
    public var address: UInt32 {
        switch format {
        case 11, 17, 18: return UInt32(bits(9, 32))
        default: return parity
        }
    }
}

/// Where an ADS-B frame came from.
public enum ADSBOrigin: String, Sendable, Equatable {
    /// The aircraft's own transponder, or a transmitter without one.
    case aircraft
    /// Sent by a ground station: traffic seen by radar (TIS-B).
    case radarRelay
    /// Sent by a ground station: an aircraft that transmits on 978 MHz (ADS-R).
    case otherBandRelay
}

/// Speed over the ground and its direction, or speed through the air and heading.
public struct AircraftVelocity: Equatable, Sendable {
    public enum Kind: Sendable, Equatable { case ground, indicatedAir, trueAir }
    public var kind: Kind
    public var knots: Double?
    /// Degrees clockwise from north.
    public var direction: Double?
    /// Feet per minute, positive climbing.
    public var verticalRate: Double?
}

/// A position as sent: 17 bits each of latitude and longitude, whole only
/// together with the other kind (even or odd) or a nearby position.
public struct CompactPosition: Equatable, Sendable {
    public var odd: Bool
    public var latitude: Int
    public var longitude: Int
    public var onGround: Bool
}

/// What one frame says.
public enum ModeSContent: Equatable, Sendable {
    case flight(String, category: String?)
    case position(CompactPosition, altitudeFeet: Int?, altitudeIsGPS: Bool, knots: Double?, track: Double?)
    case velocity(AircraftVelocity)
    case squawk(String)
    case altitude(Int?)
    /// An aircraft is there; nothing more is read from the frame.
    case presence
}

extension ModeSFrame {
    /// Only for formats 17 and 18.
    public var origin: ADSBOrigin {
        guard format == 18 else { return .aircraft }
        switch bits(6, 8) {
        case 2, 3, 5: return .radarRelay
        case 6: return .otherBandRelay
        default: return .aircraft
        }
    }

    /// Whether the address is made up by the sender instead of the
    /// aircraft's registered one.
    public var hasOtherAddress: Bool {
        guard format == 18 else { return false }
        switch bits(6, 8) {
        case 1, 5: return true
        // These carry a flag saying so, in the place of other bits, in position messages.
        case 2, 6: return (9 ... 18).contains(bits(33, 37)) && bits(40, 40) == 1
        default: return false
        }
    }

    public var content: ModeSContent {
        switch format {
        case 0, 4, 16, 20: return .altitude(Self.altitude13(bits(20, 32)))
        case 5, 21: return .squawk(Self.squawk(bits(20, 32)))
        // Coarse radar positions (3) and ground station messages (4) are laid out differently.
        case 17: return extended
        case 18 where [0, 1, 2, 5, 6].contains(bits(6, 8)): return extended
        default: return .presence
        }
    }

    private var extended: ModeSContent {
        let type = bits(33, 37)
        switch type {
        case 1 ... 4:
            let text = Self.characters(bits(41, 88))
            guard let text else { return .presence }
            return .flight(text, category: Self.category(type: type, code: bits(38, 40)))
        case 5 ... 8:
            let position = CompactPosition(odd: bits(54, 54) == 1, latitude: bits(55, 71), longitude: bits(72, 88), onGround: true)
            let track = bits(45, 45) == 1 ? Double(bits(46, 52)) * 360 / 128 : nil
            return .position(position, altitudeFeet: nil, altitudeIsGPS: false, knots: Self.groundSpeed(bits(38, 44)), track: track)
        case 9 ... 18, 20 ... 22:
            let position = CompactPosition(odd: bits(54, 54) == 1, latitude: bits(55, 71), longitude: bits(72, 88), onGround: false)
            let gps = type >= 20
            let altitude = gps ? (bits(41, 52) == 0 ? nil : Int((Double(bits(41, 52)) * 3.28084).rounded())) : Self.altitude12(bits(41, 52))
            return .position(position, altitudeFeet: altitude, altitudeIsGPS: gps, knots: nil, track: nil)
        case 19:
            return velocity.map(ModeSContent.velocity) ?? .presence
        case 28 where bits(38, 40) == 1:
            return .squawk(Self.squawk(bits(44, 56)))
        default:
            return .presence
        }
    }

    private var velocity: AircraftVelocity? {
        let subtype = bits(38, 40)
        guard (1 ... 4).contains(subtype) else { return nil }
        // Subtypes 2 and 4 are for supersonic aircraft, in steps of 4 knots.
        let step = subtype % 2 == 0 ? 4.0 : 1.0
        var result = AircraftVelocity(kind: .ground)
        if subtype <= 2 {
            let x = bits(47, 56), y = bits(58, 67)
            if x > 0, y > 0 {
                let east = Double(x - 1) * step * (bits(46, 46) == 1 ? -1 : 1)
                let north = Double(y - 1) * step * (bits(57, 57) == 1 ? -1 : 1)
                result.knots = (east * east + north * north).squareRoot()
                let degrees = atan2(east, north) * 180 / .pi
                result.direction = degrees < 0 ? degrees + 360 : degrees
            }
        } else {
            result.kind = bits(57, 57) == 1 ? .trueAir : .indicatedAir
            if bits(46, 46) == 1 { result.direction = Double(bits(47, 56)) * 360 / 1024 }
            let speed = bits(58, 67)
            if speed > 0 { result.knots = Double(speed - 1) * step }
        }
        let rate = bits(70, 78)
        if rate > 0 { result.verticalRate = Double(rate - 1) * 64 * (bits(69, 69) == 1 ? -1 : 1) }
        return result
    }

    // MARK: Fields

    /// 8 characters of 6 bits; nil when one of them isn't a letter, digit or space.
    static func characters(_ bits: Int) -> String? {
        var text = ""
        for i in 0 ..< 8 {
            let c = bits >> (42 - 6 * i) & 63
            switch c {
            case 1 ... 26: text.unicodeScalars.append(Unicode.Scalar(UInt8(64 + c)))
            case 48 ... 57: text.unicodeScalars.append(Unicode.Scalar(UInt8(c)))
            case 0, 32: text.append(" ")
            default: return nil
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// DO-260B table 2-14.
    static func category(type: Int, code: Int) -> String? {
        switch (type, code) {
        case (4, 1): return "Light"
        case (4, 2): return "Small"
        case (4, 3): return "Large"
        case (4, 4): return "Large, strong wake"
        case (4, 5): return "Heavy"
        case (4, 6): return "High performance"
        case (4, 7): return "Rotorcraft"
        case (3, 1): return "Glider"
        case (3, 2): return "Airship or balloon"
        case (3, 3): return "Parachutist"
        case (3, 4): return "Ultralight"
        case (3, 6): return "Drone"
        case (3, 7): return "Spacecraft"
        case (2, 1): return "Emergency vehicle"
        case (2, 3): return "Service vehicle"
        case (2, 4 ... 7): return "Obstacle"
        default: return nil
        }
    }

    /// The ground speed code of surface positions, knots.
    static func groundSpeed(_ code: Int) -> Double? {
        switch code {
        case 1: return 0
        case 2 ... 8: return 0.125 * Double(code - 1)
        case 9 ... 12: return 1 + 0.25 * Double(code - 9)
        case 13 ... 38: return 2 + 0.5 * Double(code - 13)
        case 39 ... 93: return 15 + Double(code - 39)
        case 94 ... 108: return 70 + 2 * Double(code - 94)
        case 109 ... 123: return 100 + 5 * Double(code - 109)
        case 124: return 175
        default: return nil
        }
    }

    /// Altitude in replies: 13 bits, one of them saying meters (never used).
    static func altitude13(_ code: Int) -> Int? {
        guard code & 0x40 == 0 else { return nil }
        return altitude12((code & 0x1F80) >> 1 | code & 0x3F)
    }

    /// Altitude in feet: steps of 25 ft, or the older 100 ft code.
    static func altitude12(_ code: Int) -> Int? {
        guard code != 0 else { return nil }
        if code & 0x10 != 0 { return 25 * ((code & 0xFE0) >> 1 | code & 0xF) - 1000 }
        // Order sent: C1 A1 C2 A2 C4 A4 B1 Q B2 D2 B4 D4 (Q is 0 here).
        func bit(_ n: Int) -> Int { code >> (12 - n) & 1 }
        func plain(_ gray: [Int]) -> Int {
            var value = 0, last = 0
            for g in gray {
                last ^= g
                value = value << 1 | last
            }
            return value
        }
        // D2 D4 A1 A2 A4 B1 B2 B4 count 500 ft, C1 C2 C4 count 100 ft.
        let fives = plain([bit(10), bit(12), bit(2), bit(4), bit(6), bit(7), bit(9), bit(11)])
        var ones = plain([bit(1), bit(3), bit(5)])
        guard ones != 0, ones != 5, ones != 6 else { return nil }
        if ones == 7 { ones = 5 }
        if fives % 2 == 1 { ones = 6 - ones }
        return 500 * fives + 100 * ones - 1300
    }

    /// The four-digit code the pilot sets, sent in the order C1 A1 C2 A2 C4 A4 X B1 D1 B2 D2 B4 D4.
    static func squawk(_ code: Int) -> String {
        func bit(_ n: Int) -> Int { code >> (13 - n) & 1 }
        let a = bit(2) + 2 * bit(4) + 4 * bit(6), b = bit(8) + 2 * bit(10) + 4 * bit(12)
        let c = bit(1) + 2 * bit(3) + 4 * bit(5), d = bit(9) + 2 * bit(11) + 4 * bit(13)
        return "\(a)\(b)\(c)\(d)"
    }
}
