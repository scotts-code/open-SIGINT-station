// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// D-STAR digital voice: who is calling whom, through which repeaters, the
/// 20-character message and the slow data. The voice is not decoded.
///
/// The band is one channel. A band wider than 15 kHz (a box drawn by hand)
/// is narrowed to its strongest 6 kHz first.
public struct DStarDecoder: SignalDecoder {
    public static let id = "dstar"

    public let descriptor: DecoderDescriptor

    /// Working rate: ten samples a bit.
    static let samplesPerBit = 10
    static let rate = DStarCodec.symbolRate * Double(samplesPerBit)

    /// - Parameter marsAndCAP: also decode in the MARS and CAP bands, not only the amateur bands.
    public init(marsAndCAP: Bool = false) {
        let bands = AmateurBands.unitedStates + (marsAndCAP ? MARSAndCAPBands.unitedStates : [])
        descriptor = DecoderDescriptor(
            id: Self.id, name: "D-STAR", modes: ["dstar"], minimumSampleRate: 12_000,
            summary: "D-STAR callsigns, repeaters, messages and slow data; the voice is not decoded",
            allowedBands: bands, allowedBandsName: marsAndCAP ? "the amateur, MARS and CAP bands" : "the amateur bands"
        )
    }

    /// The channel at `rate`, and its center.
    private static func channel(_ input: DecoderInput) -> (iq: [Float], center: Double)? {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return nil }
        var center = (input.lowerHz + input.upperHz) / 2
        if input.upperHz - input.lowerHz > 15_000 {
            center = fc + strongest(input.block, from: input.lowerHz - fc, to: input.upperHz - fc)
        }
        return (Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: rate), center)
    }

    /// Whether a signal with D-STAR's modulation is there, readable or not:
    /// what to tell the user when `decode` read nothing. Reads no content.
    public static func hearsSignal(_ input: DecoderInput) -> Bool {
        guard let (iq, _) = channel(input) else { return false }
        return !DStarWeakReceiver(iq: iq).signals(threshold: 12).isEmpty
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let (iq, center) = Self.channel(input) else { return [] }
        let skip = min(max(0, Int(input.alreadyRead * Self.rate)), iq.count / 2)
        var receiver = DStarReceiver(iq: skip > 0 ? Array(iq[(2 * skip)...]) : iq)
        var events = receiver.run().map { event in
            var event = event
            event.sample += skip
            return event
        }
        // Then the transmissions too weak for that.
        let read = events.compactMap { event -> Int? in
            if case .header = event.content { return event.sample }
            return nil
        }
        events += DStarWeakReceiver(iq: iq).run(besides: read)
        var headerSNR: Double?
        return events.sorted { $0.sample < $1.sample }.map { event in
            // A transmission's level, from its header where it was read.
            var snr = headerSNR
            if case .header = event.content {
                snr = Self.snrDB(iq, from: event.sample, offsetHz: event.offsetHz)
                headerSNR = snr
            } else if snr == nil {
                snr = Self.snrDB(iq, from: event.sample, offsetHz: event.offsetHz)
            }
            var fields: [String: String] = [:]
            var text: String
            switch event.content {
            case let .header(header, late):
                text = header.summary
                fields = ["kind": "header", "caller": header.caller, "callerNote": header.callerNote, "called": header.called,
                          "departureRepeater": header.departureRepeater, "destinationRepeater": header.destinationRepeater]
                if late {
                    fields["late"] = "true"
                    text += " (joined after the start)"
                }
                if let corrected = event.corrected { fields["bitErrorRate"] = String(format: "%.4f", corrected) }
            case let .message(message, caller):
                fields = ["kind": "message", "message": message]
                if let caller { fields["caller"] = caller }
                text = (caller.map { $0 + ": " } ?? "") + "\"\(message)\""
                if event.unsure {
                    fields["unsure"] = "true"
                    text += message.contains("?") ? " (weak signal: ? marks what could not be read)" : " (weak signal, some letters may be wrong)"
                }
            case let .data(bytes, caller):
                fields = ["kind": "data", "hex": bytes.map { String(format: "%02X", $0) }.joined()]
                if let caller { fields["caller"] = caller }
                text = Self.dataText(bytes)
            }
            return DecodedMessage(decoderID: Self.id, timeOffset: Double(event.sample) / Self.rate, frequencyHz: center + event.offsetHz,
                                  snrDB: snr, text: text, fields: fields)
        }
    }

    /// Signal-to-noise ratio in 6.25 kHz over a header's length from `start`.
    /// The signal's envelope is steady and noise makes it vary, so the mean
    /// power and the mean of its square tell the two apart (the M2M4
    /// estimate). nil when there is too little signal, or none stands out.
    static func snrDB(_ iq: [Float], from start: Int, offsetHz: Double) -> Double? {
        let half = 32
        let taps = (-half ... half).map { Float(Resampler.kernel(Double($0), cutoff: 4_500 / rate, halfWidth: Double(half + 1))) }
        let first = max(0, start), end = min(iq.count / 2, start + (DStarCodec.headerSync.count + DStarCodec.headerBits) * samplesPerBit)
        guard end - first > 2_000 else { return nil }
        var x = [Float](repeating: 0, count: 2 * (end - first))
        let w = -2 * Double.pi * offsetHz / rate
        for k in 0 ..< end - first {
            let c = Float(cos(w * Double(k))), s = Float(sin(w * Double(k)))
            let a = iq[2 * (first + k)], b = iq[2 * (first + k) + 1]
            x[2 * k] = a * c - b * s
            x[2 * k + 1] = a * s + b * c
        }
        var square = 0.0, fourth = 0.0
        let count = end - first - 2 * half
        for k in 0 ..< count {
            var a: Float = 0, b: Float = 0
            for j in taps.indices {
                a += taps[j] * x[2 * (k + j)]
                b += taps[j] * x[2 * (k + j) + 1]
            }
            let power = Double(a * a + b * b)
            square += power / Double(count)
            fourth += power * power / Double(count)
        }
        let signal = max(0, 2 * square * square - fourth).squareRoot()
        guard signal > 0.05 * square else { return nil }
        // At least 0.1 %: above 30 dB the filter's own ripple would be measured.
        let noise = max(square - signal, 1e-3 * signal)
        let bandwidth = rate * taps.reduce(0) { $0 + Double($1 * $1) }
        return 10 * log10(signal / noise * bandwidth / 6_250)
    }

    /// Slow data as text, or its length when most of it is not text.
    static func dataText(_ bytes: [UInt8]) -> String {
        let plain = bytes.filter { (0x20 ... 0x7E).contains($0) || $0 == 0x0A || $0 == 0x0D }
        guard 10 * plain.count >= 9 * bytes.count else { return "\(bytes.count) bytes of data" }
        return String(decoding: plain.map { $0 < 0x20 ? 0x20 : $0 }, as: UTF8.self)
    }

    /// `dataText` for bytes written as hex digits.
    public static func dataText(hex: String) -> String {
        let digits = hex.utf8.compactMap { UInt8(String(UnicodeScalar($0)), radix: 16) }
        return dataText(stride(from: 0, to: digits.count - 1, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
    }

    /// Center of the 6 kHz with the most power between two offsets, from
    /// averaged 256-point spectra.
    static func strongest(_ block: IQBlock, from lo: Double, to hi: Double) -> Double {
        let step = 1_500.0
        let count = max(1, Int(((hi - lo) / step).rounded(.down)))
        let size = min(block.count, max(64, Int(block.sampleRate / step)))
        let pieces = min(200, block.count / size)
        guard pieces > 0 else { return (lo + hi) / 2 }
        let stride = block.count / pieces
        var power = [Double](repeating: 0, count: count)
        for i in 0 ..< count {
            let f = lo + (Double(i) + 0.5) * step
            let w = -2 * Double.pi * f / block.sampleRate
            let (cw, sw) = (cos(w), sin(w))
            for piece in 0 ..< pieces {
                var (c, s, a, b) = (1.0, 0.0, 0.0, 0.0)
                let base = piece * stride
                for k in 0 ..< size {
                    let window = 0.5 - 0.5 * cos(2 * Double.pi * (Double(k) + 0.5) / Double(size))
                    let x = Double(block.samples[2 * (base + k)]) * window, y = Double(block.samples[2 * (base + k) + 1]) * window
                    a += x * c - y * s
                    b += x * s + y * c
                    (c, s) = (c * cw - s * sw, c * sw + s * cw)
                }
                power[i] += a * a + b * b
            }
        }
        // Mean frequency of the strongest run of four 1.5 kHz steps.
        let width = min(4, count)
        var best = 0, bestSum = -1.0
        for i in 0 ... (count - width) {
            let sum = power[i ..< i + width].reduce(0, +)
            if sum > bestSum { (best, bestSum) = (i, sum) }
        }
        guard bestSum > 0 else { return (lo + hi) / 2 }
        var mean = 0.0
        for i in best ..< best + width { mean += (lo + (Double(i) + 0.5) * step) * power[i] }
        return mean / bestSum
    }
}

/// One thing read from a D-STAR signal.
struct DStarEvent {
    enum Content: Equatable {
        /// `late`: read from the slow data because the start was missed.
        case header(DStarHeader, late: Bool)
        case message(String, caller: String?)
        /// The slow data of one superframe (up to 50 bytes in 0.42 s).
        case data([UInt8], caller: String?)
    }

    var content: Content
    /// Sample at the working rate where it starts.
    var sample: Int
    /// Carrier offset from 0 Hz, hertz.
    var offsetHz: Double
    var corrected: Double?
    /// Whether some characters are missing or may be wrong.
    var unsure = false
}

/// Finds and reads D-STAR transmissions in IQ at `DStarDecoder.rate`.
struct DStarReceiver {
    static let sps = DStarDecoder.samplesPerBit

    /// A sync pattern found in the discriminator output.
    struct Sync {
        /// Sample of the middle of the pattern's first bit.
        var sample: Int
        /// Normalized correlation, 0 to 1.
        var quality: Double
        /// Carrier offset and frequency shift of a 1 bit, hertz (negative
        /// when the spectrum is inverted).
        var offsetHz: Double
        var deviationHz: Double
    }

    private let iq: [Float]
    /// Discriminator output (hertz) behind the wide filter, for finding signals.
    private let wide: [Float]
    /// The same behind a narrow filter on each carrier offset used, by offset in steps of 200 Hz.
    private var narrow: [Int: [Float]] = [:]
    /// Stretches already read, in samples.
    private var followed: [ClosedRange<Int>] = []

    init(iq: [Float]) {
        self.iq = iq
        wide = Self.discriminate(iq, shiftHz: 0, cutoffHz: 5_500)
    }

    mutating func run() -> [DStarEvent] {
        var events: [DStarEvent] = []
        var busyUntil = 0
        for sync in find(DStarCodec.headerSync, threshold: 0.65) where sync.sample >= busyUntil {
            let start = sync.sample + DStarCodec.headerSync.count * Self.sps
            guard let soft = bits(at: start, count: DStarCodec.headerBits, sync: sync),
                  let (header, corrected) = DStarCodec.decodeHeader(soft) else { continue }
            events.append(DStarEvent(content: .header(header, late: false), sample: max(0, sync.sample), offsetHz: sync.offsetHz,
                                     corrected: corrected))
            let frames = start + DStarCodec.headerBits * Self.sps
            let end = follow(from: frames + DStarCodec.voiceBits * Self.sps, sync: sync, header: header, into: &events)
            busyUntil = max(end, frames)
        }
        // Transmissions whose start was missed: two data syncs one
        // superframe apart, outside everything read above.
        let superframe = DStarCodec.superframeBits * Self.sps
        let syncs = find(DStarCodec.dataSync, threshold: 0.7)
        for sync in syncs where !followed.contains(where: { $0.contains(sync.sample) }) {
            guard syncs.contains(where: { abs($0.sample - sync.sample - superframe) <= Self.sps / 2 }) else { continue }
            _ = follow(from: sync.sample, sync: sync, header: nil, into: &events)
        }
        return events.sorted { $0.sample < $1.sample }
    }

    /// Reads superframes from the data sync expected at `first`. Returns
    /// where the transmission ended.
    private mutating func follow(from first: Int, sync: Sync, header known: DStarHeader?, into events: inout [DStarEvent]) -> Int {
        var header = known
        var at = first
        var misses = 0
        var parts: [Int: [UInt8]] = [:]
        var partsStart = 0
        var lastMessage: String?
        let superframe = DStarCodec.superframeBits * Self.sps
        while misses < 2 {
            if let better = refine(DStarCodec.dataSync, near: at, sync: sync), better.quality >= 0.6 {
                at = better.sample
                misses = 0
            } else {
                misses += 1
            }
            if misses == 0 {
                var blocks: [[UInt8]] = []
                var data: [UInt8] = []
                for block in 0 ..< 10 {
                    if ends(before: block, dataSync: at, sync: sync) { break }
                    guard let bytes = slowBlock(block, dataSync: at, sync: sync) else { continue }
                    blocks.append(bytes)
                    if (0x31 ... 0x35).contains(bytes[0]) { data += bytes[1 ... Int(bytes[0] & 0x0F)] }
                    if (0x40 ... 0x43).contains(bytes[0]) {
                        if parts.isEmpty { partsStart = at + (2 * block + 1) * DStarCodec.frameBits * Self.sps }
                        parts[Int(bytes[0] & 3)] = Array(bytes[1...])
                    }
                }
                if header == nil, let repeated = DStarCodec.header(inBlocks: blocks) {
                    header = repeated
                    events.append(DStarEvent(content: .header(repeated, late: true), sample: at, offsetHz: sync.offsetHz))
                }
                if !data.isEmpty {
                    events.append(DStarEvent(content: .data(data, caller: header?.caller), sample: at, offsetHz: sync.offsetHz))
                }
                if parts.count == 4 {
                    let bytes = (0 ..< 4).flatMap { parts[$0] ?? [] }
                    parts = [:]
                    if bytes.allSatisfy({ (0x20 ... 0x7E).contains($0) }) {
                        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                        if !text.isEmpty, text != lastMessage {
                            lastMessage = text
                            events.append(DStarEvent(content: .message(text, caller: header?.caller), sample: partsStart,
                                                     offsetHz: sync.offsetHz))
                        }
                    }
                }
            }
            at += superframe
            if at >= iq.count / 2 { break }
        }
        let end = at - misses * superframe
        if end > first { followed.append((first - 3) ... end) }
        return end
    }

    /// Whether the end pattern stands just before slow-data block `block`:
    /// what follows is noise or another signal.
    private mutating func ends(before block: Int, dataSync at: Int, sync: Sync) -> Bool {
        (2 * block ... 2 * block + 1).contains { frame in
            let voice = at + (frame * DStarCodec.frameBits + DStarCodec.dataBits) * Self.sps
            return [voice, voice + DStarCodec.voiceBits * Self.sps].contains { start in
                (refine(DStarCodec.endPattern, near: start, sync: sync)?.quality ?? 0) > 0.85
            }
        }
    }

    /// The 6 bytes in the data fields of frames 2 x `block` + 1 and + 2
    /// after a data sync; nil when the signal ends or is too poor to trust
    /// (slow data has no error correction).
    private mutating func slowBlock(_ block: Int, dataSync at: Int, sync: Sync) -> [UInt8]? {
        var out: [UInt8] = []
        var unsure = 0, wild = 0
        for frame in (2 * block + 1) ... (2 * block + 2) {
            guard let soft = bits(at: at + frame * DStarCodec.frameBits * Self.sps, count: DStarCodec.dataBits, sync: sync) else { return nil }
            for x in soft {
                if abs(x) < 0.25 { unsure += 1 }
                if abs(x) > 1.45 { wild += 1 }
            }
            for i in 0 ..< DStarCodec.dataBits { out.append((soft[i] > 0 ? 1 : 0) ^ DStarCodec.dataScrambler[i]) }
        }
        // Long runs of one bit overshoot, so a clean signal has some wild bits
        // too (up to 28 of 48 in recordings of real radios); noise has more.
        return unsure > 9 || wild > 32 ? nil : DStarCodec.pack(out[...])
    }

    // MARK: Signal processing

    /// Soft bits (+1 for a clean 1), from the narrow filter on the sync's carrier.
    private mutating func bits(at start: Int, count: Int, sync: Sync) -> [Float]? {
        guard start >= 0, start + (count - 1) * Self.sps < iq.count / 2 else { return nil }
        let (x, shift) = filtered(for: sync)
        let offset = Float(sync.offsetHz - shift), scale = Float(1 / sync.deviationHz)
        return (0 ..< count).map { i in min(max((x[start + i * Self.sps] - offset) * scale, -1.5), 1.5) }
    }

    private mutating func filtered(for sync: Sync) -> ([Float], Double) {
        let key = Int((sync.offsetHz / 200).rounded())
        let shift = Double(key) * 200
        if let ready = narrow[key] { return (ready, shift) }
        let made = Self.discriminate(iq, shiftHz: shift, cutoffHz: 3_200)
        narrow[key] = made
        return (made, shift)
    }

    /// The best match within 3 samples of where the pattern should be.
    private mutating func refine(_ pattern: [UInt8], near sample: Int, sync: Sync) -> Sync? {
        let (x, _) = filtered(for: sync)
        var best: Sync?
        for s in (sample - 3) ... (sample + 3) {
            guard let m = Self.match(pattern, in: x, at: s), (m.deviationHz > 0) == (sync.deviationHz > 0) else { continue }
            if m.quality > best?.quality ?? 0 { best = m }
        }
        return best
    }

    /// Every place the pattern (or its inverse) fits, best of each cluster.
    private func find(_ pattern: [UInt8], threshold: Double) -> [Sync] {
        var out: [Sync] = []
        let last = wide.count - (pattern.count - 1) * Self.sps
        guard last > 0 else { return [] }
        for s in 0 ..< last {
            guard let m = Self.match(pattern, in: wide, at: s), m.quality >= threshold,
                  (500 ... 2_600).contains(abs(m.deviationHz)) else { continue }
            if let previous = out.last, s - previous.sample < Self.sps {
                if m.quality > previous.quality { out[out.count - 1] = m }
            } else {
                out.append(m)
            }
        }
        return out
    }

    private static func match(_ pattern: [UInt8], in x: [Float], at start: Int) -> Sync? {
        let n = pattern.count
        guard start >= 0, start + (n - 1) * sps < x.count else { return nil }
        var sum = 0.0, squares = 0.0, ones = 0.0, sumOnes = 0.0
        for i in 0 ..< n {
            let v = Double(x[start + i * sps])
            sum += v
            squares += v * v
            if pattern[i] == 1 {
                ones += 1
                sumOnes += v
            }
        }
        let count = Double(n), zeros = count - ones
        let variance = squares - sum * sum / count
        guard variance > 0 else { return nil }
        let high = sumOnes / ones, low = (sum - sumOnes) / zeros
        let explained = (high - low) * (high - low) * ones * zeros / count
        return Sync(sample: start, quality: (explained / variance).squareRoot(), offsetHz: (high + low) / 2, deviationHz: (high - low) / 2)
    }

    /// Shifts by `-shiftHz`, low-pass filters, takes the phase steps as
    /// hertz and averages them over most of a bit.
    private static func discriminate(_ iq: [Float], shiftHz: Double, cutoffHz: Double) -> [Float] {
        let n = iq.count / 2
        guard n > 1 else { return [] }
        let rate = DStarDecoder.rate
        let half = 24
        let taps: [Float] = (-half ... half).map { i in Float(Resampler.kernel(Double(i), cutoff: cutoffHz / rate, halfWidth: Double(half + 1))) }
        var re = [Float](repeating: 0, count: n + 2 * half), im = re
        let w = -2 * Double.pi * shiftHz / rate
        for k in 0 ..< n {
            let c = Float(cos(w * Double(k))), s = Float(sin(w * Double(k)))
            re[k + half] = iq[2 * k] * c - iq[2 * k + 1] * s
            im[k + half] = iq[2 * k] * s + iq[2 * k + 1] * c
        }
        var steps = [Float](repeating: 0, count: n)
        let hertz = Float(rate / (2 * Double.pi))
        var pr: Float = 0, pi: Float = 0
        for k in 0 ..< n {
            var a: Float = 0, b: Float = 0
            for j in 0 ... 2 * half {
                a += taps[j] * re[k + j]
                b += taps[j] * im[k + j]
            }
            if k > 0 { steps[k] = atan2(b * pr - a * pi, a * pr + b * pi) * hertz }
            (pr, pi) = (a, b)
        }
        // Steps k - 3 ... k + 4 are centered on sample k.
        let from = 3, to = 4
        var out = [Float](repeating: 0, count: n)
        for k in from ..< max(from, n - to) {
            var sum: Float = 0
            for j in (k - from) ... (k + to) { sum += steps[j] }
            out[k] = sum / Float(from + to + 1)
        }
        return out
    }
}
