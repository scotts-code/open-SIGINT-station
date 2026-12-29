// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// A rendered scene held in memory.
public struct RenderedScene: Sendable {
    /// Interleaved complex samples (I0, Q0, I1, Q1, ...), full scale 1.0.
    public var samples: [Float]
    public var truth: GroundTruth
    /// I or Q values that the receiver model clipped (0 without one).
    public var clippedValueCount: Int = 0

    /// The samples as an `IQBlock`, as a signal source would deliver them.
    public var block: IQBlock {
        IQBlock(samples: samples, sampleRate: truth.sampleRate, centerFrequency: truth.centerFrequencyHz, startIndex: 0)
    }
}

/// Options for writing a scene to SigMF.
public struct SynthWriteOptions: Sendable {
    /// Add one annotation per pulse and per packet, as well as one per
    /// emitter. Long, dense scenes can produce many annotations.
    public var perPulseAnnotations: Bool
    /// Samples rendered and written at a time.
    public var blockSize: Int
    /// `core:datetime` of the capture. Fixed by default so that the same
    /// scene always writes byte-identical files.
    public var startDate: Date

    public init(perPulseAnnotations: Bool = true, blockSize: Int = 65_536, startDate: Date = Date(timeIntervalSince1970: 1_767_225_600)) {
        self.perPulseAnnotations = perPulseAnnotations
        self.blockSize = blockSize
        self.startDate = startDate
    }
}

/// Renders synthetic scenes to samples, with ground truth.
///
/// Rendering is deterministic and independent of block size: each emitter
/// computes its samples from the absolute sample index, and the noise comes
/// from one seeded stream consumed in sample order.
public enum SynthRenderer {
    /// The `core:recorder` written into synthetic recordings. The privacy
    /// check accepts committed recordings only from known synthetic recorders.
    public static let recorder = "open-SIGINT-station SIGINTSynthesis"

    /// Plans a scene without rendering samples: validates it and works out
    /// the exact ground truth.
    public static func truth(for scene: SynthScene) throws -> GroundTruth {
        try SceneStream(scene: scene).truth
    }

    /// Renders a whole scene into memory.
    public static func render(_ scene: SynthScene) throws -> RenderedScene {
        var stream = try SceneStream(scene: scene)
        var samples: [Float] = []
        samples.reserveCapacity(2 * scene.sampleCount)
        while let block = stream.next(maxSamples: 65_536) {
            samples.append(contentsOf: block)
        }
        return RenderedScene(samples: samples, truth: stream.truth, clippedValueCount: stream.clippedValueCount)
    }

    /// Writes a scene as a SigMF recording (`cf32_le`) at `baseURL` (without
    /// extension) and returns its ground truth. The recording's metadata holds
    /// the scene itself (`oss:scene`), so it can be regenerated, and the
    /// truth as annotations (see `SynthAnnotations`).
    @discardableResult
    public static func write(_ scene: SynthScene, to baseURL: URL, options: SynthWriteOptions = .init()) throws -> GroundTruth {
        var stream = try SceneStream(scene: scene)
        var global: [String: JSONValue] = [
            "core:license": "https://creativecommons.org/publicdomain/zero/1.0/",
            "oss:synthetic": true,
            "oss:seed": .int(Int64(bitPattern: scene.seed)),
            "oss:scene": try JSONValue(encoding: scene),
        ]
        if let noise = scene.noisePowerDBFS { global["oss:noise_power_dbfs"] = .double(noise) }
        if let receiver = scene.receiver { global["oss:receiver_model"] = try JSONValue(encoding: receiver) }
        SigMFMetadata.declareExtension(in: &global, name: SigMFMetadata.projectNamespace, version: SigMFMetadata.projectNamespaceVersion)
        let writer = try SigMFWriter(
            baseURL: baseURL,
            sampleRate: scene.sampleRate,
            centerFrequency: scene.centerFrequencyHz,
            startDate: options.startDate,
            description: scene.description ?? "Synthetic scene: " + scene.emitters.map(\.id).joined(separator: ", "),
            hardware: "none (synthetic)",
            recorder: recorder,
            extraGlobal: global
        )
        while let block = stream.next(maxSamples: max(1, options.blockSize)) {
            try writer.append(block)
        }
        for annotation in SynthAnnotations.annotations(for: stream.truth, perPulse: options.perPulseAnnotations) {
            writer.annotate(sampleStart: annotation.sampleStart, sampleCount: annotation.sampleCount, fields: annotation.fields)
        }
        try writer.finish()
        return stream.truth
    }
}

/// Renders a scene block by block.
public struct SceneStream: Sendable {
    public let truth: GroundTruth
    private let sampleRate: Double
    private let sampleCount: Int
    private let noiseSigma: Double?
    private let renderers: [any EmitterRenderer]
    private var noise: SeededRandom
    private let receiver: ReceiverModel?
    private var position = 0
    /// I or Q values clipped by the receiver model so far.
    public private(set) var clippedValueCount = 0

    public init(scene: SynthScene) throws {
        guard scene.sampleRate > 0, scene.sampleRate.isFinite else { throw SynthError.invalidScene("sample rate must be positive") }
        guard scene.duration > 0, scene.duration.isFinite else { throw SynthError.invalidScene("duration must be positive") }
        guard scene.sampleCount <= 1 << 31 else { throw SynthError.invalidScene("scene is too long: at most 2^31 samples") }
        try scene.receiver?.validate(sampleRate: scene.sampleRate)
        var seen = Set<String>()
        for emitter in scene.emitters {
            guard !emitter.id.isEmpty else { throw SynthError.invalidScene("every emitter needs an id") }
            guard seen.insert(emitter.id).inserted else { throw SynthError.duplicateEmitterID(emitter.id) }
        }
        let context = SceneContext(scene: scene)
        var planned: [PlannedEmitter] = []
        for emitter in scene.emitters {
            var random = SeededRandom(seed: scene.seed, stream: stableHash(emitter.id))
            planned.append(try emitter.planner.plan(in: context, random: &random))
        }
        truth = GroundTruth(
            sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz, duration: scene.duration,
            sampleCount: scene.sampleCount, noisePowerDBFS: scene.noisePowerDBFS, emitters: planned.map(\.truth),
            receiver: scene.receiver, quantizationNoiseDBFS: scene.receiver?.quantizationNoiseDBFS
        )
        receiver = scene.receiver
        renderers = planned.map(\.renderer)
        sampleRate = scene.sampleRate
        sampleCount = scene.sampleCount
        // Complex noise of total power P has variance P / 2 in each of I and Q.
        noiseSigma = context.noisePower.map { ($0 / 2).squareRoot() }
        noise = SeededRandom(seed: scene.seed, stream: 0)
    }

    /// Samples not yet rendered.
    public var remaining: Int { sampleCount - position }

    /// The next block of up to `maxSamples` complex samples, interleaved, or
    /// nil at the end of the scene.
    public mutating func next(maxSamples: Int) -> [Float]? {
        let count = min(maxSamples, remaining)
        guard count > 0 else { return nil }
        var re = [Double](repeating: 0, count: count)
        var im = [Double](repeating: 0, count: count)
        for renderer in renderers {
            renderer.add(startSample: position, re: &re, im: &im)
        }
        if let sigma = noiseSigma {
            for i in 0..<count {
                re[i] += sigma * noise.gaussian()
                im[i] += sigma * noise.gaussian()
            }
        }
        if let receiver {
            clippedValueCount += receiver.apply(re: &re, im: &im)
        }
        var out = [Float](repeating: 0, count: 2 * count)
        for i in 0..<count {
            out[2 * i] = Float(re[i])
            out[2 * i + 1] = Float(im[i])
        }
        position += count
        return out
    }
}

/// How ground truth is stored in SigMF annotations.
///
/// One annotation per emitter covers its on-time, with `core:label`,
/// `core:freq_lower_edge` and `core:freq_upper_edge`, a readable
/// `core:comment`, `oss:emitter` (its id) and `oss:truth` (the full
/// `EmitterTruth` without the pulse and burst lists). With per-pulse
/// annotations, each pulse adds one with `oss:emitter`, `oss:pulse_index`,
/// `oss:toa_s`, `oss:pulse_width_s` and `oss:amplitude_dbfs`, and each LoRa
/// packet or digital packet copy one with `oss:emitter` and
/// `oss:burst_index`; digital packets add `oss:bits` (the frame bits),
/// `oss:payload_hex`, `oss:packet_index` and `oss:copy_index`.
public enum SynthAnnotations {
    public struct Annotation: Sendable {
        public var sampleStart: Int
        public var sampleCount: Int
        public var fields: [String: JSONValue]
    }

    public static func annotations(for truth: GroundTruth, perPulse: Bool) -> [Annotation] {
        let rate = truth.sampleRate
        func span(_ start: Double, _ end: Double) -> (Int, Int) {
            let first = max(0, Int((start * rate).rounded(.down)))
            let last = min(truth.sampleCount, Int((end * rate).rounded(.up)))
            return (first, max(1, last - first))
        }
        var result: [Annotation] = []
        for emitter in truth.emitters {
            var summary = emitter
            summary.pulses = []
            summary.bursts = []
            let edges = emitter.frequencyEdges
            let (start, count) = span(emitter.startTime, emitter.endTime)
            var fields: [String: JSONValue] = [
                "core:label": .string(emitter.label),
                "core:comment": .string(comment(for: emitter)),
                "core:freq_lower_edge": .double(edges.lower),
                "core:freq_upper_edge": .double(edges.upper),
                "oss:emitter": .string(emitter.id),
            ]
            fields["oss:truth"] = try? JSONValue(encoding: summary)
            result.append(Annotation(sampleStart: start, sampleCount: count, fields: fields))
            guard perPulse else { continue }
            for pulse in emitter.pulses {
                let (pStart, pCount) = span(pulse.toa, pulse.toa + pulse.width)
                result.append(Annotation(sampleStart: pStart, sampleCount: pCount, fields: [
                    "core:label": .string(emitter.label + " pulse"),
                    "core:freq_lower_edge": .double(edges.lower),
                    "core:freq_upper_edge": .double(edges.upper),
                    "oss:emitter": .string(emitter.id),
                    "oss:pulse_index": .int(Int64(pulse.index)),
                    "oss:toa_s": .double(pulse.toa),
                    "oss:pulse_width_s": .double(pulse.width),
                    "oss:amplitude_dbfs": .double(pulse.amplitudeDBFS),
                ]))
            }
            for burst in emitter.bursts {
                let (bStart, bCount) = span(burst.start, burst.start + burst.duration)
                result.append(Annotation(sampleStart: bStart, sampleCount: bCount, fields: [
                    "core:label": .string(emitter.label + " packet"),
                    "core:freq_lower_edge": .double(edges.lower),
                    "core:freq_upper_edge": .double(edges.upper),
                    "oss:emitter": .string(emitter.id),
                    "oss:burst_index": .int(Int64(burst.index)),
                ].merging(packetFields(burst)) { a, _ in a }))
            }
        }
        return result
    }

    /// A one-line human summary of an emitter's truth.
    static func packetFields(_ burst: BurstTruth) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        if let bits = burst.bits { fields["oss:bits"] = .string(bits) }
        if let hex = burst.payloadHex { fields["oss:payload_hex"] = .string(hex) }
        if let packet = burst.packetIndex { fields["oss:packet_index"] = .int(Int64(packet)) }
        if let copy = burst.copyIndex { fields["oss:copy_index"] = .int(Int64(copy)) }
        return fields
    }

    public static func comment(for e: EmitterTruth) -> String {
        func hz(_ value: Double) -> String { FrequencyFormatting.compact(hertz: value) }
        func number(_ value: Double) -> String { FrequencyFormatting.trimmedNumber(value) }
        var parts = ["\(e.kind.rawValue) at \(hz(e.carrierOffsetHz)) offset, \(number(e.powerDBFS)) dBFS"]
        if let snr = e.snrDB { parts.append("SNR \(number(snr)) dB (full band)") }
        if let pw = e.pulseWidth { parts.append("PW \(number(pw * 1e6)) us") }
        if let pri = e.priPattern { parts.append("mean PRI \(number(pri.meanPRI * 1e6)) us") }
        if let scan = e.scan { parts.append("\(scan.kind.rawValue) scan, period \(number(scan.period)) s") }
        if let sweep = e.sweep {
            parts.append("sweep \(hz(sweep.bandwidthHz)) wide at \(hz(sweep.rateHzPerSecond))/s, \(number(sweep.repetitionHz)) sweeps/s")
        }
        if let lora = e.lora { parts.append("SF\(lora.spreadingFactor), \(hz(lora.bandwidthHz))") }
        if let packet = e.packet {
            parts.append(String(format: "%@ %@, %.0f chips/s, %d copies", packet.modulation.rawValue, packet.lineCode.rawValue, packet.symbolRate, packet.repeats))
        }
        return parts.joined(separator: "; ")
    }
}
