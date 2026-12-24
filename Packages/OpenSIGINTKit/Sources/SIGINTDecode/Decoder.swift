// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore

/// What a decoder is and what it decodes (requirement F-10: decoders as
/// plug-ins with a common event schema).
public struct DecoderDescriptor: Sendable, Codable, Equatable {
    /// Stable identifier, matching `Signature.decoder` in the signature
    /// library ("ft8", "wspr").
    public var id: String
    public var name: String
    /// Mode tags the privacy policy checks ("ft8", "amateur"; a decoder
    /// for something private would declare "cellular" and never run).
    public var modes: [String]
    /// Narrowest IQ sample rate the decoder accepts, complex samples per
    /// second.
    public var minimumSampleRate: Double
    public var summary: String

    public init(id: String, name: String, modes: [String], minimumSampleRate: Double, summary: String) {
        self.id = id
        self.name = name
        self.modes = modes
        self.minimumSampleRate = minimumSampleRate
        self.summary = summary
    }
}

/// IQ for a decoder: a band of a capture, already shifted so 0 Hz is
/// `centerFrequencyHz`.
public struct DecoderInput: Sendable {
    public var block: IQBlock
    /// The RF band the decoder should search, hertz. The privacy policy is
    /// checked against it.
    public var lowerHz: Double
    public var upperHz: Double
    /// Time of the first sample, seconds since 1970 (UTC), for modes with
    /// time slots. nil when unknown.
    public var startTime: Double?

    public init(block: IQBlock, lowerHz: Double, upperHz: Double, startTime: Double? = nil) {
        self.block = block
        self.lowerHz = lowerHz
        self.upperHz = upperHz
        self.startTime = startTime
    }

    /// The whole block's band, when its center frequency is known.
    public init?(block: IQBlock, startTime: Double? = nil) {
        guard let fc = block.centerFrequency else { return nil }
        self.init(block: block, lowerHz: fc - block.sampleRate / 2, upperHz: fc + block.sampleRate / 2, startTime: startTime)
    }
}

/// One decoded message, in the schema every decoder shares.
public struct DecodedMessage: Sendable, Codable, Equatable {
    public var decoderID: String
    /// Start of the transmission, seconds from the start of the input.
    public var timeOffset: Double
    /// RF frequency of the transmission's lowest tone or carrier, hertz.
    public var frequencyHz: Double
    /// Decoder's own SNR estimate, dB, in the bandwidth the mode uses for
    /// reports (2500 Hz for FT8 and WSPR).
    public var snrDB: Double?
    /// The message as the mode shows it ("CQ K1ABC FN42").
    public var text: String
    /// Mode-specific fields ("i3": "1", "grid": "FN42").
    public var fields: [String: String]

    public init(decoderID: String, timeOffset: Double, frequencyHz: Double, snrDB: Double?, text: String, fields: [String: String] = [:]) {
        self.decoderID = decoderID
        self.timeOffset = timeOffset
        self.frequencyHz = frequencyHz
        self.snrDB = snrDB
        self.text = text
        self.fields = fields
    }
}

/// Proof that the privacy policy allowed a decode. Only `DecoderRegistry`
/// can make one, so a decoder cannot be run around the policy (N-12).
public struct DecodeClearance: Sendable {
    public let decoderID: String
    public let lowerHz: Double
    public let upperHz: Double

    init(decoderID: String, lowerHz: Double, upperHz: Double) {
        self.decoderID = decoderID
        self.lowerHz = lowerHz
        self.upperHz = upperHz
    }
}

/// A decoder plug-in.
public protocol SignalDecoder: Sendable {
    var descriptor: DecoderDescriptor { get }
    /// Decodes everything the decoder finds in the input. Called only by
    /// `DecoderRegistry`, after the privacy check.
    func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage]
}

/// The result of asking the registry to run a decoder.
public enum DecodeOutcome: Sendable {
    case decoded([DecodedMessage])
    /// The privacy policy refused; nothing was demodulated.
    case blocked(reasons: [String])
    case unknownDecoder(String)
    case failed(String)

    public var messages: [DecodedMessage] {
        if case let .decoded(m) = self { return m }
        return []
    }
}

/// The only way to run a decoder: it checks the privacy policy first, every
/// time (N-12).
public struct DecoderRegistry: Sendable {
    public var policy: PrivacyPolicy
    public private(set) var decoders: [String: any SignalDecoder] = [:]

    public init(policy: PrivacyPolicy = .usDefault, decoders: [any SignalDecoder] = []) {
        self.policy = policy
        for d in decoders { register(d) }
    }

    public mutating func register(_ decoder: any SignalDecoder) {
        decoders[decoder.descriptor.id] = decoder
    }

    public var descriptors: [DecoderDescriptor] {
        decoders.values.map(\.descriptor).sorted { $0.id < $1.id }
    }

    public func run(_ id: String, on input: DecoderInput) -> DecodeOutcome {
        guard let decoder = decoders[id] else { return .unknownDecoder(id) }
        switch clear(decoder.descriptor, input) {
        case let .refused(outcome):
            return outcome
        case let .cleared(clearance):
            do {
                return .decoded(try decoder.decode(input, clearance: clearance))
            } catch {
                return .failed(String(describing: error))
            }
        }
    }

    enum Clearing {
        case cleared(DecodeClearance)
        case refused(DecodeOutcome)
    }

    /// The checks every run passes first: the privacy policy, then the
    /// sample rate.
    func clear(_ descriptor: DecoderDescriptor, _ input: DecoderInput) -> Clearing {
        let decision = policy.check(descriptor, lowerHz: input.lowerHz, upperHz: input.upperHz)
        guard case .allowed = decision else {
            if case let .blocked(reasons) = decision { return .refused(.blocked(reasons: reasons)) }
            return .refused(.blocked(reasons: []))
        }
        guard input.block.sampleRate >= descriptor.minimumSampleRate else {
            return .refused(.failed("\(descriptor.name) needs at least \(descriptor.minimumSampleRate) samples/s, got \(input.block.sampleRate)"))
        }
        return .cleared(DecodeClearance(decoderID: descriptor.id, lowerHz: input.lowerHz, upperHz: input.upperHz))
    }
}
