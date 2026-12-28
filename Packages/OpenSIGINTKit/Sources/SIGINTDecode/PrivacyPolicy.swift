// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A band that is never demodulated, decoded or recorded.
public struct BlockedBand: Sendable, Codable, Equatable {
    public var name: String
    public var lowerHz: Double
    public var upperHz: Double
    public var reason: String

    public init(name: String, lowerHz: Double, upperHz: Double, reason: String) {
        self.name = name
        self.lowerHz = lowerHz
        self.upperHz = upperHz
        self.reason = reason
    }

    public func overlaps(_ lo: Double, _ hi: Double) -> Bool { lo < upperHz && hi > lowerHz }
}

/// A mode whose content is never decoded, wherever it appears. Detection
/// and measurement of its externals still run: the signal is identified,
/// its content is not touched ("ID only").
public struct BlockedMode: Sendable, Codable, Equatable {
    /// Mode tag, as decoders declare them in `DecoderDescriptor.modes`.
    public var mode: String
    public var reason: String

    public init(mode: String, reason: String) {
        self.mode = mode
        self.reason = reason
    }
}

/// The answer to "may this run here?".
public enum PolicyDecision: Sendable, Equatable {
    case allowed
    case blocked(reasons: [String])

    public var isAllowed: Bool { self == .allowed }
}

/// The privacy guardrail (requirement N-12): a configurable blocklist of
/// bands and modes that are never demodulated or recorded. It is on by
/// default in every build. `DecoderRegistry` checks it before any decoder
/// runs, and recorders should call `checkRecording(lowerHz:upperHz:)`
/// before writing IQ.
public struct PrivacyPolicy: Sendable, Codable, Equatable {
    public var blockedBands: [BlockedBand]
    public var blockedModes: [BlockedMode]

    public init(blockedBands: [BlockedBand], blockedModes: [BlockedMode]) {
        self.blockedBands = blockedBands
        self.blockedModes = blockedModes
    }

    /// May `descriptor` decode the band `lowerHz`...`upperHz`? Blocked if
    /// any of the decoder's modes is blocked, or the band touches a
    /// blocked band. An unknown band (no RF frequency) is blocked, because
    /// it cannot be checked.
    public func check(_ descriptor: DecoderDescriptor, lowerHz: Double?, upperHz: Double?) -> PolicyDecision {
        var reasons: [String] = []
        for m in blockedModes where descriptor.modes.contains(m.mode) {
            reasons.append("mode \(m.mode) is blocked: \(m.reason)")
        }
        if let lo = lowerHz, let hi = upperHz {
            reasons += bandReasons(lo, hi)
            if let bands = descriptor.allowedBands, !bands.contains(where: { $0.contains(min(lo, hi)) && $0.contains(max(lo, hi)) }) {
                reasons.append("\(descriptor.name) is decoded only inside \(descriptor.allowedBandsName ?? "its own bands")")
            }
        } else {
            reasons.append("the RF frequency is unknown, so the blocklist cannot be checked")
        }
        return reasons.isEmpty ? .allowed : .blocked(reasons: reasons)
    }

    /// May IQ in `lowerHz`...`upperHz` be recorded?
    public func checkRecording(lowerHz: Double, upperHz: Double) -> PolicyDecision {
        let reasons = bandReasons(lowerHz, upperHz)
        return reasons.isEmpty ? .allowed : .blocked(reasons: reasons)
    }

    func bandReasons(_ lo: Double, _ hi: Double) -> [String] {
        var reasons: [String] = []
        for b in blockedBands where b.overlaps(min(lo, hi), max(lo, hi)) {
            reasons.append("touches \(b.name) (\(Self.mhz(b.lowerHz))-\(Self.mhz(b.upperHz)) MHz): \(b.reason)")
        }
        return reasons
    }

    static func mhz(_ hz: Double) -> String { String(format: "%g", hz / 1e6) }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func load(from data: Data) throws -> PrivacyPolicy {
        try JSONDecoder().decode(PrivacyPolicy.self, from: data)
    }

    // MARK: - Defaults

    static let cellular = "cellular telephone traffic is private (US 18 U.S.C. 2511, 47 U.S.C. 605)"
    static let cordless = "cordless telephone calls are private (18 U.S.C. 2510)"

    /// The default US blocklist: cellular and PCS bands, DECT 6.0 and old
    /// 46/49 MHz cordless phones, and 900 MHz paging; content of cellular,
    /// cordless, paging, Bluetooth and Wi-Fi payloads, and encrypted
    /// digital voice, anywhere.
    public static let usDefault = PrivacyPolicy(
        blockedBands: [
            BlockedBand(name: "46/49 MHz cordless phones", lowerHz: 43.71e6, upperHz: 50.0e6, reason: cordless),
            BlockedBand(name: "600 MHz cellular", lowerHz: 617e6, upperHz: 698e6, reason: cellular),
            BlockedBand(name: "700 MHz cellular (lower)", lowerHz: 698e6, upperHz: 756e6, reason: cellular),
            BlockedBand(name: "700 MHz cellular (upper C)", lowerHz: 777e6, upperHz: 787e6, reason: cellular),
            BlockedBand(name: "800 MHz cellular uplink", lowerHz: 824e6, upperHz: 849e6, reason: cellular),
            BlockedBand(name: "800 MHz cellular downlink", lowerHz: 869e6, upperHz: 894e6, reason: cellular),
            BlockedBand(name: "900 MHz paging", lowerHz: 929e6, upperHz: 932e6, reason: "paging messages are private"),
            BlockedBand(name: "AWS-3/AWS-1 uplink", lowerHz: 1695e6, upperHz: 1780e6, reason: cellular),
            BlockedBand(name: "PCS", lowerHz: 1850e6, upperHz: 1995e6, reason: cellular),
            BlockedBand(name: "DECT 6.0 cordless phones", lowerHz: 1920e6, upperHz: 1930e6, reason: cordless),
            BlockedBand(name: "AWS downlink", lowerHz: 2110e6, upperHz: 2200e6, reason: cellular),
            BlockedBand(name: "WCS", lowerHz: 2305e6, upperHz: 2360e6, reason: cellular),
            BlockedBand(name: "BRS/EBS", lowerHz: 2496e6, upperHz: 2690e6, reason: cellular),
            BlockedBand(name: "CBRS and C-band", lowerHz: 3550e6, upperHz: 3980e6, reason: cellular),
        ],
        blockedModes: [
            BlockedMode(mode: "cellular", reason: cellular),
            BlockedMode(mode: "cordless-phone", reason: cordless),
            BlockedMode(mode: "paging", reason: "paging messages are private"),
            BlockedMode(mode: "bluetooth-payload", reason: "Bluetooth payloads are ID only"),
            BlockedMode(mode: "wifi-payload", reason: "Wi-Fi payloads are ID only"),
            BlockedMode(mode: "encrypted-voice", reason: "encrypted digital voice is ID only; there are no decryption features"),
        ]
    )
}
