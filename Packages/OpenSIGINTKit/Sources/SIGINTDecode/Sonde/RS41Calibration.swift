// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// An RS41's calibration, which it sends in 51 pieces of 16 bytes, one with
/// each frame: all of it takes 51 seconds.
struct RS41Calibration: Equatable, Sendable {
    static let pieces = 51
    private var bytes = [UInt8](repeating: 0, count: 51 * 16)
    private(set) var held: Set<Int> = []

    /// The pieces each value needs.
    static let forTemperature = Set(3 ... 7)
    static let forHumidity = Set(3 ... 20).union(42 ... 46)
    static let forPressure = Set(37 ... 42)
    static let forName = Set(33 ... 34)

    mutating func add(_ piece: [UInt8], number: Int) {
        guard (0 ..< Self.pieces).contains(number), piece.count == 16 else { return }
        bytes.replaceSubrange(16 * number ..< 16 * (number + 1), with: piece)
        held.insert(number)
    }

    func holds(_ needed: Set<Int>) -> Bool { needed.isSubset(of: held) }

    /// "RS41-NG".
    var typeName: String? {
        guard holds(Self.forName) else { return nil }
        let name = String(decoding: bytes[0x218 ..< 0x222].prefix { $0 > 32 && $0 < 127 }, as: UTF8.self)
        return name.hasPrefix("RS41") ? name : nil
    }

    private func value(_ at: Int, _ n: Int = 0) -> Double { bytes.f32(at + 4 * n) }

    /// The polynomial with `count` coefficients from `at`.
    private func polynomial(_ at: Int, _ count: Int, _ x: Double) -> Double {
        (0 ..< count).reversed().reduce(0.0) { $0 * x + value(at, $1) }
    }

    /// A platinum resistor's temperature before its own correction, °C.
    private func resistor(_ share: Double, scale: Int, curve: Int) -> Double {
        let low = value(0x03D), high = value(0x041)
        let ohms = (low + (high - low) * share) * value(scale)
        return polynomial(curve, 3, ohms)
    }

    /// °C.
    func temperature(_ m: RS41Frame.Measurements) -> Double? {
        guard holds(Self.forTemperature), let share = m.temperature.share else { return nil }
        let t = resistor(share, scale: 0x059, curve: 0x04D)
        let out = t + polynomial(0x05D, 6, t)
        return (-120 ... 70).contains(out) ? out : nil
    }

    /// Hectopascals, for sondes with a pressure sensor.
    func pressure(_ m: RS41Frame.Measurements) -> Double? {
        guard holds(Self.forPressure), let share = m.pressure?.share, share != 0 else { return nil }
        let r = m.pressureSensorTemperature
        func p(_ n: Int) -> Double { value(0x25E, n) }
        func across(_ n: [Int]) -> Double { n.reversed().reduce(0.0) { $0 * r + p($1) } }
        let weights = [across([0, 7, 11, 15]), across([1, 8, 12, 16]), across([2, 9, 13, 17]), across([3, 10, 14]), p(4), p(5)]
        let x = p(6) / share
        let out = weights.reversed().reduce(0.0) { $0 * x + $1 }
        return (1 ... 1_100).contains(out) ? out : nil
    }

    /// Relative humidity over water, percent.
    /// - pressure: measured, or from the height, hectopascals.
    func humidity(_ m: RS41Frame.Measurements, temperature: Double, pressure: Double) -> Double? {
        guard holds(Self.forHumidity), let share = m.humidity.share, let warm = m.humiditySensorTemperature.share else { return nil }
        let heated = resistor(warm, scale: 0x131, curve: 0x125)
        let sensor = heated + polynomial(0x135, 6, heated)
        guard (-120 ... 200).contains(sensor), value(0x075) != 0 else { return nil }
        let low = value(0x045), high = value(0x049)
        var c = ((low + (high - low) * share) / value(0x075) - 1) * value(0x079)
        let t = (sensor - 20) / 180, p = pressure / 1_000
        var correction = 0.0, power = 1.0
        for i in 0 ..< 3 {
            let x = value(0x2A6, i)
            correction += polynomial(0x2BA + 16 * i, 4, t) * (x * p / (1 + x * p) - x * power / (1 + x))
            power *= c
        }
        c -= correction
        var out = 0.0
        for j in (0 ..< 7).reversed() { out = out * c + polynomial(0x07D + 24 * j, 6, t) }
        // The sensor is heated: what it feels must be brought to the air's temperature.
        out *= Self.saturation(sensor) / Self.saturation(temperature)
        return out.isFinite ? min(100, max(0, out)) : nil
    }

    /// Water vapor pressure at saturation over water (Hyland and Wexler 1983,
    /// with the temperature brought from ITS-90 to IPTS-68), hectopascals.
    static func saturation(_ celsius: Double) -> Double {
        let k = celsius + 273.15
        let t = -0.4931358 + k * (1.0046094296 + k * (-1.3746454e-5 + k * 1.2743214e-8))
        let series = 1.3914993 + t * (-4.8640239e-2 + t * (4.1764768e-5 - t * 1.4452093e-8))
        return exp(-5_800.2206 / t + 6.5459673 * log(t) + series) / 100
    }
}
