// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTMeasure
import SIGINTSources

/// The result of trying one decoder on one measured signal, in words.
public struct SignalTrial: Sendable, Equatable {
    public var decoderName: String
    public var outcome: TrialOutcome
    /// The protocol's bandwidth and the one measured, hertz.
    public var nominalWidthHz: Double?
    public var measuredWidth: MeasuredValue?
    /// Share of the capture's samples at full scale.
    public var clippedShare = 0.0

    public var succeeded: Bool {
        if case let .tried(trial) = outcome { return trial.verdict == .decoded }
        return false
    }

    /// One line: what came of it.
    public var headline: String {
        switch outcome {
        case .blocked: return "\(decoderName) is identified only here: the privacy rules do not allow decoding."
        case let .failed(text): return "\(decoderName) could not be tried: \(text)."
        case let .tried(trial):
            switch trial.verdict {
            case .decoded: return "Decoded as \(decoderName)."
            case .tooShort:
                return "Too short: " + String(format: "%.1f s was captured and one %@ transmission takes %.1f s.", trial.heardSeconds,
                                              decoderName, trial.neededSeconds)
            case .tooWeak: return "Too weak for the \(decoderName) decoder."
            case .noSync: return "Probably not \(decoderName): the signal is strong enough, but the sync pattern is missing."
            case .tooManyErrors: return "Looks like \(decoderName), but too many bits were wrong to read it."
            }
        }
    }

    /// The figures and causes behind the headline.
    public var details: [String] {
        switch outcome {
        case let .blocked(reasons): return reasons
        case .failed: return []
        case let .tried(trial): return details(trial)
        }
    }

    private func details(_ trial: DecodeTrial) -> [String] {
        var lines: [String] = []
        if let snr = trial.snrDB {
            // Under -30 dB the figure is only the noise's own scatter.
            let level = snr < -30 ? "under -30 dB" : String(format: "%.0f dB", snr)
            lines.append("SNR " + level + String(format: " in 2500 Hz; the decoder needs about %.0f dB.", trial.neededSNRDB))
        }
        if let rate = trial.bitErrorRate, let corrected = trial.correctedBits, let received = trial.receivedBits {
            var line = "Bit error rate about " + Self.percent(rate) + ", estimated from \(corrected) of \(received) bits the error correction changed"
            if let expected = trial.expectedBitErrorRate {
                line += "; noise alone should give about " + Self.percent(expected)
                lines.append(line + ".")
                if corrected >= 6, rate > 3 * expected {
                    lines.append("That is worse than the noise explains. Interference, fading or mistuning may be adding errors.")
                }
            } else {
                lines.append(line + ".")
            }
        }
        guard trial.verdict != .decoded else { return lines }
        if trial.verdict == .noSync { lines.append("Try the next match.") }
        if trial.verdict == .tooManyErrors, (trial.snrDB ?? -.infinity) >= trial.neededSNRDB {
            lines.append("The level is high enough, so interference, fading or drift is the likelier cause.")
        }
        if let nominal = nominalWidthHz, let width = measuredWidth {
            let slack = 2 * width.standardUncertainty
            if width.bound != .atMost, width.value - slack > 2 * nominal {
                lines.append("The signal is much wider than \(decoderName) (\(Self.hertz(width.value)) against \(Self.hertz(nominal))). "
                    + "Another signal may overlap it.")
            } else if width.value + slack < nominal / 2 {
                lines.append("The signal is much narrower than \(decoderName) (\(Self.hertz(width.value)) against \(Self.hertz(nominal))).")
            }
        }
        if clippedShare > 0.0001 { lines.append("The receiver was overloaded during this capture. Reduce the gain and try again.") }
        return lines
    }

    static func percent(_ value: Double) -> String {
        value > 0 && value < 0.001 ? "under 0.1%" : String(format: "%.1f%%", 100 * value)
    }

    static func hertz(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f Hz", value) : FrequencyFormatting.string(hertz: value)
    }

    /// Cuts the signal out of the raw capture around `samples` and tries the
    /// decoder on it. Only the protocol's own bandwidth is searched; a wider
    /// strip is kept around it to measure the noise. The capture is read a
    /// piece at a time, up to one transmission either side of the box, so
    /// a box over part of a transmission still works.
    static func run(registry: DecoderRegistry, decoderID: String, centerHz: Double, measuredWidth: MeasuredValue?, samples: Range<Int>,
                    buffered: Range<Int>, sampleRate: Double, read: (Range<Int>) -> RollingIQBuffer.Slice?) -> SignalTrial {
        let name = registry.decoders[decoderID]?.descriptor.name ?? decoderID
        var result = SignalTrial(decoderName: name, outcome: .failed("this decoder cannot be tried"), measuredWidth: measuredWidth)
        guard let decoder = registry.decoders[decoderID] as? any TrialDecoder else { return result }
        result.nominalWidthHz = decoder.nominalBandwidthHz
        let half = max(decoder.nominalBandwidthHz, 10)
        // Check before filtering anything; the registry checks again.
        if case let .blocked(reasons) = registry.policy.check(decoder.descriptor, lowerHz: centerHz - half, upperHz: centerHz + half) {
            result.outcome = .blocked(reasons: reasons)
            return result
        }
        let reach = Int((decoder.transmissionSeconds + 0.5) * sampleRate)
        let wanted = (samples.lowerBound - reach ..< samples.upperBound + reach).clamped(to: buffered)
        let strip = 0.78 * decoder.descriptor.minimumSampleRate
        let decimation = max(1, Int((sampleRate / (2.5 * strip)).rounded(.down)))
        var tap: NarrowbandTap?
        var tapCenter: Double?
        var clipped = 0, total = 0
        let chunk = 1 << 16
        var next = wanted.lowerBound
        while next < wanted.upperBound {
            let end = min(next + chunk, wanted.upperBound)
            defer { next = end }
            guard let slice = read(next ..< end), let captureCenter = slice.centerFrequency else { continue }
            for value in slice.samples where abs(value) >= 0.999 { clipped += 1 }
            total += slice.samples.count
            // A gap or a retune starts the strip again.
            if tapCenter != captureCenter || tap?.append(slice.samples, startIndex: slice.startIndex) != true {
                let fresh = NarrowbandTap(inputRate: slice.sampleRate, offsetHz: centerHz - captureCenter, bandwidthHz: strip,
                                          decimation: decimation, keepSeconds: Double(wanted.count) / sampleRate + 1)
                fresh.append(slice.samples, startIndex: slice.startIndex)
                tap = fresh
                tapCenter = captureCenter
            }
        }
        guard let tap, let held = tap.samples(tap.outputStart ..< tap.outputEnd) else {
            result.outcome = .failed("the raw signal is no longer in memory")
            return result
        }
        result.clippedShare = Double(clipped) / Double(max(total, 1))
        let block = IQBlock(samples: held.samples, sampleRate: tap.outputRate, centerFrequency: centerHz, startIndex: 0)
        result.outcome = registry.attempt(decoderID, on: DecoderInput(block: block, lowerHz: centerHz - half, upperHz: centerHz + half))
        return result
    }
}

#if canImport(Observation)
extension InspectorController {
    /// One decoder tried on one measured signal.
    struct TrialKey: Hashable {
        var signalID: Int
        var decoder: LiveDecoder
    }

    /// Tries a decoder on a measured signal. The listening frequency and
    /// filter are not touched.
    func tryDecoder(_ decoder: LiveDecoder, signalID: Int) async {
        let key = TrialKey(signalID: signalID, decoder: decoder)
        guard let station, let extracted = extract, let report = matches[signalID]?.identification.report, !tryingDecoders.contains(key)
        else { return }
        let registry = station.decoders.registry
        let name = registry.decoders[decoder.rawValue]?.descriptor.name ?? decoder.name
        let region = extracted.region
        guard let center = report.centerFrequency.value?.value else {
            trials[key] = SignalTrial(decoderName: name, outcome: .failed("the signal's frequency is not known"))
            return
        }
        guard station.coverage(of: region).state != .displayOnly, let buffered = station.capture.sampleRange(channel: region.channel) else {
            trials[key] = SignalTrial(decoderName: name, outcome: .failed("the raw signal is no longer in memory"))
            return
        }
        tryingDecoders.insert(key)
        let capture = station.capture
        let width = report.bandwidth?.occupied99.value
        let result = await Task.detached(priority: .userInitiated) {
            SignalTrial.run(registry: registry, decoderID: decoder.rawValue, centerHz: center, measuredWidth: width, samples: region.samples,
                            buffered: buffered, sampleRate: region.sampleRate) { capture.slice(channel: region.channel, range: $0) }
        }.value
        tryingDecoders.remove(key)
        // The region may have been measured again meanwhile.
        guard matches[signalID]?.identification.report == report else { return }
        trials[key] = result
    }
}
#endif
