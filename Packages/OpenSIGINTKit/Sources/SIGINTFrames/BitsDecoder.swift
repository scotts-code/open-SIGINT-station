// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTMeasure

/// Everything the bits workspace needs to turn a channel into frames.
public struct BitsSettings: Codable, Sendable, Equatable {
    public var slicer: SlicerSettings
    /// The line decoding chain, run on each burst's chips.
    public var steps: [LineStep]

    public init(slicer: SlicerSettings = .init(), steps: [LineStep] = []) {
        self.slicer = slicer
        self.steps = steps
    }
}

/// Slicing to bits as a decoder plug-in, so it only ever runs through
/// `DecoderRegistry` and its privacy policy (N-12): bits are content, and
/// are refused on blocked bands and when the RF frequency is unknown.
public struct BitsDecoder: SignalDecoder {
    public static let id = "bits"
    /// The mode tag the privacy policy sees. Not blocked by default; a user
    /// can block it in their policy file.
    public static let mode = "digital-bits"

    public var settings: BitsSettings

    public init(settings: BitsSettings) {
        self.settings = settings
    }

    public var descriptor: DecoderDescriptor {
        DecoderDescriptor(id: Self.id, name: "Bits workspace", modes: [Self.mode], minimumSampleRate: 1,
                          summary: "Slices OOK, ASK, 2-FSK and BPSK bursts into chips and runs a line decoding chain.")
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        let block = input.block
        let measurement = FrameDemodulator.measure(samples: block.samples, sampleRate: block.sampleRate, settings: settings.slicer)
        guard let chips = FrameDemodulator.chips(measurement: measurement, invert: settings.slicer.invert, sampleRate: block.sampleRate) else {
            return []
        }
        let center = block.centerFrequency ?? (input.lowerHz + input.upperHz) / 2
        return zip(measurement.search.bursts, chips).enumerated().map { index, pair in
            let (burst, burstChips) = pair
            let line = LineDecoder.run(settings.steps, on: burstChips)
            return DecodedMessage(
                decoderID: Self.id, timeOffset: Double(burst.start) / block.sampleRate, frequencyHz: center, snrDB: nil,
                text: line.bits.hexString,
                fields: [
                    "index": String(index), "start": String(burst.start), "end": String(burst.end),
                    "chips": String(burstChips.count), "bits": line.bits.bitString,
                    "codeErrors": String(line.codeErrors), "patternMissing": line.patternMissing ? "1" : "0",
                ]
            )
        }
    }

    /// Reads a decoded message back into a frame.
    public static func frame(from message: DecodedMessage) -> FrameMessage? {
        let f = message.fields
        guard let index = f["index"].flatMap(Int.init), let start = f["start"].flatMap(Int.init), let end = f["end"].flatMap(Int.init),
              let chips = f["chips"].flatMap(Int.init), let bits = f["bits"] else { return nil }
        return FrameMessage(index: index, start: start, end: end, chipCount: chips, bits: bits.map { $0 == "1" },
                            codeErrors: f["codeErrors"].flatMap(Int.init) ?? 0, patternMissing: f["patternMissing"] == "1")
    }
}

/// Bits, or why there are none.
public enum BitsOutcome: Sendable, Equatable {
    case decoded([FrameMessage])
    /// The privacy policy refused; nothing was sliced.
    case blocked(reasons: [String])
    case failed(String)

    public var messages: [FrameMessage] {
        if case let .decoded(m) = self { return m }
        return []
    }
}

/// The bits workspace's result for one channel.
public struct FrameAnalysis: Sendable {
    public var traces: SignalTraces
    /// Measured without reading content: always present.
    public var measurement: ChannelMeasurement
    public var bits: BitsOutcome
    /// Only when bits were decoded.
    public var structure: FrameStructure?
    public var crcMatches: [CRCMatch]
    public var centerFrequency: Double?
}

/// Runs the workspace on one channel: measure (always), then slice through
/// the registry (only where the privacy policy allows), then describe the
/// frames and look for a CRC.
public enum FrameAnalyzer {
    /// - Parameters:
    ///   - samples: the channel, interleaved IQ with the signal near 0 Hz.
    ///   - centerFrequency: RF at 0 Hz; nil when unknown, which blocks
    ///     slicing (the policy cannot be checked).
    ///   - bandwidth: the channel's width, hertz, for the policy check.
    ///   - crcStarts: extra data starts to try in the CRC search (for
    ///     example, right after a sync word).
    public static func analyze(samples: [Float], sampleRate: Double, centerFrequency: Double?, bandwidth: Double,
                               settings: BitsSettings, policy: PrivacyPolicy = .usDefault, crcStarts: [Int] = []) -> FrameAnalysis {
        let traces = SignalTraces(samples: samples, sampleRate: sampleRate)
        var measurement = FrameDemodulator.measure(traces: traces, samples: samples, settings: settings.slicer)
        if measurement.modulation == .psk, let offset = measurement.tones.first {
            // Show the phase with the carrier taken out.
            let shown = SignalTraces(samples: samples, sampleRate: sampleRate, removingOffsetHz: offset)
            measurement.tones = [offset]
            return finish(SignalTraces(amplitude: traces, phase: shown), measurement, samples, sampleRate, centerFrequency, bandwidth,
                          settings, policy, crcStarts)
        }
        return finish(traces, measurement, samples, sampleRate, centerFrequency, bandwidth, settings, policy, crcStarts)
    }

    private static func finish(_ traces: SignalTraces, _ measurement: ChannelMeasurement, _ samples: [Float], _ sampleRate: Double,
                               _ center: Double?, _ bandwidth: Double, _ settings: BitsSettings, _ policy: PrivacyPolicy,
                               _ crcStarts: [Int]) -> FrameAnalysis {
        var analysis = FrameAnalysis(traces: traces, measurement: measurement, bits: .decoded([]), structure: nil, crcMatches: [],
                                     centerFrequency: center)
        guard let center else {
            analysis.bits = .blocked(reasons: ["the RF frequency is unknown, so the blocklist cannot be checked"])
            return analysis
        }
        let registry = DecoderRegistry(policy: policy, decoders: [BitsDecoder(settings: settings)])
        let block = IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: center, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: center - bandwidth / 2, upperHz: center + bandwidth / 2)
        switch registry.run(BitsDecoder.id, on: input) {
        case .decoded(let messages):
            let frames = messages.compactMap(BitsDecoder.frame(from:))
            analysis.bits = .decoded(frames)
            analysis.structure = FrameStructure.analyze(frames, sampleRate: sampleRate)
            analysis.crcMatches = CRCSearch.search(frames.map(\.bits), extraStarts: crcStarts)
        case .blocked(let reasons):
            analysis.bits = .blocked(reasons: reasons)
        case .unknownDecoder(let id):
            analysis.bits = .failed("no decoder \(id)")
        case .failed(let reason):
            analysis.bits = .failed(reason)
        }
        return analysis
    }
}

extension SignalTraces {
    /// Amplitude and frequency from one set, phase from another (with a
    /// carrier offset removed).
    init(amplitude: SignalTraces, phase: SignalTraces) {
        self = amplitude
        self.phase = phase.phase
        offsetHz = phase.offsetHz
    }
}
