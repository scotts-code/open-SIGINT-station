// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A 48-bit IEEE MAC address, such as a Wi-Fi BSSID.
public struct MACAddress: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    /// Parses "aa:bb:cc:dd:ee:ff" or "aa-bb-cc-dd-ee-ff", any case.
    public init?(_ text: String) {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        self.bytes = bytes
    }

    public var description: String { bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }

    /// Locally administered addresses: phones use them as randomized
    /// addresses when probing, so they do not identify a device for long.
    public var isLocallyAdministered: Bool { bytes[0] & 0x02 != 0 }

    public var isBroadcast: Bool { bytes.allSatisfy { $0 == 0xFF } }

    public static func < (a: MACAddress, b: MACAddress) -> Bool { a.bytes.lexicographicallyPrecedes(b.bytes) }
}

/// Wi-Fi security as advertised in beacons.
public enum WiFiSecurity: String, Codable, Sendable, Comparable {
    case open
    case wep
    case wpa
    case wpa2
    case wpa3
    case unknown

    public static func < (a: WiFiSecurity, b: WiFiSecurity) -> Bool {
        let order: [WiFiSecurity] = [.unknown, .open, .wep, .wpa, .wpa2, .wpa3]
        return order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }
}

public enum WiFiChannel {
    /// Center frequency of a Wi-Fi channel number in MHz: 2.4 GHz channels
    /// 1 to 14, then 5 GHz channels. nil for numbers that are neither.
    public static func frequencyMHz(channel: Int) -> Double? {
        switch channel {
        case 1...13: return 2407 + 5 * Double(channel)
        case 14: return 2484
        case 32...177: return 5000 + 5 * Double(channel)
        default: return nil
        }
    }

    public static func channel(frequencyMHz: Double) -> Int? {
        if frequencyMHz == 2484 { return 14 }
        if (2412...2472).contains(frequencyMHz) { return Int((frequencyMHz - 2407) / 5) }
        if (5160...5885).contains(frequencyMHz) { return Int((frequencyMHz - 5000) / 5) }
        return nil
    }
}

/// One thing a passive Wi-Fi scan saw.
public struct WiFiObservation: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// An access point's beacon.
        case beacon
        /// An access point answering a probe.
        case probeResponse
        /// A client device looking for a network.
        case probeRequest
        /// An access point summary line from a Marauder list or info command.
        case accessPointSummary
    }

    public var kind: Kind
    /// The access point for beacons, probe responses and summaries; the
    /// client for probe requests.
    public var address: MACAddress?
    /// Network name; nil when hidden or not sent (a wildcard probe).
    public var ssid: String?
    public var channel: Int?
    public var rssiDBm: Int?
    public var security: WiFiSecurity?
    /// Seconds from the start of the capture, when the file has times.
    /// Marauder stamps packets with time since the board started.
    public var time: Double?

    public init(kind: Kind, address: MACAddress?, ssid: String?, channel: Int?, rssiDBm: Int?, security: WiFiSecurity? = nil, time: Double? = nil) {
        self.kind = kind
        self.address = address
        self.ssid = ssid
        self.channel = channel
        self.rssiDBm = rssiDBm
        self.security = security
        self.time = time
    }

    public var frequencyMHz: Double? { channel.flatMap(WiFiChannel.frequencyMHz(channel:)) }
}
