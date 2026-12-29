// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// A signal that stays on for half a second or more, followed through time:
/// a weak carrier that drifts, or a voice transmission that starts and stops.
struct Transmission: Sendable {
    /// One step of the track, `TransmissionFinder.blockFrames` frames long.
    struct Block: Sendable {
        /// Middle of the block, seconds from the first sample.
        var time: Double
        /// Hertz from the samples' 0 Hz: the edges, and the center of power.
        var frequency: ClosedRange<Double>
        var center: Double
    }

    var blocks: [Block]
    /// Seconds from the first sample.
    var time: ClosedRange<Double>
    /// Hertz from the samples' 0 Hz, over the whole track.
    var frequency: ClosedRange<Double>
    /// Median width of a block, hertz.
    var width: Double
    var binWidth: Double

    /// Narrow enough at every moment to be a single line.
    var isLine: Bool { width <= 8 * binWidth }
    var duration: Double { time.upperBound - time.lowerBound }

    /// The block at a time, or the nearest one.
    func block(at t: Double) -> Block {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return blocks[0] }
        if lo == blocks.count { return blocks[lo - 1] }
        return blocks[lo].time - t < t - blocks[lo - 1].time ? blocks[lo] : blocks[lo - 1]
    }

    /// Whether something at these times and frequencies is part of it.
    func holds(time t: ClosedRange<Double>, frequency f: ClosedRange<Double>, margin: Double) -> Bool {
        guard t.upperBound >= time.lowerBound - 0.1, t.lowerBound <= time.upperBound + 0.1 else { return false }
        // A line is where it is at that moment. A wider signal swings, so
        // its whole range counts, and half as much again for a brief swing.
        guard isLine else {
            let brief = t.upperBound - t.lowerBound < 0.02 * duration
            let margin = brief ? max(margin, 0.5 * (frequency.upperBound - frequency.lowerBound)) : margin
            return f.lowerBound >= frequency.lowerBound - margin && f.upperBound <= frequency.upperBound + margin
        }
        let middle = 0.5 * (max(t.lowerBound, time.lowerBound) + min(t.upperBound, time.upperBound))
        let c = block(at: middle).center
        return f.lowerBound <= c + margin && f.upperBound >= c - margin
    }
}

/// Finds signals that stay on, in a cut-out whose noise level is known.
///
/// The detector's bins are about 1 kHz wide, for pulses. A weak carrier is
/// lost in the noise of a bin that wide. Here the bins are about 40 Hz wide
/// and averaged over some 50 ms: noise crosses the threshold now and then,
/// but never for half a second along one track.
struct TransmissionFinder: Sendable {
    /// Widest bin wanted, hertz.
    var binWidth = 45.0
    /// Power over the noise, averaged over a block, that belongs to a signal.
    var ratio = 4.0
    /// Shortest transmission, seconds.
    var minimumDuration = 0.5
    /// Longest pause bridged, blocks.
    var maximumGap = 2
    /// Farthest a track moves between blocks, bins.
    var maximumStep = 3
    /// With more lines than this it is a comb: a pulse train or interference.
    var maximumCount = 8

    /// Frames averaged into one block.
    static let blockFrames = 4

    /// - Parameters:
    ///   - density: noise power per hertz.
    ///   - halfWidth: half the width of the part that holds real signals.
    ///   - excluded: frequencies already accounted for.
    func find(samples: [Float], sampleRate: Double, density: Double, halfWidth: Double,
              excluded: [ClosedRange<Double>]) -> [Transmission] {
        let count = samples.count / 2
        guard density > 0, sampleRate > 0, Double(count) / sampleRate >= minimumDuration else { return [] }
        var n = 256
        while n < 65536, sampleRate / Double(n) > binWidth { n *= 2 }
        guard let fft = Averager(samples: samples, sampleRate: sampleRate, size: n) else { return [] }
        let bin = sampleRate / Double(n)
        let noise = density * Spectrogram.hannENBW * bin
        let reach = min(Int(halfWidth / bin), n / 2 - 1)
        guard reach >= 4 else { return [] }
        let low = n / 2 - reach, high = n / 2 + reach
        var usable = [Bool](repeating: true, count: n)
        for range in excluded {
            let a = Int(((range.lowerBound) / bin).rounded(.down)) + n / 2, b = Int((range.upperBound / bin).rounded(.up)) + n / 2
            for k in max(a, 0) ... max(min(b, n - 1), 0) where b >= 0 && a < n { usable[k] = false }
        }

        /// A stretch of neighboring bins over the threshold in one block.
        struct Run { var block: Int; var bins: ClosedRange<Int>; var center: Double; var root: Int }
        var runs: [Run] = []
        func root(_ i: Int) -> Int {
            var i = i
            while runs[i].root != i { i = runs[i].root }
            return i
        }
        var starts: [Int] = []  // first run of each block
        let blocks = fft.blocks
        guard blocks > 0 else { return [] }
        for b in 0 ..< blocks {
            if Task.isCancelled { return [] }
            starts.append(runs.count)
            let level = fft.block(b, bins: low ... high, noise: noise)
            var k = low
            while k <= high {
                guard usable[k], level[k - low] >= ratio else { k += 1; continue }
                var last = k, next = k + 1
                var power = level[k - low], moment = power * Double(k)
                while next <= high, next - last <= maximumStep {
                    if usable[next], level[next - low] >= ratio {
                        last = next
                        power += level[next - low]
                        moment += level[next - low] * Double(next)
                    }
                    next += 1
                }
                let new = runs.count
                runs.append(Run(block: b, bins: k ... last, center: moment / power, root: new))
                // Join what it touches in the blocks before.
                for back in 1 ... (maximumGap + 1) where b - back >= 0 {
                    let from = starts[b - back], to = b - back + 1 < starts.count ? starts[b - back + 1] : new
                    let step = maximumStep * back
                    for i in from ..< min(to, new) where runs[i].bins.upperBound >= k - step && runs[i].bins.lowerBound <= last + step {
                        let a = root(i), c = root(new)
                        if a != c { runs[max(a, c)].root = min(a, c) }
                    }
                }
                k = last + 1
            }
        }

        var members: [Int: [Int]] = [:]
        for i in runs.indices { members[root(i), default: []].append(i) }
        let blockTime = Double(Self.blockFrames * n / 2) / sampleRate
        let needed = max(4, Int((minimumDuration / blockTime).rounded(.up)))
        func hertz(_ k: Double) -> Double { (k - Double(n / 2)) * bin }
        var found: [Transmission] = []
        for ids in members.values where ids.count >= needed {
            var steps: [Transmission.Block] = []
            for (b, group) in Dictionary(grouping: ids, by: { runs[$0].block }).sorted(by: { $0.key < $1.key }) {
                let first = group.map { runs[$0].bins.lowerBound }.min()!, last = group.map { runs[$0].bins.upperBound }.max()!
                let center = group.map { runs[$0].center }.reduce(0, +) / Double(group.count)
                steps.append(.init(time: (Double(b) + 0.5) * blockTime + 0.25 * Double(n) / sampleRate,
                                   frequency: hertz(Double(first) - 0.5) ... hertz(Double(last) + 0.5), center: hertz(center)))
            }
            let span = (steps.last!.time - steps[0].time) / blockTime + 1
            // On nearly all of the time between its ends.
            guard steps.count >= needed, Double(steps.count) >= 0.8 * span else { continue }
            let widths = steps.map { $0.frequency.upperBound - $0.frequency.lowerBound }.sorted()
            // Its edges as they are most of the time: a click widens a block.
            let lows = steps.map(\.frequency.lowerBound).sorted(), highs = steps.map(\.frequency.upperBound).sorted()
            let trim = steps.count / 50
            found.append(Transmission(blocks: steps,
                                      time: max(0, steps[0].time - 0.5 * blockTime) ... min(Double(count) / sampleRate, steps.last!.time + 0.5 * blockTime),
                                      frequency: lows[trim] ... max(highs[highs.count - 1 - trim], lows[trim] + bin),
                                      width: widths[widths.count / 2], binWidth: bin))
        }
        guard found.count <= maximumCount else { return [] }
        return found.filter { !isPulsed($0, samples: samples, sampleRate: sampleRate, halfWidth: halfWidth) }
            .sorted { $0.frequency.lowerBound < $1.frequency.lowerBound }
    }

    /// True when the power around it comes in short pulses, or in a keyed
    /// carrier. A steady pulse train is a set of steady lines too, but it is
    /// the pulses that say what it is.
    private func isPulsed(_ t: Transmission, samples: [Float], sampleRate: Double, halfWidth: Double) -> Bool {
        let first = Int(t.time.lowerBound * sampleRate), last = min(Int(t.time.upperBound * sampleRate), samples.count / 2)
        guard last - first >= 256 else { return false }
        let part = Array(samples[(2 * first) ..< (2 * last)])
        let middle = 0.5 * (t.frequency.lowerBound + t.frequency.upperBound)
        let own = max(t.frequency.upperBound - t.frequency.lowerBound, 4 * t.binWidth)
        for width in [1.5 * own, 10 * own, 2 * halfWidth] {
            let width = min(width, 2 * halfWidth)
            guard let channel = Channel(from: part, sampleRate: sampleRate, offset: width == 2 * halfWidth ? 0 : middle, bandwidth: width) else { continue }
            // The fourth moment in pieces of 50 ms: 1 for a steady level, 2
            // for noise, about 1/duty for pulses. The median piece, so that
            // stray clicks don't count.
            let size = max(64, Int(0.05 * channel.sampleRate))
            var peaky: [Double] = []
            var i = 0
            while i + size <= channel.count {
                var two = 0.0, four = 0.0
                for k in i ..< i + size {
                    let re = Double(channel.samples[2 * k]), im = Double(channel.samples[2 * k + 1])
                    let p = re * re + im * im
                    two += p
                    four += p * p
                }
                if two > 0 { peaky.append(four * Double(size) / (two * two)) }
                i += size
            }
            if peaky.count >= 4, Statistics.median(peaky) > 3 { return true }
        }
        return false
    }

    /// Average power spectra of consecutive blocks, one at a time.
    private struct Averager {
        let samples: [Float]
        let sampleRate: Double
        let size: Int
        let blocks: Int

        init?(samples: [Float], sampleRate: Double, size: Int) {
            guard samples.count / 2 >= size * 5 / 2 else { return nil }
            self.samples = samples
            self.sampleRate = sampleRate
            self.size = size
            blocks = (samples.count / 2 - size / 2) / (TransmissionFinder.blockFrames * size / 2)
        }

        /// Mean power in each bin over the noise, 1 for noise alone. Each
        /// frame is scaled by its own middle level first, so a click that
        /// lifts the whole band for a moment lifts nothing out of it.
        func block(_ b: Int, bins: ClosedRange<Int>, noise: Double) -> [Double] {
            var sum = [Double](repeating: 0, count: bins.count)
            let hop = size / 2, start = b * TransmissionFinder.blockFrames * hop
            let end = min(start + (TransmissionFinder.blockFrames + 1) * hop, samples.count / 2)
            guard let s = Spectrogram(samples: Array(samples[(2 * start) ..< (2 * end)]), sampleRate: sampleRate, fftSize: size, hop: hop) else { return sum }
            for f in 0 ..< s.frames {
                let row = s.power[(f * size + bins.lowerBound) ... (f * size + bins.upperBound)]
                // A quarter of the way up, so a signal that fills half the
                // band doesn't count as the band's level.
                let sorted = row.sorted()
                let level = max(Double(sorted[sorted.count / 4]) / -log(0.75), noise)
                for (i, p) in row.enumerated() { sum[i] += Double(p) / level }
            }
            return sum.map { $0 / Double(s.frames) }
        }
    }
}

extension SignalAnalyzer {
    /// Measures a transmission over the time it is on.
    func measureTransmission(_ t: Transmission, noiseDensity density: Double, work: [Float], context: Context,
                             accuracy: some AccuracyModeling, frameDuration: Double) -> SignalReport? {
        let rate = context.sampleRate
        let first = max(0, Int(t.time.lowerBound * rate)), last = min(Int(t.time.upperBound * rate), work.count / 2)
        guard last - first >= 256 else { return nil }
        var part = Array(work[(2 * first) ..< (2 * last)])
        var offset = 0.5 * (t.frequency.lowerBound + t.frequency.upperBound)
        var width = t.frequency.upperBound - t.frequency.lowerBound + 8 * t.binWidth
        var track: [Double] = []
        if t.isLine {
            // Follow the line, so that its drift isn't taken for width.
            track = Self.smoothed(t.blocks.map(\.center))
            offset = Statistics.mean(track)
            Self.follow(&part, sampleRate: rate, from: Double(first) / rate, times: t.blocks.map(\.time), offsets: track.map { $0 - offset })
            width = max(t.width, 4 * t.binWidth) + 32 * t.binWidth
        }
        let low = max(offset - width / 2, -context.halfWidth), high = min(offset + width / 2, context.halfWidth)
        guard high > low, let channel = Channel(from: part, sampleRate: rate, offset: (low + high) / 2, bandwidth: high - low),
              let spectrum = channelSpectrum(channel, noiseDensity: density, center: context.center + (low + high) / 2) else { return nil }
        var on = context
        on.startTime = context.startTime + Double(first) / rate
        on.duration = Double(last - first) / rate
        let acc = accuracy.withSampleRate(channel.sampleRate)
        var report = measureContinuous(channel: channel, channelNoise: density * channel.noiseBandwidth, offset: context.center + (low + high) / 2,
                                       spectrum: spectrum, context: on, occupancy: 1, accuracy: acc, frameDuration: frameDuration, notes: [])
        if let line = lineReport(report, spectrum: spectrum, accuracy: acc, noiseUncertaintyDB: context.noiseUncertaintyDB) {
            report = line
        } else {
            report.bandwidth = weakBandwidth(spectrum, accuracy: acc)
        }
        let modulation = ModulationClassifier().classify(samples: channel.samples, sampleRate: channel.sampleRate, snrDB: report.snr.value?.value)
        if !t.isLine, modulation.modulation == .fm, (report.snr.value?.value ?? 0) >= Self.namingSNRDB, high - low <= Self.narrowbandFMWidth { report.shapeName = "narrowband FM" }
        report.family = .continuous
        report.familyReason = String(format: "on without a break for %.1f s of the %.1f s", on.duration, context.duration)
        if let a = track.first, let b = track.last, let lowest = track.min(), let highest = track.max(), highest - lowest > t.binWidth {
            report.drift = FrequencyDrift(start: context.center + a, end: context.center + b,
                                          lowest: context.center + lowest, highest: context.center + highest,
                                          standardUncertainty: t.binWidth / 12.0.squareRoot())
        }
        return report
    }

    /// True when straight sweeps, all at one rate, make up at least half of
    /// it. They overlap into one track, but it is the sweep that says what
    /// it is.
    func isMadeOfSweeps(_ t: Transmission, emissions: [Emission], spectrogram: Spectrogram, startTime: Double) -> Bool {
        let pieces = emissions.filter { e in
            t.holds(time: (e.time.lowerBound - startTime) ... (e.time.upperBound - startTime), frequency: e.frequency, margin: 2 * spectrogram.binWidth)
                && isSweep(e, spectrogram: spectrogram)
        }.flatMap { sweepPieces($0, spectrogram: spectrogram) }
        let rate = Statistics.median(pieces.map(\.fit.slope))
        guard rate != 0 else { return false }
        let alike = pieces.filter { abs($0.fit.slope - rate) <= 0.2 * abs(rate) }
        let covered = alike.reduce(0) { $0 + $1.ridge.last!.time - $1.ridge[0].time }
        return 10 * alike.count >= 7 * pieces.count && covered >= 0.5 * t.duration
    }

    /// Widest channel called narrowband FM, hertz: a 25 kHz channel and room
    /// for being off its center.
    static let narrowbandFMWidth = 30_000.0

    /// SNR needed to tell FM's steady level from the noise on top of it, dB.
    static let namingSNRDB = 6.0

    /// Middle of each three: a single block pulled aside doesn't count.
    static func smoothed(_ x: [Double]) -> [Double] {
        x.indices.map { i in
            i == 0 || i == x.count - 1 ? x[i] : Statistics.median([x[i - 1], x[i], x[i + 1]])
        }
    }

    /// Turns the samples back by a frequency that changes over time, given
    /// at `times` with straight lines between.
    static func follow(_ samples: inout [Float], sampleRate: Double, from start: Double, times: [Double], offsets: [Double]) {
        guard times.count == offsets.count, !times.isEmpty else { return }
        var phase = 0.0, j = 0
        for i in 0 ..< samples.count / 2 {
            let t = start + Double(i) / sampleRate
            while j + 1 < times.count, times[j + 1] <= t { j += 1 }
            var f = offsets[j]
            if t > times[j], j + 1 < times.count { f += (offsets[j + 1] - offsets[j]) * (t - times[j]) / (times[j + 1] - times[j]) }
            phase -= 2 * .pi * f / sampleRate
            if abs(phase) > .pi { phase -= (2 * .pi) * (phase / (2 * .pi)).rounded() }
            let c = Float(cos(phase)), s = Float(sin(phase))
            let re = samples[2 * i], im = samples[2 * i + 1]
            samples[2 * i] = re * c - im * s
            samples[2 * i + 1] = re * s + im * c
        }
    }
}
