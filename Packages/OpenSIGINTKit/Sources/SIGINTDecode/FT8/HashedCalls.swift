// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Call signs in FT8 and FT4 messages that do not fit the 28 bits of a
/// standard call: a prefix or suffix (PJ4/K1ABC), or a special event call
/// (YW18FIFA). One message can hold one of them in full, in 58 bits; the
/// other station is then sent as a hash of 12 bits, and elsewhere a long
/// call is a hash of 22 bits. From the public-domain programs published
/// with the protocol's QEX paper.
public enum LongCall {
    static let alphabet = Array(" 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ/")
    static let length = 11

    /// The call as a number of 11 base-38 digits, spaces at the end.
    static func number(_ call: String) -> UInt64? {
        let c = Array(call)
        guard (1 ... length).contains(c.count) else { return nil }
        var n: UInt64 = 0
        for i in 0 ..< length {
            guard let digit = alphabet.firstIndex(of: i < c.count ? c[i] : " ") else { return nil }
            n = 38 * n + UInt64(digit)
        }
        return n
    }

    /// The call in a 58-bit field, or nil if what it holds cannot be one.
    static func call(_ number: UInt64) -> String? {
        var v = number
        var c = [Character](repeating: " ", count: length)
        for i in stride(from: length - 1, through: 0, by: -1) {
            c[i] = alphabet[Int(v % 38)]
            v /= 38
        }
        let call = String(c).trimmingCharacters(in: .whitespaces)
        guard v == 0, isPlausible(call) else { return nil }
        return call
    }

    /// Three characters or more, a letter and a digit, no space inside, and
    /// slashes only between other characters.
    static func isPlausible(_ call: String) -> Bool {
        guard (3 ... length).contains(call.count), call.contains(where: \.isLetter), call.contains(where: \.isNumber) else { return false }
        let parts = call.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count <= 3 && !parts.contains("") && !call.contains(" ")
    }

    /// The call's hash, its first 10, 12 or 22 bits.
    static func hash(_ call: String, bits: Int) -> UInt32? {
        number(call).map { UInt32((47_055_833_459 &* $0) >> UInt64(64 - bits)) }
    }
}

/// The call signs heard lately, to name the stations that FT8 and FT4
/// messages give only as a hash. Different calls can have the same hash, so a
/// station is named only if one call heard on that band within an hour fits.
public struct HashedCalls: Sendable {
    struct Heard {
        var call: String
        var hash22: UInt32
        var frequencyHz: Double
        var time: Date
    }

    private var heard: [Heard] = []
    static let memory = 3600.0
    /// FT8 and FT4 signals this close are on the same band.
    static let bandHz = 10_000.0
    static let most = 4000

    public init() {}

    /// Remembers the calls a message gives in full.
    public mutating func learn(_ fields: [String: String], frequencyHz: Double, time: Date) {
        for key in ["call1", "call2"] {
            guard let call = fields[key], LongCall.isPlausible(call), let hash = LongCall.hash(call, bits: 22) else { continue }
            if let i = heard.firstIndex(where: { $0.hash22 == hash && $0.call == call && abs($0.frequencyHz - frequencyHz) < Self.bandHz }) {
                heard[i].time = max(heard[i].time, time)
            } else {
                heard.append(Heard(call: call, hash22: hash, frequencyHz: frequencyHz, time: time))
                if heard.count > Self.most {
                    heard.sort { $0.time < $1.time }
                    heard.removeFirst(Self.most / 4)
                }
            }
        }
    }

    /// Puts the calls it knows in place of "<...>", in angle brackets.
    public func name(text: inout String, fields: inout [String: String], frequencyHz: Double, time: Date) {
        guard fields["hash1"] != nil || fields["hash2"] != nil, let first = fields["call1"], let second = fields["call2"] else { return }
        let start = first + " " + second
        guard text.hasPrefix(start) else { return }
        for n in ["1", "2"] {
            guard let value = fields["hash" + n].flatMap({ UInt32($0) }), let bits = fields["hashBits"].flatMap({ UInt32($0) }),
                  fields["call" + n] == FT8Message.unknownCall else { continue }
            let fitting = Set(heard.filter {
                $0.hash22 >> (22 - bits) == value && abs($0.frequencyHz - frequencyHz) < Self.bandHz
                    && abs($0.time.timeIntervalSince(time)) < Self.memory
            }.map(\.call))
            if fitting.count == 1, let call = fitting.first { fields["call" + n] = "<\(call)>" }
        }
        text = (fields["call1"] ?? first) + " " + (fields["call2"] ?? second) + text.dropFirst(start.count)
    }
}
