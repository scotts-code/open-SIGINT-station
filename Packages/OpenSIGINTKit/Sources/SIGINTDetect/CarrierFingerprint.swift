// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// External features of one transmission, for telling transmitters ("users")
/// apart within a channel without demodulating. Each number carries its
/// standard uncertainty so matches are judged in measurement sigmas.
public struct CarrierFingerprint: Sendable, Codable, Equatable {
    public var modulation: ModulationClass
    /// PSK order or FSK tone count (0 when not applicable).
    public var order: Int
    /// Carrier frequency, absolute, hertz. Offsets between transmitters on
    /// one channel are the strongest feature: the receiver's own error is
    /// common to all of them.
    public var frequency: MeasuredValue?
    public var bandwidth: MeasuredValue?
    public var symbolRate: MeasuredValue?
    public var shift: MeasuredValue?
    /// How long the transmission lasted, seconds (a hint only).
    public var duration: Double?
    /// Level above the noise floor, dB (a weak hint: HF fading moves it).
    public var snrDB: Double?

    public init(modulation: ModulationClass, order: Int = 0, frequency: MeasuredValue? = nil, bandwidth: MeasuredValue? = nil,
                symbolRate: MeasuredValue? = nil, shift: MeasuredValue? = nil, duration: Double? = nil, snrDB: Double? = nil) {
        self.modulation = modulation
        self.order = order
        self.frequency = frequency
        self.bandwidth = bandwidth
        self.symbolRate = symbolRate
        self.shift = shift
        self.duration = duration
        self.snrDB = snrDB
    }
}

/// One transmitter seen in a channel: the running average of its fingerprints.
public struct CarrierUser: Sendable, Codable, Equatable, Identifiable {
    public var id: Int
    /// A, B, C... within the channel, until the user renames it.
    public var name: String
    public var fingerprint: CarrierFingerprint
    public var transmissions: Int
    public var firstSeen: Double
    public var lastSeen: Double

    public init(id: Int, name: String, fingerprint: CarrierFingerprint, transmissions: Int, firstSeen: Double, lastSeen: Double) {
        self.id = id
        self.name = name
        self.fingerprint = fingerprint
        self.transmissions = transmissions
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }
}

/// How sure a match is.
public enum UserMatchConfidence: String, Sendable, Codable {
    /// One user fits and no other does.
    case clear
    /// More than one user fits: the closest is named, the others listed.
    case ambiguous
    /// No user fits: a new one was made.
    case new
}

public struct UserMatch: Sendable, Equatable {
    public var userID: Int
    public var confidence: UserMatchConfidence
    /// Other users that also fit (for "A or B").
    public var alternatives: [Int]
    /// The largest feature deviation from the chosen user, in sigmas.
    public var worstDeviation: Double
}

/// Assigns transmissions to users within one channel.
public struct UserMatcher: Sendable {
    /// Features within this many combined sigmas agree.
    public var agreeSigmas = 2.5
    /// Floors on the uncertainty of each comparison, so a very precise
    /// measurement does not split one transmitter into many.
    public var frequencyFloorHz = 3.0
    public var bandwidthFloorFraction = 0.15
    public var symbolRateFloorFraction = 0.02

    public init() {}

    /// The worst deviation between two fingerprints in sigmas, or nil when
    /// they cannot be the same transmitter (different modulation or order).
    public func deviation(_ a: CarrierFingerprint, _ b: CarrierFingerprint) -> Double? {
        if a.modulation != .unknown && b.modulation != .unknown && a.modulation != b.modulation { return nil }
        if a.order > 0 && b.order > 0 && a.order != b.order { return nil }
        var worst = 0.0
        func compare(_ x: MeasuredValue?, _ y: MeasuredValue?, floor: (Double) -> Double) {
            guard let x, let y else { return }
            let sigma = max((x.standardUncertainty * x.standardUncertainty + y.standardUncertainty * y.standardUncertainty)
                .squareRoot(), floor(max(abs(x.value), abs(y.value))))
            worst = max(worst, abs(x.value - y.value) / max(sigma, 1e-12))
        }
        compare(a.frequency, b.frequency) { _ in frequencyFloorHz }
        compare(a.bandwidth, b.bandwidth) { $0 * bandwidthFloorFraction }
        compare(a.symbolRate, b.symbolRate) { $0 * symbolRateFloorFraction }
        compare(a.shift, b.shift) { $0 * symbolRateFloorFraction + frequencyFloorHz }
        return worst
    }

    /// Matches a transmission against a channel's users, updating the list:
    /// the chosen user's fingerprint is averaged in, or a new user is added.
    public func assign(_ print: CarrierFingerprint, time: Double, to users: inout [CarrierUser]) -> UserMatch {
        let scored = users.compactMap { user -> (Int, Double)? in
            guard let d = deviation(print, user.fingerprint), d <= agreeSigmas else { return nil }
            return (user.id, d)
        }.sorted { $0.1 < $1.1 }
        if let best = scored.first, let index = users.firstIndex(where: { $0.id == best.0 }) {
            users[index].fingerprint = Self.average(users[index].fingerprint, print, weight: users[index].transmissions)
            users[index].transmissions += 1
            users[index].lastSeen = time
            return UserMatch(userID: best.0, confidence: scored.count == 1 ? .clear : .ambiguous,
                             alternatives: scored.dropFirst().map(\.0), worstDeviation: best.1)
        }
        let id = (users.map(\.id).max() ?? 0) + 1
        users.append(CarrierUser(id: id, name: Self.name(index: users.count), fingerprint: print, transmissions: 1,
                                 firstSeen: time, lastSeen: time))
        return UserMatch(userID: id, confidence: .new, alternatives: [], worstDeviation: 0)
    }

    /// A, B, ... Z, AA, AB, ...
    public static func name(index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return index < 26 ? String(letters[index]) : name(index: index / 26 - 1) + String(letters[index % 26])
    }

    /// Running average of a user's fingerprint (at most the last ten weigh in).
    static func average(_ old: CarrierFingerprint, _ new: CarrierFingerprint, weight: Int) -> CarrierFingerprint {
        let w = Double(min(max(weight, 1), 10))
        func mix(_ a: MeasuredValue?, _ b: MeasuredValue?) -> MeasuredValue? {
            guard let a else { return b }
            guard let b else { return a }
            let value = (a.value * w + b.value) / (w + 1)
            // Uncertainty of a typical single measurement, not the mean, so
            // the next transmission is judged fairly.
            let u = (a.standardUncertainty * w + b.standardUncertainty) / (w + 1)
            return MeasuredValue(value, uncertainty: u, unit: a.unit)
        }
        var out = old
        if out.modulation == .unknown { out.modulation = new.modulation }
        if out.order == 0 { out.order = new.order }
        out.frequency = mix(old.frequency, new.frequency)
        out.bandwidth = mix(old.bandwidth, new.bandwidth)
        out.symbolRate = mix(old.symbolRate, new.symbolRate)
        out.shift = mix(old.shift, new.shift)
        if let a = old.duration, let b = new.duration { out.duration = (a * w + b) / (w + 1) } else { out.duration = old.duration ?? new.duration }
        if let a = old.snrDB, let b = new.snrDB { out.snrDB = (a * w + b) / (w + 1) } else { out.snrDB = old.snrDB ?? new.snrDB }
        return out
    }
}
