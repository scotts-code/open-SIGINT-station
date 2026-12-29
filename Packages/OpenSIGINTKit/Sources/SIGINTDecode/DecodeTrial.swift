// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// What came of trying one decoder on one signal: the messages, and when
/// there are none, the figures that say why.
public struct DecodeTrial: Sendable, Equatable {
    /// The likeliest outcome, judged from the figures below.
    public enum Verdict: String, Sendable, Equatable {
        case decoded
        /// Less was captured than one whole transmission.
        case tooShort
        /// The band holds too little signal for this decoder.
        case tooWeak
        /// Enough signal, but not this protocol's sync pattern.
        case noSync
        /// The sync pattern is there, but the bits have too many errors.
        case tooManyErrors
    }

    public var decoderID: String
    public var messages: [DecodedMessage]
    /// Best match with the protocol's sync pattern (1 is perfect), and the
    /// least that noise or another signal rarely reaches.
    public var bestSync: Double
    public var clearSync: Double
    /// For the strongest message: received bits the error correction
    /// changed, of the bits received. An estimate of the channel's bit error
    /// rate, not a comparison with known data.
    public var correctedBits: Int?
    public var receivedBits: Int?
    /// Signal in the searched band over one transmission's length, dB in
    /// 2500 Hz; everything in the band counts.
    public var snrDB: Double?
    /// Weakest signal the decoder reads reliably, dB in 2500 Hz.
    public var neededSNRDB: Double
    /// Bit error rate that `snrDB` should give before error correction, with
    /// steady noise and nothing else wrong.
    public var expectedBitErrorRate: Double?
    public var heardSeconds: Double
    public var neededSeconds: Double

    public init(decoderID: String, messages: [DecodedMessage] = [], bestSync: Double = 0, clearSync: Double, correctedBits: Int? = nil,
                receivedBits: Int? = nil, snrDB: Double? = nil, neededSNRDB: Double, heardSeconds: Double, neededSeconds: Double) {
        self.decoderID = decoderID
        self.messages = messages
        self.bestSync = bestSync
        self.clearSync = clearSync
        self.correctedBits = correctedBits
        self.receivedBits = receivedBits
        self.snrDB = snrDB
        self.neededSNRDB = neededSNRDB
        self.heardSeconds = heardSeconds
        self.neededSeconds = neededSeconds
    }

    public var bitErrorRate: Double? {
        guard let correctedBits, let receivedBits, receivedBits > 0 else { return nil }
        return Double(correctedBits) / Double(receivedBits)
    }

    public var verdict: Verdict {
        if !messages.isEmpty { return .decoded }
        if heardSeconds < neededSeconds { return .tooShort }
        // A clear sync pattern settles the protocol, however weak it is.
        if bestSync >= clearSync { return .tooManyErrors }
        if (snrDB ?? -.infinity) < neededSNRDB { return .tooWeak }
        return .noSync
    }

    /// Bit error rate of orthogonal `tones`-FSK received without carrier
    /// phase, in white noise (Proakis, Digital Communications), from the
    /// SNR in 2500 Hz.
    static func expectedErrorRate(tones: Int, symbolSeconds: Double, snrDB: Double) -> Double {
        let energy = pow(10, snrDB / 10) * 2500 * symbolSeconds
        var symbolErrors = 0.0
        var choose = 1.0
        for k in 1 ..< tones {
            choose *= Double(tones - k) / Double(k)
            let term = choose / Double(k + 1) * exp(-Double(k) / Double(k + 1) * energy)
            symbolErrors += k % 2 == 1 ? term : -term
        }
        return symbolErrors * Double(tones) / 2 / Double(tones - 1)
    }

    /// Mean of the strongest run of `length` values.
    static func strongestMean(_ values: [Double], length: Int) -> Double? {
        guard !values.isEmpty, length > 0 else { return nil }
        let n = min(length, values.count)
        var sum = values[0 ..< n].reduce(0, +)
        var best = sum
        for i in n ..< max(n, values.count) {
            sum += values[i] - values[i - n]
            best = max(best, sum)
        }
        return best / Double(n)
    }

    /// Power summed over a band, in units of the noise per `noiseBandwidthHz`,
    /// as an SNR in 2500 Hz.
    static func snrDB(ratio: Double, noiseBandwidthHz: Double) -> Double {
        10 * log10(max(ratio, 1e-6)) - 10 * log10(2500 / noiseBandwidthHz)
    }
}

/// A decoder that can also say why it found nothing.
public protocol TrialDecoder: SignalDecoder {
    /// Bandwidth of one transmission, hertz.
    var nominalBandwidthHz: Double { get }
    /// Length of one transmission, seconds.
    var transmissionSeconds: Double { get }
    /// Called only by `DecoderRegistry`, after the privacy check.
    func attempt(_ input: DecoderInput, clearance: DecodeClearance) throws -> DecodeTrial
}

/// The result of asking the registry to try a decoder.
public enum TrialOutcome: Sendable, Equatable {
    case tried(DecodeTrial)
    /// The privacy policy refused; nothing was demodulated.
    case blocked(reasons: [String])
    case failed(String)
}

extension DecoderRegistry {
    /// Tries one decoder and reports how far it got. The privacy policy is
    /// checked first, as in `run`.
    public func attempt(_ id: String, on input: DecoderInput) -> TrialOutcome {
        guard let decoder = decoders[id] as? any TrialDecoder else { return .failed("no trial decoder \(id)") }
        switch clear(decoder.descriptor, input) {
        case let .refused(outcome):
            switch outcome {
            case let .blocked(reasons): return .blocked(reasons: reasons)
            case let .failed(text): return .failed(text)
            default: return .failed("the decoder could not run")
            }
        case let .cleared(clearance):
            do {
                return .tried(try decoder.attempt(input, clearance: clearance))
            } catch {
                return .failed(String(describing: error))
            }
        }
    }
}
