// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// One channel the station works on: a frequency and filter on one tuner,
/// how it sounds, and the decoder that reads it, if any. Any number of them
/// run at once. This is what the user set up; whether it runs right now
/// follows from what the tuners hear (`ChannelList.state(of:heard:policy:)`).
///
/// Holds no receiver serial number: `TunerRef` is local to this Mac.
public struct ListenChannel: Identifiable, Equatable, Sendable {
    public var id: ChannelID
    /// The number shown on its badge, from 1.
    public internal(set) var number: Int
    /// The user's name for it; empty shows "Channel 3".
    public var name: String
    public var tuner: TunerRef
    /// Frequency, mode, filter, squelch: how the channel is made into sound.
    /// A channel that decodes has these too, since it can also be heard.
    public var demod: DemodSettings
    /// The decoder reading this channel ("ft8", "cw-live"); nil only listens.
    public var decoderID: String?
    /// The band that decoder reads, relative to the frequency, Hz. FT8 reads
    /// 100 to 3100 Hz above its dial. Nil: the filter's passband.
    public var decoderBand: ClosedRange<Double>?
    /// 0 to 1, as on the slider.
    public var volume: Float { didSet { volume = Self.clamped(volume, 0, 1) } }
    /// -1 is left only, 0 both sides, 1 right only.
    public var balance: Float { didSet { balance = Self.clamped(balance, -1, 1) } }
    public var isMuted: Bool
    public var isSoloed: Bool
    /// Lowers the other channels while this one carries a signal.
    public var hasPriority: Bool

    public init(id: ChannelID = .make(), number: Int = 0, name: String = "", tuner: TunerRef, demod: DemodSettings,
                decoderID: String? = nil, decoderBand: ClosedRange<Double>? = nil, volume: Float = 0.5, balance: Float = 0,
                isMuted: Bool? = nil, isSoloed: Bool = false, hasPriority: Bool = false) {
        self.id = id
        self.number = number
        self.name = name
        self.tuner = tuner
        self.demod = demod
        self.decoderID = decoderID
        self.decoderBand = decoderBand
        self.volume = Self.clamped(volume, 0, 1)
        self.balance = Self.clamped(balance, -1, 1)
        // A decoder's tones are seldom wanted, so it starts muted.
        self.isMuted = isMuted ?? (decoderID != nil)
        self.isSoloed = isSoloed
        self.hasPriority = hasPriority
    }

    public var frequencyHz: Double {
        get { demod.vfoFrequency }
        set { demod.vfoFrequency = newValue }
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Channel \(number)" : trimmed
    }

    /// The filter's passband, Hz.
    public var passbandHz: ClosedRange<Double> { passbandHz(at: frequencyHz) }

    /// What the decoder reads, Hz; nil when there is no decoder.
    public var decodedHz: ClosedRange<Double>? { decodedHz(at: frequencyHz) }

    func passbandHz(at frequency: Double) -> ClosedRange<Double> {
        let band = demod.mode.passband(bandwidth: demod.bandwidth)
        return frequency + band.low ... frequency + band.high
    }

    func decodedHz(at frequency: Double) -> ClosedRange<Double>? {
        guard decoderID != nil else { return nil }
        guard let band = decoderBand else { return passbandHz(at: frequency) }
        return frequency + band.lowerBound ... frequency + band.upperBound
    }

    /// Whether a tuner hearing `range` covers the channel at `frequency`. A
    /// listener needs its frequency inside, as Listen always did; a decoder
    /// needs everything it reads.
    func isCovered(by range: ClosedRange<Double>, at frequency: Double) -> Bool {
        guard range.contains(frequency) else { return false }
        guard let band = decodedHz(at: frequency) else { return true }
        return range.contains(band.lowerBound) && range.contains(band.upperBound)
    }

    /// Speaker gain for the volume slider: squared, so the slider feels even.
    var sliderGain: Float { volume * volume }

    private static func clamped(_ value: Float, _ low: Float, _ high: Float) -> Float {
        value.isFinite ? min(max(value, low), high) : (low + high) / 2
    }
}

/// Written out by hand, and flat: a field added later then does not make
/// older files unreadable, and the file does not depend on how
/// `DemodSettings` is laid out.
extension ListenChannel: Codable {
    enum CodingKeys: String, CodingKey {
        case id, number, name, tuner, frequencyHz, mode, bandwidthHz, agc, squelchDB, cwPitchHz, deemphasisMicroseconds, manualGainDB, toneSquelchHz
        case decoderID, decoderLowHz, decoderHighHz, volume, balance, muted, solo, priority
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try c.decode(DemodMode.self, forKey: .mode)
        let frequency = try c.decode(Double.self, forKey: .frequencyHz)
        guard frequency.isFinite, frequency > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .frequencyHz, in: c, debugDescription: "The frequency must be above 0 Hz.")
        }
        let plain = DemodSettings(mode: mode, vfoFrequency: frequency)
        let demod = DemodSettings(
            mode: mode, vfoFrequency: frequency,
            bandwidth: try c.decodeIfPresent(Double.self, forKey: .bandwidthHz),
            agc: try c.decodeIfPresent(AudioAGC.self, forKey: .agc) ?? plain.agc,
            squelchDB: try c.decodeIfPresent(Double.self, forKey: .squelchDB),
            cwPitch: try c.decodeIfPresent(Double.self, forKey: .cwPitchHz) ?? plain.cwPitch,
            deemphasisMicroseconds: try c.decodeIfPresent(Double.self, forKey: .deemphasisMicroseconds) ?? plain.deemphasisMicroseconds,
            manualGainDB: try c.decodeIfPresent(Double.self, forKey: .manualGainDB) ?? plain.manualGainDB,
            toneSquelchHz: try c.decodeIfPresent(Double.self, forKey: .toneSquelchHz))
        var band: ClosedRange<Double>?
        if let low = try c.decodeIfPresent(Double.self, forKey: .decoderLowHz),
           let high = try c.decodeIfPresent(Double.self, forKey: .decoderHighHz), low <= high {
            band = low ... high
        }
        self.init(id: try c.decode(ChannelID.self, forKey: .id),
                  number: try c.decodeIfPresent(Int.self, forKey: .number) ?? 0,
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  tuner: try c.decode(TunerRef.self, forKey: .tuner),
                  demod: demod,
                  decoderID: try c.decodeIfPresent(String.self, forKey: .decoderID),
                  decoderBand: band,
                  volume: try c.decodeIfPresent(Float.self, forKey: .volume) ?? 0.5,
                  balance: try c.decodeIfPresent(Float.self, forKey: .balance) ?? 0,
                  isMuted: try c.decodeIfPresent(Bool.self, forKey: .muted),
                  isSoloed: try c.decodeIfPresent(Bool.self, forKey: .solo) ?? false,
                  hasPriority: try c.decodeIfPresent(Bool.self, forKey: .priority) ?? false)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .number)
        try c.encode(name, forKey: .name)
        try c.encode(tuner, forKey: .tuner)
        try c.encode(demod.vfoFrequency, forKey: .frequencyHz)
        try c.encode(demod.mode, forKey: .mode)
        try c.encode(demod.bandwidth, forKey: .bandwidthHz)
        try c.encode(demod.agc, forKey: .agc)
        try c.encodeIfPresent(demod.squelchDB, forKey: .squelchDB)
        try c.encode(demod.cwPitch, forKey: .cwPitchHz)
        try c.encode(demod.deemphasisMicroseconds, forKey: .deemphasisMicroseconds)
        try c.encode(demod.manualGainDB, forKey: .manualGainDB)
        try c.encodeIfPresent(demod.toneSquelchHz, forKey: .toneSquelchHz)
        try c.encodeIfPresent(decoderID, forKey: .decoderID)
        try c.encodeIfPresent(decoderBand?.lowerBound, forKey: .decoderLowHz)
        try c.encodeIfPresent(decoderBand?.upperBound, forKey: .decoderHighHz)
        try c.encode(volume, forKey: .volume)
        try c.encode(balance, forKey: .balance)
        try c.encode(isMuted, forKey: .muted)
        try c.encode(isSoloed, forKey: .solo)
        try c.encode(hasPriority, forKey: .priority)
    }
}
