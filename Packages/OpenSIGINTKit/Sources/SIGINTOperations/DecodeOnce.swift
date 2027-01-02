// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTMesh
import SIGINTSources
import SIGINTStation

/// Decoding one box, or a whole recording.
package enum DecodeOnce {
    /// Runs one decoder on a box cut from any raw signal (the raw IQ buffer,
    /// or the samples an inspector holds), and says how it went. For
    /// Meshtastic the box's center is taken as the channel frequency.
    package static func decodeBox(registry: DecoderRegistry, decoderID: String, samples: [Float], sampleRate: Double, captureCenter: Double,
                                  lowerHz: Double, upperHz: Double, startTime: Double?) -> (outcome: DecodeOutcome, text: String) {
        guard let descriptor = registry.decoders[decoderID]?.descriptor else {
            return (.unknownDecoder(decoderID), resultText(.unknownDecoder(decoderID), decoderID: decoderID, name: decoderID))
        }
        let name = descriptor.name
        func failed(_ text: String) -> (DecodeOutcome, String) { (.failed(text), text) }
        var lo = lowerHz, hi = upperHz
        var decimation: Int?
        if let preset = MeshtasticPreset.allCases.first(where: { DecoderPlan.meshID($0) == decoderID }) {
            let center = (lo + hi) / 2
            lo = center - preset.bandwidthHz / 2
            hi = center + preset.bandwidthHz / 2
            decimation = DecoderPlan.meshDecimation(sampleRate: sampleRate, bandwidthHz: preset.bandwidthHz)
            if decimation == nil {
                return failed("\(name) could not look: it needs a sample rate that is a whole multiple of \(FrequencyLabel.khz(preset.bandwidthHz)), "
                    + "at least twice it, and this signal has \(FrequencyLabel.khz(sampleRate)).")
            }
        }
        if decoderID == CWDecoder.id, hi - lo < 400 {
            // A tight box around one signal leaves no noise to compare it with.
            let center = (lo + hi) / 2
            (lo, hi) = (center - 200, center + 200)
        }
        if decoderID == ADSBDecoder.id, lo < ADSBDecoder.band.upperBound, hi > ADSBDecoder.band.lowerBound {
            // One channel, wider than most boxes: the box only says when.
            lo = ADSBDecoder.band.lowerBound
            hi = ADSBDecoder.band.upperBound
            decimation = max(1, Int(sampleRate / 2.9e6))
        }
        if decoderID == RadiosondeDecoder.id, hi - lo < DecoderFrequencies.sondeLeastHz {
            // Room for all of the signal, and for a box drawn on one side of it.
            let center = (lo + hi) / 2, half = DecoderFrequencies.sondeLeastHz / 2
            (lo, hi) = (center - half, center + half)
        }
        if decoderID == RTTYDecoder.id, hi - lo < 3_000 {
            // Room for noise beside the tones, and for a box drawn on one side of them.
            (lo, hi) = (lo - 150, hi + 150)
        }
        var samples = samples, cut = ""
        if decoderID == FSKDecoder.id {
            guard hi - lo <= Self.fskBoxHz else {
                return failed("FSK can search \(FrequencyLabel.khz(Self.fskBoxHz)) at most, and this box is wider. Draw a narrower one around the two tones.")
            }
            // Room for noise beside the tones.
            let room = max(200, 0.15 * (hi - lo))
            (lo, hi) = (lo - room, hi + room)
            // A long box of a wide band holds more than can be searched in reasonable time.
            let most = Int(Self.fskBoxSamples / (2.5 * (hi - lo)) * sampleRate)
            if samples.count / 2 > most {
                samples = Array(samples[..<(2 * most)])
                cut = " Only the first \(Int(Double(most) / sampleRate)) s of the box were searched."
            }
        }
        if decoderID == PSK31Decoder.id || decoderID == MFSK16Decoder.id, hi - lo < 3_000 {
            // Room for noise beside the signal, and for a box drawn a little off it.
            (lo, hi) = (lo - 100, hi + 100)
        }
        if decoderID == APRSDecoder.id, hi - lo < DecoderFrequencies.aprsChannelHz {
            // The whole channel, whatever the box shows of it.
            let center = (lo + hi) / 2, half = DecoderFrequencies.aprsChannelHz / 2
            (lo, hi) = (center - half, center + half)
        }
        if decoderID == SSTVDecoder.id {
            if hi - lo < 3_600 {
                // Sideband, with the sync pulses that show only faintly.
                (lo, hi) = (lo - 600, hi + 600)
            } else if hi - lo < 11_500 {
                // Wide enough for FM; both ways are tried.
                let center = (lo + hi) / 2
                (lo, hi) = (center - 5_750, center + 5_750)
            }
        }
        if decoderID == SELCALDecoder.id {
            let band = DecoderFrequencies.selcalBand(lo ... hi)
            (lo, hi) = (band.lowerBound, band.upperBound)
        }
        if decoderID == FT4Decoder.id, hi - lo < 3_000 {
            // Room for noise beside the tones, and for a box drawn a little off them.
            (lo, hi) = (lo - 50, hi + 50)
        }
        if sampleRate < descriptor.minimumSampleRate {
            return failed("\(name) could not look: it needs a sample rate of at least \(FrequencyLabel.khz(descriptor.minimumSampleRate)), "
                + "and this signal has \(FrequencyLabel.khz(sampleRate)).")
        }
        let outcome = decodeBand(registry: registry, decoderID: decoderID, samples: samples, sampleRate: sampleRate,
                                 captureCenter: captureCenter, lowerHz: lo, upperHz: hi, decimation: decimation, startTime: startTime)
        // Only looked at when it matters, and only where decoding is allowed.
        var hears = false
        if case .decoded([]) = outcome, decoderID == DStarDecoder.id {
            let block = IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: captureCenter, startIndex: 0)
            hears = DStarDecoder.hearsSignal(DecoderInput(block: block, lowerHz: lo, upperHz: hi, startTime: nil))
        }
        if case .decoded([]) = outcome, decoderID == RTTYDecoder.id,
           let channel = Channel(from: samples, sampleRate: sampleRate, offset: (lo + hi) / 2 - captureCenter, bandwidth: hi - lo,
                                 decimation: max(1, Int(sampleRate / max(2.5 * (hi - lo), 1_000)))),
           let shift = RTTYDecoder.twoToneShift(DecoderInput(
               block: IQBlock(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: (lo + hi) / 2, startIndex: 0),
               lowerHz: lo, upperHz: hi)) {
            return (outcome, "There is a two-tone (FSK) signal in this box, its tones about \(Int((shift / 10).rounded()) * 10) Hz apart, but no RTTY text "
                + "was found in it. It may be encrypted, or send another code. Decode the box with FSK to see its speed and bits.")
        }
        return (outcome, resultText(outcome, decoderID: decoderID, name: name, hearsSignal: hears) + cut)
    }

    /// The widest box searched for two-tone signals, and the most samples of one (at 2.5 a hertz).
    private static let fskBoxHz = 100_000.0, fskBoxSamples = 3e6

    /// One or two sentences on how a one-off decode of a box went, for
    /// wherever it was asked for.
    package static func resultText(_ outcome: DecodeOutcome, decoderID: String, name: String, hearsSignal: Bool = false) -> String {
        switch outcome {
        case let .decoded(messages) where !messages.isEmpty && decoderID == SSTVDecoder.id:
            return "SSTV: found \(messages.count) \(messages.count == 1 ? "picture" : "pictures") in this box."
        case let .decoded(messages) where !messages.isEmpty && decoderID == FSKDecoder.id:
            let count = messages.filter { $0.fields["kind"] == "summary" }.count
            return "FSK: found \(count) two-tone \(count == 1 ? "signal" : "signals") in this box."
        case let .decoded(messages) where !messages.isEmpty:
            return "\(name): read \(messages.count) \(messages.count == 1 ? "message" : "messages") in this box."
        case .decoded where hearsSignal:
            return "There is a \(name) signal in this box, but nothing in it could be read. It is too weak, or the box leaves out its start."
        case .decoded:
            var text = "No \(name) found in this box."
            switch decoderID {
            case "ft8": text += " The box must take in a whole 15-second transmission."
            case FT4Decoder.id: text += " The box must take in a whole transmission, about 5 seconds long."
            case CWDecoder.id: text += " The box must take in at least 3 characters, with evenly sent dots and dashes."
            case RTTYDecoder.id:
                text += " The box must take in both tones and at least 5 characters. If RTTY Settings are not on Automatic, they must match the signal."
            case FSKDecoder.id: text += " The box must take in both tones and at least 60 bits: about 2 seconds at 50 baud."
            case PSK31Decoder.id: text += " The box must take in at least 5 characters, about 2 seconds of typing."
            case MFSK16Decoder.id: text += " The box must take in all 16 tones (about 250 Hz) and at least 5 seconds."
            case APRSDecoder.id: text += " The box must take in a whole packet, about 1 second, and be centered on the channel."
            case SSTVDecoder.id: text += " The box must take in the start of a picture, or at least 10 seconds of one."
            case SELCALDecoder.id: text += " The box must take in the carrier and both pairs of tones above it, about 3 seconds."
            case ALEDecoder.id: text += " The box must take in a whole burst, with the signal in the middle of its width."
            case "wspr": text += " The box must take in a whole transmission of nearly 2 minutes."
            case ADSBDecoder.id: text += " The signals may be too weak, or the sample rate too low: 5 MS/s or more reads best."
            case P25Decoder.id: text += " The box must take in at least half a second. Phase 1 can be read, not Phase 2 or another digital mode."
            case FusionDecoder.id: text += " The box must take in at least 1 second of the signal."
            case RadiosondeDecoder.id:
                text += " The box must take in at least 1 second of the signal. The Vaisala RS41 and GRAW DFM kinds can be read, which the US weather service uses."
            default: text += " The signal may be another kind, or too weak."
            }
            return text
        case let .blocked(reasons):
            return "\(name) is not allowed here: " + reasons.joined(separator: "; ") + "."
        case let .unknownDecoder(id):
            return "No decoder \(id)."
        case let .failed(text):
            return "\(name) failed: \(text)"
        }
    }

    /// Cuts a band out of wideband IQ and runs a decoder on it.
    private static func decodeBand(registry: DecoderRegistry, decoderID: String, samples: [Float], sampleRate: Double,
                                   captureCenter: Double, lowerHz: Double, upperHz: Double, decimation: Int?,
                                   startTime: Double?) -> DecodeOutcome {
        guard let descriptor = registry.decoders[decoderID]?.descriptor else { return .unknownDecoder(decoderID) }
        // Check before demodulating anything; the registry checks again.
        if case let .blocked(reasons) = registry.policy.check(descriptor, lowerHz: lowerHz, upperHz: upperHz) {
            return .blocked(reasons: reasons)
        }
        let bandwidth = decoderID == ADSBDecoder.id ? DecoderFrequencies.adsbFilterHz : max(upperHz - lowerHz, 1)
        let center = (lowerHz + upperHz) / 2
        let d = decimation ?? max(1, Int((sampleRate / max(2.5 * bandwidth, 1.25 * descriptor.minimumSampleRate)).rounded(.down)))
        guard let channel = Channel(from: samples, sampleRate: sampleRate, offset: center - captureCenter, bandwidth: bandwidth,
                                    decimation: d) else { return .failed("nothing to decode") }
        let block = IQBlock(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: center, startIndex: 0)
        return registry.run(decoderID, on: DecoderInput(block: block, lowerHz: lowerHz, upperHz: upperHz, startTime: startTime))
    }

    package static func decodeRecording(url: URL, settings: DecoderSettings, registry: DecoderRegistry,
                                        progress: @escaping @Sendable (Double) -> Void)
        -> Result<([DecoderPipelineEvent], DecoderPlan), Error> {
        do {
            let recording = try SigMFRecording(url: url)
            guard let fc = recording.centerFrequency else {
                return .failure(SigMFError.missingField("core:frequency"))
            }
            let reader = try SigMFSampleReader(recording: recording)
            let plan = DecoderPlan.make(settings: settings, centerHz: fc, sampleRate: recording.sampleRate,
                                        mostJobs: .max, registry: registry)
            let t0 = recording.metadata.startDate?.timeIntervalSince1970 ?? 0
            let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: fc, sampleRate: recording.sampleRate,
                                           timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: t0, sampleRate: recording.sampleRate),
                                           sourceName: recording.name)
            let end = recording.metadata.captureStarts.dropFirst().first { $0 > 0 } ?? recording.sampleCount
            var events: [DecoderPipelineEvent] = []
            if recording.sampleRate <= 1.25 * fskBoxHz {
                let half = 0.4 * recording.sampleRate
                // The sides of a saved box are empty.
                let band = SavedBand.limits(of: recording.metadata) ?? fc - half ... fc + half
                let count = min(end, Int(fskBoxSamples))
                let samples = try SampleConverter.complexFloats(from: reader.readRaw(at: 0, count: count), datatype: recording.datatype)
                if case let .decoded(found) = registry.run(FSKDecoder.id, on: DecoderInput(
                    block: IQBlock(samples: samples, sampleRate: recording.sampleRate, centerFrequency: fc, startIndex: 0),
                    lowerHz: max(band.lowerBound, fc - half), upperHz: min(band.upperBound, fc + half), startTime: t0)), !found.isEmpty {
                    events.append(.decoded(jobID: "fsk", found.enumerated().map { i, m in
                        // Numbers the pipeline does not use.
                        DecodeLogEntry(id: -1 - i, time: Date(timeIntervalSince1970: t0 + m.timeOffset), decoderID: m.decoderID, source: recording.name,
                                       frequencyHz: m.frequencyHz, snrDB: m.snrDB, text: m.text, fields: m.fields)
                    }))
                }
            }
            guard !plan.jobs.isEmpty else { return .success((events, plan)) }
            var index = 0
            let chunk = DecoderPlan.pieceLength(sampleRate: recording.sampleRate, atMost: 1 << 20)
            while index < end {
                let count = min(chunk, end - index)
                let data = try reader.readRaw(at: index, count: count)
                let samples = try SampleConverter.complexFloats(from: data, datatype: recording.datatype)
                events += pipeline.ingest(samples, startIndex: index) ?? []
                index += count
                progress(Double(index) / Double(end))
            }
            events += pipeline.finish()
            return .success((events, plan))
        } catch {
            return .failure(error)
        }
    }

    /// What a whole recording is searched for: everything that has a frequency
    /// of its own, wherever the live decoders look.
    static func recordingSettings(_ settings: DecoderSettings) -> DecoderSettings {
        var all = settings
        all.places = [:]
        all.ft8Live = true
        all.ft4Live = true
        all.wsprLive = true
        all.meshLive = true
        all.adsbLive = true
        all.aprsLive = true
        all.sstvLive = true
        all.sondeLive = true
        all.selcalLive = true
        return all
    }
}
