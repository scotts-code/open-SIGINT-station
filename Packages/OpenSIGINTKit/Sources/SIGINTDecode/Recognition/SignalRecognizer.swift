// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// A stretch of signal to check for one signal type.
public struct RecognitionInput: Sendable {
    /// The samples, and the band they really hold: beside it there is only
    /// what a filter left.
    public var signal: DecoderInput
    /// Middle of the signal as measured, hertz. The search reaches some way
    /// to either side of it.
    public var centerHz: Double
    /// Noise power per hertz, in the units of the samples (full scale is 1);
    /// nil when it was not measured.
    public var noiseDensity: Double?

    public init(signal: DecoderInput, centerHz: Double, noiseDensity: Double? = nil) {
        self.signal = signal
        self.centerHz = centerHz
        self.noiseDensity = noiseDensity
    }
}

/// What came of checking a signal for one type. It says which type the
/// signal is and how well it fits, never what is being sent.
public struct Recognition: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case confirmed
        /// Enough signal, and it is not this type.
        case notFound
        /// Nothing found, but a signal of this type could have been missed.
        case cannotTell(Reason)
    }

    public enum Reason: String, Sendable, Equatable {
        case tooShort
        case tooWeak
        /// The box, or the recording's filter, cut off part of the signal.
        case tooNarrow
        /// Without the noise level, a miss could be a weak signal.
        case noiseUnknown
    }

    public var recognizerID: String
    public var verdict: Verdict
    /// How well the best place fits (1 is perfect), and the least that counts.
    public var score: Double
    public var clearScore: Double
    /// Variant found, in the type's own terms ("600 bps, long interleave").
    public var variant: String?
    /// Dial frequency of an upper sideband receiver tuned to it, hertz.
    public var dialFrequencyHz: Double?
    /// Where in the input the recognized part lies, seconds.
    public var time: ClosedRange<Double>?
    /// Strongest level over the shortest length needed, dB in 2500 Hz.
    public var snrDB: Double?
    /// Weakest signal found reliably in steady noise, dB in 2500 Hz.
    public var neededSNRDB: Double
    public var heardSeconds: Double
    public var neededSeconds: Double
    /// What was found, one sentence each.
    public var findings: [String]

    public init(recognizerID: String, verdict: Verdict, score: Double = 0, clearScore: Double = 0, variant: String? = nil,
                dialFrequencyHz: Double? = nil, time: ClosedRange<Double>? = nil, snrDB: Double? = nil, neededSNRDB: Double = 0,
                heardSeconds: Double = 0, neededSeconds: Double = 0, findings: [String] = []) {
        self.recognizerID = recognizerID
        self.verdict = verdict
        self.score = score
        self.clearScore = clearScore
        self.variant = variant
        self.dialFrequencyHz = dialFrequencyHz
        self.time = time
        self.snrDB = snrDB
        self.neededSNRDB = neededSNRDB
        self.heardSeconds = heardSeconds
        self.neededSeconds = neededSeconds
        self.findings = findings
    }
}

/// Tells whether a signal is of one type from the parts of it that are the
/// same in every transmission: tones, timing, repeats, sync patterns. Unlike
/// a decoder it never reads the message.
public protocol SignalRecognizer: Sendable {
    /// `id` matches the signature's in the signature library.
    var descriptor: DecoderDescriptor { get }
    /// Width of the signal, hertz.
    var nominalBandwidthHz: Double { get }
    /// Called only by `DecoderRegistry`, after the privacy check.
    func recognize(_ input: RecognitionInput, clearance: DecodeClearance) throws -> Recognition
}

/// The result of asking the registry to check for a signal type.
public enum RecognitionOutcome: Sendable, Equatable {
    case checked(Recognition)
    /// The privacy policy refused; nothing was looked at.
    case blocked(reasons: [String])
    case failed(String)
}

extension DecoderRegistry {
    /// Checks a signal for one type. The privacy policy is checked first, as
    /// in `run`.
    public func recognize(_ id: String, in input: RecognitionInput) -> RecognitionOutcome {
        guard let recognizer = recognizers[id] else { return .failed("no recognizer \(id)") }
        switch clear(recognizer.descriptor, input.signal) {
        case let .refused(outcome):
            switch outcome {
            case let .blocked(reasons): return .blocked(reasons: reasons)
            case let .failed(text): return .failed(text)
            default: return .failed("the check could not run")
            }
        case let .cleared(clearance):
            do {
                return .checked(try recognizer.recognize(input, clearance: clearance))
            } catch {
                return .failed(String(describing: error))
            }
        }
    }
}

extension SignalRecognizer {
    /// Strongest level over `seconds` in complex baseband that is
    /// `bandwidthHz` wide, as an SNR in 2500 Hz.
    static func snrDB(_ iq: [Float], sampleRate: Double, seconds: Double, bandwidthHz: Double, noiseDensity: Double?) -> Double? {
        guard let noiseDensity, noiseDensity > 0, !iq.isEmpty else { return nil }
        var power: [Double] = []
        power.reserveCapacity(iq.count / 2)
        for i in 0 ..< iq.count / 2 { power.append(Double(iq[2 * i] * iq[2 * i] + iq[2 * i + 1] * iq[2 * i + 1])) }
        guard let mean = DecodeTrial.strongestMean(power, length: Int(seconds * sampleRate)) else { return nil }
        let signal = mean - noiseDensity * bandwidthHz
        return 10 * log10(max(signal / (2500 * noiseDensity), 1e-6))
    }

    /// Why nothing was found.
    func miss(_ input: RecognitionInput, snrDB: Double?, neededSNRDB: Double, neededSeconds: Double) -> Recognition.Verdict {
        let held = input.signal.upperHz - input.signal.lowerHz
        if input.signal.block.duration < neededSeconds { return .cannotTell(.tooShort) }
        if held < 0.8 * nominalBandwidthHz { return .cannotTell(.tooNarrow) }
        guard let snrDB else { return .cannotTell(.noiseUnknown) }
        return snrDB < neededSNRDB ? .cannotTell(.tooWeak) : .notFound
    }
}
