// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect

/// One decoded message in the Decoders window's log.
public struct DecodeLogEntry: Identifiable, Equatable, Sendable {
    public var id: Int
    /// When the transmission started (UTC).
    public var time: Date
    public var decoderID: String
    /// The band it came from ("FT8 14.074 MHz") or the recording's name.
    public var source: String
    public var frequencyHz: Double
    public var snrDB: Double?
    public var text: String
    public var fields: [String: String]
}

/// Sample index to UTC: `referenceTime` (seconds since 1970) at
/// `referenceIndex`, counting forward at `sampleRate`.
public struct DecoderTimeBase: Equatable, Sendable {
    public var referenceIndex: Int
    public var referenceTime: Double
    public var sampleRate: Double

    public init(referenceIndex: Int, referenceTime: Double, sampleRate: Double) {
        self.referenceIndex = referenceIndex
        self.referenceTime = referenceTime
        self.sampleRate = sampleRate
    }

    public func time(ofSample index: Int) -> Double {
        referenceTime + Double(index - referenceIndex) / sampleRate
    }
}

/// Cuts one band out of a stream of capture blocks, seamlessly: chunks
/// overlap by the filter's half length, the decimation phase is kept, and
/// the mixer phase is carried across chunks, so the narrowband signal is
/// the same as if the whole stream had been filtered at once. Keeps the
/// last `keepSeconds` of it.
final class NarrowbandTap {
    let inputRate: Double
    let offsetHz: Double
    let bandwidthHz: Double
    let decimation: Int
    let outputRate: Double
    /// Input samples either side of each chunk; covers the longest filter
    /// `dsp_channelize` builds (8191 taps).
    let pad: Int
    let keepSamples: Int
    /// Input index of narrowband sample 0.
    private(set) var origin: Int?

    /// Raw input not yet turned into output, from `inputStart`.
    private var input: [Float] = []
    private var inputStart = 0
    /// Next input index to produce output for.
    private var consumed = 0
    /// Narrowband samples (interleaved) from narrowband index `outputStart`.
    private(set) var output: [Float] = []
    private(set) var outputStart = 0

    /// Most input samples per filter call, to bound memory.
    static let chunkLimit = 1 << 20

    init(inputRate: Double, offsetHz: Double, bandwidthHz: Double, decimation: Int, keepSeconds: Double) {
        self.inputRate = inputRate
        self.offsetHz = offsetHz
        self.bandwidthHz = bandwidthHz
        self.decimation = max(1, decimation)
        outputRate = inputRate / Double(max(1, decimation))
        pad = Int((4_096.0 / Double(max(1, decimation))).rounded(.up)) * max(1, decimation)
        keepSamples = Int(keepSeconds * outputRate)
    }

    /// Narrowband index just past the newest output sample.
    var outputEnd: Int { outputStart + output.count / 2 }

    /// Input index of a narrowband index.
    func inputIndex(ofOutput n: Int) -> Int { (origin ?? 0) + n * decimation }

    /// Adds capture samples starting at `startIndex`. Returns false when
    /// they do not follow on (a gap or overlap), and the tap must be rebuilt.
    @discardableResult
    func append(_ samples: [Float], startIndex: Int) -> Bool {
        if origin == nil {
            // The first `pad` samples only prime the filter.
            origin = startIndex + pad
            inputStart = startIndex
            consumed = startIndex + pad
        }
        guard startIndex == inputStart + input.count / 2 else { return false }
        input += samples
        produce()
        return true
    }

    private func produce() {
        guard let origin else { return }
        let d = decimation
        while true {
            let available = inputStart + input.count / 2 - pad - consumed
            let steps = min(available, Self.chunkLimit) / d
            guard steps > 0 else { break }
            let produceEnd = consumed + steps * d
            let from = consumed - pad, to = produceEnd + pad
            let piece = Array(input[(2 * (from - inputStart)) ..< (2 * (to - inputStart))])
            guard let channel = Channel(from: piece, sampleRate: inputRate, offset: offsetHz, bandwidth: bandwidthHz, decimation: d)
            else { break }
            // Output k of the piece is input from + k d; keep those for
            // consumed ..< produceEnd.
            let skip = pad / d
            var kept = Array(channel.samples[(2 * skip) ..< (2 * (skip + steps))])
            // The filter's mixer starts at phase 0 on each piece: rotate by
            // the phase the stream had reached at `from`.
            let w = -2 * Double.pi * offsetHz / inputRate
            let phase = (w * Double(from - origin)).truncatingRemainder(dividingBy: 2 * Double.pi)
            let c = Float(cos(phase)), s = Float(sin(phase))
            for k in 0 ..< steps {
                let re = kept[2 * k], im = kept[2 * k + 1]
                kept[2 * k] = re * c - im * s
                kept[2 * k + 1] = re * s + im * c
            }
            output += kept
            consumed = produceEnd
            // Keep `pad` samples of history before the next chunk.
            let drop = (consumed - pad) - inputStart
            if drop > 0 {
                input.removeFirst(2 * drop)
                inputStart += drop
            }
        }
        let excess = output.count / 2 - keepSamples
        if excess > 0 {
            output.removeFirst(2 * excess)
            outputStart += excess
        }
    }

    /// Narrowband samples `range` (clamped to what is held), with the
    /// narrowband index of the first one.
    func samples(_ range: Range<Int>) -> (samples: [Float], start: Int)? {
        let lo = max(range.lowerBound, outputStart), hi = min(range.upperBound, outputEnd)
        guard hi > lo else { return nil }
        return (Array(output[(2 * (lo - outputStart)) ..< (2 * (hi - outputStart))]), lo)
    }
}

/// What the pipeline reports.
public enum DecoderPipelineEvent: Sendable {
    case decoded(jobID: String, [DecodeLogEntry])
    /// A window was decoded; `count` messages (for the job's status line).
    case window(jobID: String, end: Date, count: Int)
    case failed(jobID: String, String)
}

/// Runs a plan's jobs over a stream of capture blocks: every job has its
/// own narrowband tap; slotted jobs decode each UTC slot once it has been
/// heard, continuous ones decode overlapping windows and keep each packet
/// once. Not thread-safe: one caller at a time.
final class DecoderPipeline {
    let plan: DecoderPlan
    let registry: DecoderRegistry
    let centerHz: Double
    let sampleRate: Double
    private(set) var timeBase: DecoderTimeBase
    private var taps: [String: NarrowbandTap] = [:]
    /// Next slot start per slotted job (seconds since 1970).
    private var nextSlot: [String: Double] = [:]
    /// Continuous jobs: packets whose sync is before this time are done.
    private var acceptFrom: [String: Double] = [:]
    private var nextEntryID = 1
    /// Name used in place of the band label (a recording).
    let sourceName: String?

    init(plan: DecoderPlan, registry: DecoderRegistry, centerHz: Double, sampleRate: Double, timeBase: DecoderTimeBase,
         sourceName: String? = nil) {
        self.plan = plan
        self.registry = registry
        self.centerHz = centerHz
        self.sampleRate = sampleRate
        self.timeBase = timeBase
        self.sourceName = sourceName
        for job in plan.jobs {
            taps[job.id] = NarrowbandTap(inputRate: sampleRate, offsetHz: job.tapCenterHz - centerHz, bandwidthHz: job.tapBandwidthHz,
                                         decimation: job.decimation, keepSeconds: job.keepSeconds)
        }
    }

    /// Moves the time reference (for example after the sample clock has
    /// drifted from the wall clock).
    func retime(_ timeBase: DecoderTimeBase) { self.timeBase = timeBase }

    /// Feeds capture samples. Returns nil when they do not follow on from
    /// the last ones (the caller starts a new pipeline).
    func ingest(_ samples: [Float], startIndex: Int) -> [DecoderPipelineEvent]? {
        var events: [DecoderPipelineEvent] = []
        for job in plan.jobs {
            guard let tap = taps[job.id] else { continue }
            guard tap.append(samples, startIndex: startIndex) else { return nil }
            events += decodeReady(job, tap: tap, final: false)
        }
        return events
    }

    /// Decodes what is left (the end of a recording).
    func finish() -> [DecoderPipelineEvent] {
        plan.jobs.flatMap { job in taps[job.id].map { decodeReady(job, tap: $0, final: true) } ?? [] }
    }

    private func time(_ tap: NarrowbandTap, _ n: Int) -> Double { timeBase.time(ofSample: tap.inputIndex(ofOutput: n)) }

    private func output(_ tap: NarrowbandTap, at t: Double) -> Int {
        Int(((t - timeBase.time(ofSample: tap.inputIndex(ofOutput: 0))) * tap.outputRate).rounded())
    }

    private func decodeReady(_ job: DecodeJob, tap: NarrowbandTap, final: Bool) -> [DecoderPipelineEvent] {
        guard tap.outputEnd > tap.outputStart else { return [] }
        let newest = time(tap, tap.outputEnd)
        let oldest = time(tap, tap.outputStart)
        var events: [DecoderPipelineEvent] = []
        switch job.timing {
        case let .slotted(period, preroll, length):
            var slot = nextSlot[job.id] ?? ((oldest + preroll) / period).rounded(.up) * period
            // Started mid-slot: take this slot anyway if most of it is held.
            if nextSlot[job.id] == nil, slot - period - preroll >= oldest - 0.15 * length { slot -= period }
            while true {
                let start = slot - preroll, end = start + length
                let complete = newest >= end
                guard complete || final else { break }
                let heldStart = max(start, oldest), heldEnd = min(end, newest)
                if heldEnd - heldStart >= 0.85 * length {
                    events += run(job, tap: tap, from: start, to: end)
                }
                slot += period
                if !complete { break }
            }
            nextSlot[job.id] = slot
        case let .continuous(longest, preamble):
            let from = acceptFrom[job.id] ?? (oldest + preamble)
            guard final || newest - from >= longest + 1 else { break }
            let acceptUntil = final ? Double.infinity : newest - longest
            events += run(job, tap: tap, from: from - preamble - 0.05, to: newest) { t in t >= from && t < acceptUntil }
            acceptFrom[job.id] = final ? newest : newest - longest
        }
        return events
    }

    private func run(_ job: DecodeJob, tap: NarrowbandTap, from: Double, to: Double,
                     accept: (Double) -> Bool = { _ in true }) -> [DecoderPipelineEvent] {
        guard let (iq, start) = tap.samples(output(tap, at: from) ..< output(tap, at: to)) else { return [] }
        let startTime = time(tap, start)
        let block = IQBlock(samples: iq, sampleRate: tap.outputRate, centerFrequency: job.tapCenterHz, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: job.lowerHz, upperHz: job.upperHz, startTime: startTime)
        let endDate = Date(timeIntervalSince1970: to)
        switch registry.run(job.decoderID, on: input) {
        case let .decoded(messages):
            let entries: [DecodeLogEntry] = messages.compactMap { m in
                let t = startTime + m.timeOffset
                guard accept(t) else { return nil }
                defer { nextEntryID += 1 }
                return DecodeLogEntry(id: nextEntryID, time: Date(timeIntervalSince1970: t), decoderID: m.decoderID,
                                      source: sourceName ?? job.label, frequencyHz: m.frequencyHz, snrDB: m.snrDB,
                                      text: m.text, fields: m.fields)
            }
            var out: [DecoderPipelineEvent] = [.window(jobID: job.id, end: endDate, count: entries.count)]
            if !entries.isEmpty { out.append(.decoded(jobID: job.id, entries)) }
            return out
        case let .blocked(reasons):
            return [.failed(jobID: job.id, "blocked by the privacy policy: " + reasons.joined(separator: "; "))]
        case let .unknownDecoder(id):
            return [.failed(jobID: job.id, "no decoder \(id)")]
        case let .failed(text):
            return [.failed(jobID: job.id, text)]
        }
    }
}
