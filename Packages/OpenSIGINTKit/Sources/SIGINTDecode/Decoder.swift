// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
    /// The only bands this decoder may run in, hertz; nil for any band the
    /// blocklist leaves open. The privacy policy enforces it.
    public var allowedBands: [ClosedRange<Double>]?
    /// What `allowedBands` are, for the refusal ("the amateur bands").
    public var allowedBandsName: String?

    public init(id: String, name: String, modes: [String], minimumSampleRate: Double, summary: String,
                allowedBands: [ClosedRange<Double>]? = nil, allowedBandsName: String? = nil) {
        self.id = id
        self.name = name
        self.modes = modes
        self.minimumSampleRate = minimumSampleRate
        self.summary = summary
        self.allowedBands = allowedBands
        self.allowedBandsName = allowedBandsName
    }
}

/// US amateur bands from 160 m to 23 cm (47 CFR 97.301), without the
/// narrow 60 m channels, for decoders limited to them.
public enum AmateurBands {
    public static let unitedStates: [ClosedRange<Double>] = [
        1.8e6 ... 2.0e6, 3.5e6 ... 4.0e6, 7.0e6 ... 7.3e6, 10.1e6 ... 10.15e6, 14.0e6 ... 14.35e6, 18.068e6 ... 18.168e6,
        21.0e6 ... 21.45e6, 24.89e6 ... 24.99e6, 28.0e6 ... 29.7e6, 50e6 ... 54e6, 144e6 ... 148e6, 222e6 ... 225e6,
        420e6 ... 450e6, 902e6 ... 928e6, 1_240e6 ... 1_300e6,
    ]
}

/// VHF bands the Military Auxiliary Radio System (MARS) and the Civil Air
/// Patrol (CAP) work in, from NTIA's federal spectrum use summary (2010).
/// MARS at 49.6-50 MHz is left out: the blocklist covers cordless phones there.
public enum MARSAndCAPBands {
    public static let unitedStates: [ClosedRange<Double>] = [138e6 ... 144e6, 148e6 ... 149.9e6]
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
    /// Seconds at the start that an earlier call already decoded, sent again
    /// for decoders that add up repeats. What they hold need not be reported.
    public var alreadyRead: Double
    /// Where a live decoder keeps what it needs from one window to the next
    /// (a picture that takes minutes). nil for a one-off decode.
    public var memory: DecoderMemory?

    public init(block: IQBlock, lowerHz: Double, upperHz: Double, startTime: Double? = nil, alreadyRead: Double = 0,
                memory: DecoderMemory? = nil) {
        self.block = block
        self.lowerHz = lowerHz
        self.upperHz = upperHz
        self.startTime = startTime
        self.alreadyRead = alreadyRead
        self.memory = memory
    }

    /// The whole block's band, when its center frequency is known.
    public init?(block: IQBlock, startTime: Double? = nil) {
        guard let fc = block.centerFrequency else { return nil }
        self.init(block: block, lowerHz: fc - block.sampleRate / 2, upperHz: fc + block.sampleRate / 2, startTime: startTime)
    }
}

/// Storage that belongs to one live job, for a decoder that builds something
/// up over many windows. The job's windows run one after another, so it is
/// never used from two places at once.
public final class DecoderMemory: @unchecked Sendable {
    public var state: AnyObject?
    /// Nothing follows this window: what is under way ends with it.
    public var isLast = false

    public init() {}
}

/// A picture a decoder received, or the part of it received so far.
public struct DecodedPicture: Sendable, Codable, Equatable {
    public var width: Int
    public var height: Int
    /// Red, green and blue bytes, row by row from the top. Rows not received are black.
    public var rgb: Data
    /// Rows received so far, from the top.
    public var rows: Int
    /// No more of it will come: it ended, or the signal was lost.
    public var isFinished: Bool

    public init(width: Int, height: Int, rgb: Data, rows: Int, isFinished: Bool) {
        self.width = width
        self.height = height
        self.rgb = rgb
        self.rows = rows
        self.isFinished = isFinished
    }
}

/// One decoded message, in the schema every decoder shares.
public struct DecodedMessage: Sendable, Codable, Equatable {
    public var decoderID: String
    /// Start of the transmission, seconds from the start of the input.
    public var timeOffset: Double
    /// RF frequency of the transmission's lowest tone or carrier, hertz;
    /// for radioteletype the mark tone, as amateurs give it.
    public var frequencyHz: Double
    /// Decoder's own SNR estimate, dB, in the bandwidth the mode uses for
    /// reports (2500 Hz for FT8 and WSPR).
    public var snrDB: Double?
    /// The message as the mode shows it ("CQ K1ABC FN42").
    public var text: String
    /// Mode-specific fields ("i3": "1", "grid": "FN42").
    public var fields: [String: String]
    /// The field with the app's own words for a code that was sent, exactly as
    /// they stand in `text`. Lists show them in another style (`DecodedText`),
    /// so that they are not taken for part of the message.
    public static let explanationField = "explanation"
    /// The picture, for modes that send one.
    public var picture: DecodedPicture?
    /// How the transmission is protected. nil: this decoder does not check.
    public var encryption: EncryptionDetails?

    public init(decoderID: String, timeOffset: Double, frequencyHz: Double, snrDB: Double?, text: String, fields: [String: String] = [:],
                picture: DecodedPicture? = nil, encryption: EncryptionDetails? = nil) {
        self.decoderID = decoderID
        self.timeOffset = timeOffset
        self.frequencyHz = frequencyHz
        self.snrDB = snrDB
        self.text = text
        self.fields = fields
        self.picture = picture
        self.encryption = encryption
    }
}

/// What a transmission says about its own encryption. The app shows it and
/// never decrypts.
public struct EncryptionDetails: Sendable, Codable, Equatable {
    public enum State: String, Sendable, Codable {
        case clear, encrypted
        /// The marker could not be read.
        case unknown
    }

    public var state: State
    /// Cipher and key numbers as sent.
    public var cipherNumber: Int?
    /// Only where the number's meaning is certain.
    public var cipherName: String?
    public var keyNumber: Int?
    /// The starting value (initialization vector) as sent, first bit first.
    public var startingValue: Data?

    public init(state: State, cipherNumber: Int? = nil, cipherName: String? = nil, keyNumber: Int? = nil, startingValue: Data? = nil) {
        self.state = state
        self.cipherNumber = cipherNumber
        self.cipherName = cipherName
        self.keyNumber = keyNumber
        self.startingValue = startingValue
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
    /// Checks for a signal type that never read the message (see
    /// `SignalRecognizer`).
    public private(set) var recognizers: [String: any SignalRecognizer] = [:]

    public init(policy: PrivacyPolicy = .usDefault, decoders: [any SignalDecoder] = [], recognizers: [any SignalRecognizer] = []) {
        self.policy = policy
        for d in decoders { register(d) }
        for r in recognizers { register(r) }
    }

    public mutating func register(_ recognizer: any SignalRecognizer) {
        recognizers[recognizer.descriptor.id] = recognizer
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
