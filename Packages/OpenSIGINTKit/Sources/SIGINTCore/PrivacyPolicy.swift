// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A band that is never decoded, recorded or listened to.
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

/// Something the privacy policy refused, in words for the person using it.
public struct PrivacyBlock: Error, LocalizedError, Sendable, Equatable {
    public enum Activity: Sendable, Equatable {
        case recording, listening
    }

    public var activity: Activity
    public var band: BlockedBand
    /// The nearest center that would keep a recording clear, Hz.
    public var clearCenter: Double?

    public init(activity: Activity, band: BlockedBand, clearCenter: Double? = nil) {
        self.activity = activity
        self.band = band
        self.clearCenter = clearCenter
    }

    var bandText: String {
        "\(band.name), \(PrivacyPolicy.mhz(band.lowerHz)) to \(PrivacyPolicy.mhz(band.upperHz)) MHz"
    }

    public var errorDescription: String? {
        switch activity {
        case .listening:
            return "Listening is off in this private band (\(bandText))."
        case .recording:
            var text = "Raw signal is not recorded in private bands, and this span touches one (\(bandText))."
            if let clearCenter {
                text += String(format: " Center on %.3f MHz, or use a lower sample rate, to stay clear of it.", clearCenter / 1e6)
            }
            return text
        }
    }
}

/// The privacy guardrail (requirement N-12): a configurable blocklist of
/// bands and modes that are never decoded, recorded or listened to. It is
/// on by default in every build. The rules live here and are applied in
/// three places that everything goes through:
///
/// * `DecoderRegistry` before any decoder runs;
/// * `IQRecorder` before any raw signal is written to disk;
/// * `AudioDemodulator` before any audio is made (speakers and WAV files).
///
/// To lift the recording or the listening block, set `blocksRecording` or
/// `blocksListening` to false in `usDefault`; nothing else has to change.
/// Decoding stays blocked either way.
public struct PrivacyPolicy: Sendable, Codable, Equatable {
    public var blockedBands: [BlockedBand]
    public var blockedModes: [BlockedMode]
    /// Raw signal from the blocked bands is not written to disk.
    public var blocksRecording: Bool
    /// The blocked bands are not turned into audio.
    public var blocksListening: Bool

    public init(blockedBands: [BlockedBand], blockedModes: [BlockedMode], blocksRecording: Bool = true, blocksListening: Bool = true) {
        self.blockedBands = blockedBands
        self.blockedModes = blockedModes
        self.blocksRecording = blocksRecording
        self.blocksListening = blocksListening
    }

    /// A policy file from before the two switches existed blocks both.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockedBands = try c.decode([BlockedBand].self, forKey: .blockedBands)
        blockedModes = try c.decode([BlockedMode].self, forKey: .blockedModes)
        blocksRecording = try c.decodeIfPresent(Bool.self, forKey: .blocksRecording) ?? true
        blocksListening = try c.decodeIfPresent(Bool.self, forKey: .blocksListening) ?? true
    }

    /// May IQ in `lowerHz`...`upperHz` be recorded?
    public func checkRecording(lowerHz: Double, upperHz: Double) -> PolicyDecision {
        let reasons = blocksRecording ? bandReasons(lowerHz, upperHz) : []
        return reasons.isEmpty ? .allowed : .blocked(reasons: reasons)
    }

    /// Throws `PrivacyBlock` when a recording `sampleRate` wide around
    /// `centerFrequency` may not be written. The whole width counts, since
    /// all of it goes into the file. A recording with no known frequency
    /// (some imported files) passes: a receiver always reports one.
    public func requireRecordable(centerFrequency: Double?, sampleRate: Double) throws {
        guard blocksRecording, let center = centerFrequency else { return }
        let half = sampleRate / 2
        guard let band = blockedBands.first(where: { $0.overlaps(center - half, center + half) }) else { return }
        throw PrivacyBlock(activity: .recording, band: band, clearCenter: clearCenter(near: center, width: sampleRate))
    }

    /// Why audio may not be made from `lowerHz`...`upperHz` (the filter's
    /// passband, not the whole capture), or nil when it may.
    public func listeningBlock(lowerHz: Double, upperHz: Double) -> PrivacyBlock? {
        guard blocksListening, let band = blockedBands.first(where: { $0.overlaps(min(lowerHz, upperHz), max(lowerHz, upperHz)) })
        else { return nil }
        return PrivacyBlock(activity: .listening, band: band)
    }

    /// The center nearest to `center`, on a whole kHz, where a span of
    /// `width` touches no blocked band.
    func clearCenter(near center: Double, width: Double) -> Double? {
        let half = width / 2
        var candidates: [Double] = []
        for band in blockedBands {
            candidates.append(((band.lowerHz - half) / 1e3).rounded(.down) * 1e3)
            candidates.append(((band.upperHz + half) / 1e3).rounded(.up) * 1e3)
        }
        let clear = candidates.filter { c in c > half && !blockedBands.contains { $0.overlaps(c - half, c + half) } }
        return clear.min { abs($0 - center) < abs($1 - center) }
    }

    public func bandReasons(_ lo: Double, _ hi: Double) -> [String] {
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

    static let cellular = "cellular telephone traffic is private"
    static let cordless = "cordless telephone calls are private"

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
