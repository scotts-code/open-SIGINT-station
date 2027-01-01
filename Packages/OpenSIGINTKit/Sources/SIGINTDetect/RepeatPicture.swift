// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

extension RepeatFinding {
    /// `repeatSamples` turned so that they begin where the first repeat does.
    public var fromStart: [Float] {
        let count = repeatSamples.count / 2
        guard count > 0, period.value > 0 else { return repeatSamples }
        let late = ((start - repeatBegins) / period.value).truncatingRemainder(dividingBy: 1)
        let first = Int(((late < 0 ? late + 1 : late) * Double(count)).rounded()) % count
        return Array(repeatSamples[(2 * first)...]) + Array(repeatSamples[..<(2 * first)])
    }

    /// Two small waterfalls of one repeat over its own band: one from the
    /// middle of the burst as it was received, and all of them added.
    /// `samples` are the ones that were searched.
    public func pictures(samples: [Float], sampleRate: Double) -> RepeatPictures? {
        guard let added = Self.waterfall(fromStart, rate: repeatRate, width: width, wraps: true) else { return nil }
        let middle = start + (count / 2).rounded(.down) * period.value
        let first = max(Int(middle * sampleRate), 0), last = min(Int((middle + period.value) * sampleRate), samples.count / 2)
        guard sampleRate > 0, last > first,
              let channel = Channel(from: Array(samples[(2 * first) ..< (2 * last)]), sampleRate: sampleRate, offset: repeatOffset, bandwidth: width),
              let one = Self.waterfall(channel.samples, rate: channel.sampleRate, width: width, wraps: false) else { return nil }
        return RepeatPictures(one: one, added: added)
    }

    static let pictureSide = 96

    /// Lines newest first, lowest frequency first, dB above the picture's
    /// own middle level.
    static func waterfall(_ samples: [Float], rate: Double, width: Double, wraps: Bool) -> [[Float]]? {
        let count = samples.count / 2
        guard count >= 16, rate > 0, width > 0 else { return nil }
        // For a sweep across the whole band in the whole time, this window
        // is as sharp in time as in frequency.
        let window = min(max(Int((Double(count) / width * rate).squareRoot() * 1.5), 8), count)
        var size = 64
        while size < 4 * window || rate / Double(size) > width / Double(pictureSide) { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        let taper = (0 ..< window).map { i -> Float in Float(0.5 - 0.5 * cos(2 * Double.pi * (Double(i) + 0.5) / Double(window))) }
        var lines: [[Float]] = []
        var work = [Float](repeating: 0, count: 2 * size)
        for row in 0 ..< pictureSide {
            let begin = Int((Double(row) + 0.5) / Double(pictureSide) * Double(count)) - window / 2
            for i in work.indices { work[i] = 0 }
            for i in 0 ..< window {
                var n = begin + i
                if wraps { n = (n % count + count) % count }
                guard n >= 0, n < count else { continue }
                work[2 * i] = samples[2 * n] * taper[i]
                work[2 * i + 1] = samples[2 * n + 1] * taper[i]
            }
            work.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
            lines.append((0 ..< pictureSide).map { column -> Float in
                let hertz = ((Double(column) + 0.5) / Double(pictureSide) - 0.5) * width
                let bin = (Int((hertz / rate * Double(size)).rounded()) + size) % size
                let power = work[2 * bin] * work[2 * bin] + work[2 * bin + 1] * work[2 * bin + 1]
                return 10 * log10(max(power, 1e-30))
            })
        }
        let all = lines.flatMap { $0 }.sorted()
        let middle = all[all.count / 2]
        return lines.reversed().map { line -> [Float] in line.map { $0 - middle } }
    }
}

/// See `RepeatFinding.pictures`.
public struct RepeatPictures: Sendable, Equatable {
    public var one: [[Float]]
    public var added: [[Float]]
    /// The level both are drawn up to, so that they compare: near the top
    /// of the added one.
    public var brightestDB: Float {
        let all = added.flatMap { $0 }.sorted()
        return all.isEmpty ? 10 : max(all[all.count * 99 / 100], 10)
    }
}
