// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A synthetic scene: a set of emitters plus complex white Gaussian noise,
/// rendered at one sample rate around one center frequency.
///
/// A scene is plain data (Codable), so it can be saved as JSON, passed to the
/// `sigint-synth` command-line tool, and stored in the recording it produces
/// so the recording can always be regenerated. Rendering is deterministic:
/// the same scene and seed give the same samples on every platform.
public struct SynthScene: Codable, Sendable, Equatable {
    /// Complex samples per second.
    public var sampleRate: Double
    /// Radio frequency at 0 Hz in the baseband signal. Emitter frequencies
    /// are given as offsets from it.
    public var centerFrequencyHz: Double
    /// Length of the scene in seconds.
    public var duration: Double
    /// Seed for every random choice: noise, PRI jitter, LoRa payloads.
    public var seed: UInt64
    /// Total noise power across the whole sample bandwidth, in dBFS. nil
    /// renders without noise (useful for exact tests), in which case no
    /// emitter can set its level as an SNR.
    public var noisePowerDBFS: Double?
    public var emitters: [EmitterSpec]
    /// Free text for the recording's `core:description`.
    public var description: String?
    /// An imperfect receiver to imitate (ADC bits, clipping, passband, DC
    /// offset), or nil for an ideal floating-point capture.
    public var receiver: ReceiverModel?

    public init(
        sampleRate: Double,
        centerFrequencyHz: Double,
        duration: Double,
        seed: UInt64 = 1,
        noisePowerDBFS: Double? = -60,
        emitters: [EmitterSpec],
        description: String? = nil,
        receiver: ReceiverModel? = nil
    ) {
        self.sampleRate = sampleRate
        self.centerFrequencyHz = centerFrequencyHz
        self.duration = duration
        self.seed = seed
        self.noisePowerDBFS = noisePowerDBFS
        self.emitters = emitters
        self.description = description
        self.receiver = receiver
    }

    /// Number of complex samples the scene renders to.
    public var sampleCount: Int { Int((duration * sampleRate).rounded(.down)) }

    /// Loads a scene from JSON.
    public static func decode(from data: Data) throws -> SynthScene {
        try JSONDecoder().decode(SynthScene.self, from: data)
    }

    /// The scene as pretty-printed JSON with sorted keys.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// How strong an emitter is.
///
/// Power is that of the complex envelope while the emitter is on: the
/// carrier power for CW, AM and FM, the in-pulse power for pulsed emitters
/// (before any scan modulation), and the in-burst power for LoRa.
public enum SignalLevel: Codable, Sendable, Equatable {
    /// Power relative to full scale, in dBFS.
    case dBFS(Double)
    /// Power relative to the scene's total noise power, in dB. Note that this
    /// is the SNR across the whole sample bandwidth; the SNR after a matched
    /// filter or in a narrow FFT bin is higher by the processing gain.
    case snr(Double)

    private enum CodingKeys: String, CodingKey {
        case dBFS
        case snrDB
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try container.decodeIfPresent(Double.self, forKey: .dBFS) {
            self = .dBFS(value)
        } else if let value = try container.decodeIfPresent(Double.self, forKey: .snrDB) {
            self = .snr(value)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A level needs \"dBFS\" or \"snrDB\"."))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .dBFS(let value): try container.encode(value, forKey: .dBFS)
        case .snr(let value): try container.encode(value, forKey: .snrDB)
        }
    }
}

/// One emitter in a scene. In JSON each emitter is an object with a `type`
/// field ("cw", "am", "fm", "pulsed", "sweep", "lora" or "packet") and the fields of
/// that type's spec.
public enum EmitterSpec: Codable, Sendable, Equatable {
    case cw(CWSpec)
    case am(AMSpec)
    case fm(FMSpec)
    case pulsed(PulsedSpec)
    case sweep(SweepSpec)
    case lora(LoRaSpec)
    case packet(PacketSpec)

    public var id: String {
        switch self {
        case .cw(let spec): return spec.id
        case .am(let spec): return spec.id
        case .fm(let spec): return spec.id
        case .pulsed(let spec): return spec.id
        case .sweep(let spec): return spec.id
        case .lora(let spec): return spec.id
        case .packet(let spec): return spec.id
        }
    }

    public var kind: EmitterKind {
        switch self {
        case .cw: return .cw
        case .am: return .am
        case .fm: return .fm
        case .pulsed: return .pulsed
        case .sweep: return .sweep
        case .lora: return .lora
        case .packet: return .packet
        }
    }

    private enum TypeKey: String, CodingKey { case type }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: TypeKey.self)
        let kind = try container.decode(EmitterKind.self, forKey: .type)
        switch kind {
        case .cw: self = .cw(try CWSpec(from: decoder))
        case .am: self = .am(try AMSpec(from: decoder))
        case .fm: self = .fm(try FMSpec(from: decoder))
        case .pulsed: self = .pulsed(try PulsedSpec(from: decoder))
        case .sweep: self = .sweep(try SweepSpec(from: decoder))
        case .lora: self = .lora(try LoRaSpec(from: decoder))
        case .packet: self = .packet(try PacketSpec(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: TypeKey.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .cw(let spec): try spec.encode(to: encoder)
        case .am(let spec): try spec.encode(to: encoder)
        case .fm(let spec): try spec.encode(to: encoder)
        case .pulsed(let spec): try spec.encode(to: encoder)
        case .sweep(let spec): try spec.encode(to: encoder)
        case .lora(let spec): try spec.encode(to: encoder)
        case .packet(let spec): try spec.encode(to: encoder)
        }
    }
}

/// The emitter types the generator can make.
public enum EmitterKind: String, Codable, Sendable, CaseIterable {
    case cw, am, fm, pulsed, sweep, lora, packet
}

/// Why a scene cannot be rendered.
public enum SynthError: LocalizedError, Equatable {
    case invalidScene(String)
    case invalidEmitter(id: String, reason: String)
    case duplicateEmitterID(String)
    case snrWithoutNoise(id: String)
    case outOfBand(id: String, lowerOffsetHz: Double, upperOffsetHz: Double, nyquistHz: Double)

    public var errorDescription: String? {
        switch self {
        case .invalidScene(let reason):
            return "Invalid scene: \(reason)"
        case .invalidEmitter(let id, let reason):
            return "Emitter \(id): \(reason)"
        case .duplicateEmitterID(let id):
            return "Two emitters share the id \(id)."
        case .snrWithoutNoise(let id):
            return "Emitter \(id) sets its level as an SNR, but the scene has no noise."
        case .outOfBand(let id, let lower, let upper, let nyquist):
            return String(format: "Emitter %@ spans %.0f to %.0f Hz from center, outside the +/-%.0f Hz the sample rate can represent.", id, lower, upper, nyquist)
        }
    }
}
