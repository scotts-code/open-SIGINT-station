// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTIdentify

/// One measured signal checked for one type by its waveform, in words.
public struct SignalCheck: Sendable, Equatable, Identifiable {
    public var id: String
    /// "ALE".
    public var name: String
    public var outcome: RecognitionOutcome

    public var isConfirmed: Bool {
        if case let .checked(result) = outcome { return result.verdict == .confirmed }
        return false
    }

    /// The name with the variant found: "MIL-STD-188-110A modem, 75 bit/s".
    public var fullName: String {
        guard case let .checked(result) = outcome, let variant = result.variant else { return name }
        return name + ", " + variant
    }

    /// One line: what came of it.
    public var headline: String {
        switch outcome {
        case .blocked: return "Not checked for \(name): the privacy rules do not allow it here."
        case let .failed(text): return "Could not be checked for \(name): \(text)."
        case let .checked(result):
            switch result.verdict {
            case .confirmed: return "Confirmed: \(fullName)."
            case .notFound: return "Not \(name): the signal is strong enough, but the fixed parts of \(name) are not in it."
            case let .cannotTell(reason): return "Can't tell if it is \(name): " + Self.words(reason, result) + "."
            }
        }
    }

    private static func words(_ reason: Recognition.Reason, _ result: Recognition) -> String {
        switch reason {
        case .tooShort:
            return String(format: "the box holds %.1f s, and at least %.1f s is needed", result.heardSeconds, result.neededSeconds)
        case .tooWeak:
            return String(format: "its SNR is %.0f dB in 2500 Hz, and about %.0f dB is needed to be sure", max(result.snrDB ?? -30, -30),
                          result.neededSNRDB)
        case .tooNarrow: return "the box is narrower than the signal would be"
        case .noiseUnknown: return "nothing was found, but the noise level is unknown, so it may be too weak"
        }
    }

    /// The figures behind the headline.
    public var details: [String] {
        guard case let .checked(result) = outcome, result.verdict == .confirmed else { return [] }
        var lines = result.findings
        if let dial = result.dialFrequencyHz {
            lines.append(String(format: "To listen: upper sideband (USB) on %.2f kHz.", dial / 1_000))
        }
        lines.append("Recognized by type only. No message or address was read.")
        return lines
    }

    /// Checks a cut-out for every type that fits one signal's measurements.
    static func run(_ candidates: [SignatureMatch], centerHz: Double, in extracted: ExtractedRegion, registry: DecoderRegistry) -> [SignalCheck] {
        let half = extracted.bandwidth / 2
        let block = IQBlock(samples: extracted.samples, sampleRate: extracted.sampleRate, centerFrequency: extracted.centerFrequency,
                            startIndex: 0)
        let signal = DecoderInput(block: block, lowerHz: extracted.centerFrequency - half, upperHz: extracted.centerFrequency + half)
        let input = RecognitionInput(signal: signal, centerHz: centerHz, noiseDensity: extracted.noise?.density)
        var checks: [SignalCheck] = []
        for candidate in candidates {
            guard let id = candidate.recognizer, registry.recognizers[id] != nil else { continue }
            checks.append(SignalCheck(id: id, name: candidate.name, outcome: registry.recognize(id, in: input)))
        }
        return checks
    }
}

#if canImport(Observation)
extension InspectorController {
    /// Most signals of one box that are checked, strongest first.
    static let maximumChecks = 8

    /// Checks the measured signals for the types that only their waveform
    /// tells from others. `isCurrent` says whether they are still the latest.
    func checkSignals(isCurrent: () -> Bool) async {
        guard let extracted = extract, let registry = station?.decoders.registry else { return }
        var work: [(id: Int, center: Double, candidates: [SignatureMatch])] = []
        for item in signalList {
            guard let id = item.signalID, let found = matches[id]?.identification, !found.unconfirmed.isEmpty,
                  let center = found.report.centerFrequency.value?.value else { continue }
            work.append((id, center, found.unconfirmed))
        }
        for item in work.prefix(Self.maximumChecks) {
            let checks = await Task.detached(priority: .userInitiated) {
                SignalCheck.run(item.candidates, centerHz: item.center, in: extracted, registry: registry)
            }.value
            guard isCurrent() else { return }
            matches[item.id]?.checks = checks
        }
    }
}
#endif
