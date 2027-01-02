// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// Finds the radiosondes in a band and reads their frames.
struct SondeReceiver {
    enum Frame: Equatable {
        case rs41(RS41Frame)
        case dfm(DFMFrame)
    }

    struct Reading {
        var frame: Frame
        /// Seconds from the start of the input.
        var time: Double
        var frequencyHz: Double
        var snrDB: Double
    }

    /// Width of the filter for one sonde, hertz.
    static let channelHz = 12_000.0
    /// Signals looked at in one go, at most.
    static let mostSignals = 16

    /// A signal that may be a sonde.
    struct Candidate: Equatable {
        /// From the middle of the input, hertz.
        var offsetHz: Double
        /// Noise power in a hertz there.
        var noise: Double
    }

    /// Signals about as wide as a sonde's, strongest first.
    /// - Parameter known: offsets where sondes were read before: always looked at.
    static func candidates(_ block: IQBlock, from lo: Double, to hi: Double, known: [Double] = []) -> [Candidate] {
        let rate = block.sampleRate
        var size = 64
        while rate / Double(size) > 800, size < 16_384 { size *= 2 }
        guard block.count >= size, hi > lo, let fft = dsp_fft_create(Int32(size)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        let window: [Float] = (0 ..< size).map { (n: Int) -> Float in
            let angle: Double = 2 * Double.pi * (Double(n) + 0.5) / Double(size)
            return Float(0.5 - 0.5 * cos(angle))
        }
        let windowPower = window.reduce(0.0) { (sum: Double, w: Float) -> Double in sum + Double(w * w) }
        var spectrum = [Double](repeating: 0, count: size)
        // Of a wide band, short looks spread over all of the time are enough.
        let look = 4 * size, looks = min(40, block.count / look)
        var pieces = 0
        block.samples.withUnsafeBufferPointer { iq in
            guard let base = iq.baseAddress else { return }
            if block.count <= 40 * look {
                pieces = Int(dsp_text_spectrum(fft, base, Int32(block.count), window, Int32(size), &spectrum))
                return
            }
            for i in 0 ..< looks {
                let from = i * (block.count - look) / max(1, looks - 1)
                var part = [Double](repeating: 0, count: size)
                pieces += Int(dsp_text_spectrum(fft, base + 2 * from, Int32(look), window, Int32(size), &part))
                for k in 0 ..< size { spectrum[k] += part[k] }
            }
        }
        guard pieces > 0 else { return [] }
        let scale = 1 / (Double(pieces) * windowPower * rate), bin = rate / Double(size)
        let first = max(-size / 2, Int((lo / bin).rounded(.up))), last = min(size / 2 - 1, Int((hi / bin).rounded(.down)))
        guard last - first >= 4 else { return [] }
        let density: [Double] = (first ... last).map { spectrum[($0 + size) % size] * scale }
        let count = density.count
        // The noise nearby: lower than most of what is there.
        let stretch = max(32, Int(100_000 / bin))
        let floors: [Double] = stride(from: 0, to: count, by: stretch).map { (from: Int) -> Double in
            let around = density[max(0, from - stretch / 2) ..< min(count, from + stretch + stretch / 2)].sorted()
            return max(around[around.count * 3 / 10], 1e-30)
        }
        func floor(_ k: Int) -> Double { floors[min(max(k, 0) / stretch, floors.count - 1)] }

        let width = max(1, min(count, Int((9_000 / bin).rounded())))
        var sums = [Double](repeating: 0, count: count - width + 1)
        var running = density[0 ..< width].reduce(0, +)
        for k in sums.indices {
            if k > 0 { running += density[k + width - 1] - density[k - 1] }
            sums[k] = running / Double(width)
        }
        func center(_ k: Int) -> Double { (Double(first + k) + Double(width - 1) / 2) * bin }
        var found: [Candidate] = known.filter { (lo ... hi).contains($0) }.map {
            Candidate(offsetHz: $0, noise: floor(Int($0 / bin) - first))
        }
        // In a box drawn around one signal there may be no noise to compare with.
        let isNarrow = hi - lo < 60_000
        var tones: [Double] = []
        let order = sums.indices.sorted { sums[$0] / floor($0) > sums[$1] / floor($1) }
        for k in order {
            guard found.count < mostSignals else { break }
            let noise = floor(k)
            guard sums[k] > 1.3 * noise || (isNarrow && found.isEmpty) else { break }
            let middle = center(k)
            guard !found.contains(where: { abs($0.offsetHz - middle) < 9_000 }), !tones.contains(where: { abs($0 - middle) < 8_000 }) else { continue }
            // One steady tone is no sonde.
            let excess = density[k ..< k + width].map { max(0, $0 - noise) }
            let total = excess.reduce(0, +)
            if bin < 1_000, let peak = excess.indices.max(by: { excess[$0] < excess[$1] }) {
                let tone = excess[max(0, peak - 1) ... min(width - 1, peak + 1)].reduce(0, +)
                if tone > 0.9 * total {
                    tones.append(Double(first + k + peak) * bin)
                    continue
                }
            }
            var mean = middle
            if total > 0 {
                mean = excess.enumerated().reduce(0.0) { (sum: Double, e: (offset: Int, element: Double)) -> Double in
                    sum + e.element * Double(first + k + e.offset) * bin
                } / total
            }
            found.append(Candidate(offsetHz: mean, noise: noise))
        }
        return found
    }

    /// Every frame of both kinds in these signals, in order of time.
    static func read(_ block: IQBlock, _ candidates: [Candidate]) -> [Reading] {
        guard let center = block.centerFrequency else { return [] }
        var out: [Reading] = []
        for candidate in candidates {
            for reading in read(block, candidate, center: center)
            where !out.contains(where: { $0.frame == reading.frame && abs($0.time - reading.time) < 0.05 }) {
                out.append(reading)
            }
        }
        // The edges of a strong signal can be read too, a few kilohertz off.
        let heard: [Reading] = out.filter { (r: Reading) -> Bool in
            !out.contains { (other: Reading) -> Bool in
                other.snrDB > r.snrDB && abs(other.time - r.time) < 0.002 && abs(other.frequencyHz - r.frequencyHz) < channelHz
            }
        }
        return heard.sorted { $0.time < $1.time }
    }

    private static func read(_ block: IQBlock, _ candidate: Candidate, center: Double) -> [Reading] {
        let rate = block.sampleRate
        var config = dsp_ddc_config(input_rate: rate, offset_hz: candidate.offsetHz, bandwidth_hz: min(channelHz, rate / 1.25),
                                    decimation: dsp_ddc_preferred_decimation(rate, channelHz, min(rate, 40_000)))
        guard let ddc = dsp_ddc_create(&config) else { return [] }
        defer { dsp_ddc_destroy(ddc) }
        // Nothing of a frame that ends with the samples may stay in the filters.
        let delay = dsp_ddc_delay(ddc)
        let most = dsp_ddc_max_output(ddc, block.count), tail = [Float](repeating: 0, count: 2 * (Int(delay) + 1))
        let mostTail = dsp_ddc_max_output(ddc, tail.count / 2)
        var iq = [Float](repeating: 0, count: 2 * (most + mostTail))
        let count: Int = iq.withUnsafeMutableBufferPointer { out in
            let n = block.samples.withUnsafeBufferPointer { dsp_ddc_process(ddc, $0.baseAddress, block.count, out.baseAddress, most) }
            return n + dsp_ddc_process(ddc, tail, tail.count / 2, out.baseAddress! + 2 * n, mostTail)
        }
        guard count > 100 else { return [] }
        let decimation = Double(dsp_ddc_decimation(ddc)), slow = rate / decimation
        var hertz = [Float](repeating: 0, count: count)
        dsp_packet_frequency(iq, Int32(count), slow, &hertz)

        var out: [Reading] = []
        func hits(_ sync: [UInt8], baud: Double, least: Double) -> [dsp_fsk_hit] {
            var found = [dsp_fsk_hit](repeating: dsp_fsk_hit(), count: 50 + Int(50 * Double(count) / slow))
            let n = dsp_fsk_find(hertz, Int32(count), channelHz / 2, slow / baud, sync, Int32(sync.count), least, &found, Int32(found.count))
            return Array(found.prefix(Int(n)))
        }
        func bits(_ hit: inout dsp_fsk_hit, _ bits: Int, _ sync: [UInt8], baud: Double, deviation: ClosedRange<Double>) -> [[Float]] {
            var soft = [Float](repeating: 0, count: bits), plain = soft
            let found = dsp_fsk_read(iq, hertz, Int32(count), slow, channelHz / 2, slow / baud, sync, Int32(sync.count),
                                     deviation.lowerBound, deviation.upperBound, Int32(bits), &hit, &soft, &plain)
            return found == 1 ? [soft, plain] : []
        }
        func add(_ frame: Frame, _ hit: dsp_fsk_hit, seconds: Double) {
            let from = max(0, Int(hit.start)), to = min(count, Int(hit.start + seconds * slow))
            var power = 0.0
            for n in 2 * from ..< 2 * to { power += Double(iq[n] * iq[n]) }
            power /= Double(max(1, to - from))
            let noise = candidate.noise * channelHz
            out.append(Reading(frame: frame, time: (hit.start * decimation - delay) / rate, frequencyHz: center + candidate.offsetHz + hit.center,
                               snrDB: 10 * log10(max(power - noise, 0.01 * noise) / noise)))
        }
        func bytes(_ soft: [Float]) -> [UInt8] {
            stride(from: 0, to: soft.count - 7, by: 8).map { (at: Int) -> UInt8 in
                (0 ..< 8).reduce(0) { (byte: UInt8, bit: Int) -> UInt8 in soft[at + bit] > 0 ? byte | 1 << UInt8(bit) : byte }
            }
        }

        // A frame does not start within another one.
        var busy = -1.0
        for hit in hits(RS41Frame.sync, baud: RS41Frame.baud, least: 0.5) where hit.start > busy {
            var short = hit
            let size = 8 * RS41Frame.bytes
            let readings = bits(&short, size, RS41Frame.sync, baud: RS41Frame.baud, deviation: RS41Frame.deviation)
            if let frame = readings.lazy.filter({ !isLong($0) }).compactMap({ RS41Frame.read(received: bytes($0))?.frame }).first {
                add(.rs41(frame), short, seconds: Double(size) / RS41Frame.baud)
                busy = short.start + 0.9 * Double(size) / RS41Frame.baud * slow
                continue
            }
            guard readings.contains(where: isLong) else { continue }
            var long = hit
            let longSize = 8 * RS41Frame.extendedBytes
            let more = bits(&long, longSize, RS41Frame.sync, baud: RS41Frame.baud, deviation: RS41Frame.deviation)
            guard let frame = more.lazy.compactMap({ RS41Frame.read(received: bytes($0))?.frame }).first else { continue }
            add(.rs41(frame), long, seconds: Double(longSize) / RS41Frame.baud)
            busy = long.start + 0.9 * Double(longSize) / RS41Frame.baud * slow
        }
        busy = -1
        for hit in hits(DFMFrame.sync, baud: DFMFrame.chipRate, least: 0.6) where hit.start > busy {
            var hit = hit
            let readings = bits(&hit, DFMFrame.chips, DFMFrame.sync, baud: DFMFrame.chipRate, deviation: DFMFrame.deviation)
            guard let frame = readings.lazy.compactMap({ DFMFrame.read(chips: $0) }).first else { continue }
            add(.dfm(frame), hit, seconds: DFMFrame.seconds)
            busy = hit.start + 0.9 * DFMFrame.seconds * slow
        }
        return out
    }

    /// Whether the byte that gives an RS41 frame's length says long (0xF0), not short (0x0F).
    private static func isLong(_ soft: [Float]) -> Bool {
        let type = RS41Frame.bits(of: [0xF0 ^ RS41Frame.mask[RS41Frame.typeAt]])
        let fit = type.enumerated().reduce(Float(0)) { (sum: Float, b: (offset: Int, element: UInt8)) -> Float in
            let x = soft[8 * RS41Frame.typeAt + b.offset]
            return sum + (b.element == 1 ? x : -x)
        }
        return fit > 0
    }
}
