// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A closed frequency range in hertz.
public struct FrequencyRange: Codable, Sendable, Hashable {
    public var lowerHz: Double
    public var upperHz: Double

    public init(lowerHz: Double, upperHz: Double) {
        self.lowerHz = min(lowerHz, upperHz)
        self.upperHz = max(lowerHz, upperHz)
    }

    public var widthHz: Double { upperHz - lowerHz }
    public var centerHz: Double { (lowerHz + upperHz) / 2 }

    public func contains(_ frequencyHz: Double) -> Bool {
        frequencyHz >= lowerHz && frequencyHz <= upperHz
    }

    /// True if all of `other` lies inside this range.
    public func contains(_ other: FrequencyRange) -> Bool {
        other.lowerHz >= lowerHz && other.upperHz <= upperHz
    }

    public func overlaps(_ other: FrequencyRange) -> Bool {
        other.lowerHz <= upperHz && other.upperHz >= lowerHz
    }
}

/// A value that depends on frequency, such as a gain or noise figure table.
public struct FrequencyPoint: Codable, Sendable, Hashable {
    public var frequencyHz: Double
    public var value: Double

    public init(frequencyHz: Double, value: Double) {
        self.frequencyHz = frequencyHz
        self.value = value
    }
}

extension Array where Element == FrequencyPoint {
    /// Linear interpolation in frequency, held constant beyond the first and
    /// last points; nil for an empty table.
    public func interpolated(atHz frequency: Double) -> Double? {
        let points = sorted { $0.frequencyHz < $1.frequencyHz }
        guard let first = points.first, let last = points.last else { return nil }
        if frequency <= first.frequencyHz { return first.value }
        if frequency >= last.frequencyHz { return last.value }
        for (a, b) in zip(points, points.dropFirst()) where frequency <= b.frequencyHz {
            let span = b.frequencyHz - a.frequencyHz
            guard span > 0 else { return b.value }
            return a.value + (b.value - a.value) * (frequency - a.frequencyHz) / span
        }
        return last.value
    }
}
