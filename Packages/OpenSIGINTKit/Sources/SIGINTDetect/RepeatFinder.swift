// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Dispatch
import Foundation
import SIGINTMeasure

/// A waveform that repeats exactly, found in a stretch of signal, and what
/// came out of the noise once its repeats were added together.
public struct RepeatFinding: Sendable, Equatable {
    /// The part of the spectrum the repeats occupy, offsets from the
    /// source's 0 Hz, hertz.
    public var lowerHz: Double
    public var upperHz: Double
    /// Start and end of the repeating stretch, seconds from the first
    /// sample. A stretch still going at an end of the samples ends there.
    public var start: Double
    public var end: Double
    public var startIsLimit: Bool
    public var endIsLimit: Bool
    /// Length of one repeat, seconds.
    public var period: MeasuredValue
    /// How alike neighbouring repeats are once the noise is allowed for:
    /// 1 when they are copies, near 0 when they carry different data.
    public var similarity: Double
    /// Strength in the occupied band before anything was added, dB.
    public var snrDB: Double
    /// The same after adding the repeats, dB.
    public var combinedSNRDB: Double
    /// Set when one repeat is a single straight sweep.
    public var sweep: Sweep?
    /// How far the find stands above chance; `RepeatFinder.threshold` is
    /// the least reported.
    public var score: Double
    /// One repeat with the noise averaged down: interleaved IQ at
    /// `repeatRate`, its 0 Hz at `repeatOffset` from the source's.
    public var repeatSamples: [Float]
    public var repeatRate: Double
    public var repeatOffset: Double
    /// When `repeatSamples` begins, seconds from the first sample. It is
    /// rarely where a sweep begins: see `fromStart`.
    public var repeatBegins: Double

    public struct Sweep: Sendable, Equatable {
        /// Hertz per second, negative for a falling sweep.
        public var rate: MeasuredValue
        /// The share of each repeat the sweep fills, 1 when there is no gap.
        public var duty: Double
        /// Arrival times of the copies found, seconds after the first, the
        /// first being 0. More than one means the signal came by several
        /// paths.
        public var arrivals: [Double]
    }

    public var width: Double { upperHz - lowerHz }
    public var duration: Double { end - start }
    /// Repeats in the stretch, not rounded.
    public var count: Double { duration / period.value }
}

/// Finds a waveform that repeats exactly, as the sweeps of an
/// over-the-horizon radar do, at strengths where nothing shows in a
/// waterfall, and adds the repeats together. Noise differs from one repeat
/// to the next and averages away; the signal doesn't.
///
/// The signal is compared with itself delayed by every length up to a fifth
/// of the stretch searched. Steady lines also match themselves at any
/// delay, so they are limited first. The method and how it was tested are
/// in Docs/weak-signals.md.
public struct RepeatFinder: Sendable {
    /// Shortest repeat looked for, seconds. Below this, mains-rate and
    /// supply hash and voice pitch would be found all the time.
    public var shortestPeriod = 0.01
    /// Longest repeat looked for, seconds.
    public var longestPeriod = 0.5
    /// Lowest score reported.
    public var threshold = RepeatFinder.threshold

    /// Noise alone, and noise with steady and keyed carriers, stayed below
    /// this in the tests.
    public static let threshold = 40.0
    /// Longest stretch analysed, seconds: longer input is cut.
    public static let longestInput = 30.0
    /// Most finds returned.
    static let mostFinds = 40
    /// Most complex samples a second worked on.
    static let highestRate = 250_000.0

    public init() {}

    /// The strongest find in one band; see `findAll`.
    public func find(samples: [Float], sampleRate: Double, lowerHz: Double, upperHz: Double) -> RepeatFinding? {
        findAll(samples: samples, sampleRate: sampleRate, lowerHz: lowerHz, upperHz: upperHz).max { $0.score < $1.score }
    }

    /// Looks in one band of `samples` (interleaved IQ). `lowerHz` and
    /// `upperHz` are offsets from the samples' 0 Hz. The signal may fill
    /// only part of the band and part of the time. Each stretch with
    /// repeats of one length is a find of its own; they come in order of
    /// time. Empty when nothing repeats.
    public func findAll(samples: [Float], sampleRate: Double, lowerHz: Double, upperHz: Double) -> [RepeatFinding] {
        let bandwidth = upperHz - lowerHz
        guard bandwidth >= 200, sampleRate > 0, 2.5 * bandwidth <= Self.highestRate else { return [] }
        let limit = Int(Self.longestInput * sampleRate)
        let input = samples.count / 2 > limit ? Array(samples.prefix(2 * limit)) : samples
        guard let channel = Channel(from: input, sampleRate: sampleRate, offset: (lowerHz + upperHz) / 2, bandwidth: bandwidth)
        else { return [] }
        // Short windows cost sensitivity, so they are for what longer ones
        // can't hold.
        var out = measured(search(channel, seconds: [1.6, 3.2]), in: channel)
        if out.isEmpty { out = measured(search(channel, seconds: [0.8]), in: channel) }
        return out.sorted { $0.start < $1.start }
    }

    private func measured(_ candidates: [Candidate], in channel: Channel) -> [RepeatFinding] {
        var out: [RepeatFinding] = []
        var failures = 0
        for candidate in candidates {
            // A match can come from something other than a repeat; then the
            // next best may still be real.
            if Task.isCancelled || failures >= 4 || out.count >= Self.mostFinds { break }
            let from = Double(candidate.first) / channel.sampleRate, to = from + Double(candidate.count) / channel.sampleRate
            // `share` is of the shorter of the two.
            func known(_ start: Double, _ end: Double, _ share: Double) -> Bool {
                out.contains { min($0.end, end) - max($0.start, start) > share * min(end - start, $0.duration)
                    && min($0.upperHz, channel.offset + candidate.high) > max($0.lowerHz, channel.offset + candidate.low) }
            }
            if known(from, to, 0.9) { continue }
            // The same repeats, seen from a neighbouring window.
            let lag = candidate.lag / channel.sampleRate
            if out.contains(where: { min($0.end, to) - max($0.start, from) > 0.5 * min(to - from, $0.duration)
                && abs(lag / $0.period.value - 1) < 0.005 }) { continue }
            guard let finding = measure(candidate, in: channel) else { failures += 1; continue }
            if !known(finding.start, finding.end, 0.3) { out.append(finding) }
        }
        return out
    }

    // MARK: Searching

    struct Candidate {
        var score: Double
        var lag: Double
        var first: Int
        var count: Int
        var low: Double
        var high: Double
    }

    /// The strongest matches, best first, at most one per window.
    private func search(_ channel: Channel, seconds: [Double]) -> [Candidate] {
        let rate = channel.sampleRate
        var windows: [(first: Int, length: Int)] = []
        for length in seconds.map({ Int($0 * rate) }) where length <= channel.count {
            for first in stride(from: 0, through: channel.count - length, by: max(length * 3 / 8, 1)) { windows.append((first, length)) }
        }
        // A box shorter than the windows is searched whole.
        if windows.isEmpty { windows = [(0, channel.count)] }
        // The windows don't depend on each other, so every core takes some.
        var found = [Candidate?](repeating: nil, count: windows.count)
        found.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let slots = out
            let list = windows
            DispatchQueue.concurrentPerform(iterations: list.count) { i in
                slots[i] = searchWindow(channel, first: list[i].first, length: list[i].length)
            }
        }
        return found.compactMap { $0 }.sorted { $0.score > $1.score }
    }

    private func searchWindow(_ channel: Channel, first: Int, length: Int) -> Candidate? {
        if Task.isCancelled { return nil }
        let rate = channel.sampleRate
        let low = max(Int(shortestPeriod * rate), 8)
        let high = min(Int(longestPeriod * rate), length / 5)
        guard high > low, let spectrum = Self.powerSpectrum(channel, first: first, count: length) else { return nil }
        let binWidth = rate / Double(spectrum.count)
        var best: Candidate?
        for tile in Self.tiles(bandwidth: channel.bandwidth) {
            let from = Int((tile.lowerBound / binWidth).rounded(.up)), to = Int((tile.upperBound / binWidth).rounded(.down))
            var match = dsp_repeat_match()
            guard dsp_repeat_search(spectrum, Int32(spectrum.count), length, Int32(from), Int32(to), Int32(low), Int32(high), &match) == 0,
                  match.score > best?.score ?? threshold else { continue }
            best = Candidate(score: match.score, lag: match.lag, first: first, count: length, low: tile.lowerBound, high: tile.upperBound)
        }
        return best
    }

    /// The whole band, and overlapping halves, quarters and eighths of it:
    /// a signal narrower than the box is hidden by the noise of the rest.
    static func tiles(bandwidth: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var parts = 1
        while parts <= 8 {
            let width = bandwidth / Double(parts)
            if parts > 1 && width < 1_000 { break }
            for i in 0 ... (2 * (parts - 1)) {
                let low = -bandwidth / 2 + Double(i) * width / 2
                out.append(low ... (low + width))
            }
            parts *= 2
        }
        return out
    }

    /// Power spectrum of a stretch, padded to at least twice its length so
    /// that its transform is the match at each delay.
    /// Narrow lines are held to `cap` times the level around them.
    static func powerSpectrum(_ channel: Channel, first: Int, count: Int, cap: Double = 12) -> [Float]? {
        var size = 64
        while size < 2 * count { size *= 2 }
        guard dsp_fft_size_supported(Int32(size)) != 0 else { return nil }
        var power = [Float](repeating: 0, count: size)
        let status = channel.samples.withUnsafeBufferPointer { dsp_repeat_spectrum($0.baseAddress! + 2 * first, count, Int32(size), cap, &power) }
        return status == 0 ? power : nil
    }

    // MARK: Measuring

    /// The repeats of one stretch added together.
    private struct Sum {
        var period: MeasuredValue
        var lines: [Complex]
        /// Frequency of the first line from the channel's 0 Hz, with the
        /// Doppler shift between repeats (known only up to whole lines).
        var firstFrequency: Double
        var lower: Double
        var upper: Double
        var similarity: Double
        var snrDB: Double
        var combinedSNRDB: Double
        /// Where the stretch began, in channel samples.
        var origin: Int
    }

    private func measure(_ found: Candidate, in channel: Channel) -> RepeatFinding? {
        let rate = channel.sampleRate
        guard let rough = addUp(found, in: channel, least: 0.3) else { return nil }
        // The window seldom fits the burst: follow it to its ends and do
        // the sums over just that.
        let ends = extent(channel, window: found, sum: rough)
        guard Double(ends.to - ends.from) >= 4 * rough.period.value * rate else { return nil }
        var exact = found
        exact.first = ends.from
        exact.count = ends.to - ends.from
        exact.lag = rough.period.value * rate
        exact.low = rough.lower
        exact.high = rough.upper
        // Paths that change over a long burst can pull the period off, so
        // keep the first one if it adds up clearly better.
        guard let refined = addUp(exact, in: channel, least: 1) ?? addUp(exact, in: channel, least: 1, period: rough.period) else { return nil }
        let before = addUp(exact, in: channel, least: 1, period: rough.period)
        let sum = before.map { $0.combinedSNRDB > refined.combinedSNRDB + 0.5 ? $0 : refined } ?? refined
        var start = Double(ends.from) / rate, end = Double(ends.to) / rate
        let startIsLimit = ends.from <= ends.step, endIsLimit = ends.to >= channel.count - ends.step

        let step = 1 / sum.period.value
        let shape = Self.sweep(sum.lines, step: step, width: sum.upper - sum.lower, period: sum.period.value)
        // Without the shape of a sweep to vouch for it, the sum must stand
        // clear of the noise and the parts of the band must agree on the
        // period. By chance they don't.
        if shape == nil, sum.combinedSNRDB < 3 || sum.period.standardUncertainty > 0.3 / (sum.upper - sum.lower) { return nil }
        if let shape, !startIsLimit, !endIsLimit {
            // Sweeps come whole, and when each begins is known far better
            // than when the burst rose out of the noise.
            let whole = sweeps(channel, sum: sum, shape: shape.sweep, inverseRate: 1 / shape.sweep.rate.value,
                               firstArrival: shape.firstArrival, around: start ... end)
            start = whole.start
            end = whole.end
        }
        let wave = Self.waveform(sum.lines, period: sum.period.value, width: sum.upper - sum.lower)
        return RepeatFinding(
            lowerHz: channel.offset + sum.lower, upperHz: channel.offset + sum.upper,
            start: start, end: end, startIsLimit: startIsLimit, endIsLimit: endIsLimit,
            period: sum.period, similarity: sum.similarity, snrDB: sum.snrDB, combinedSNRDB: sum.combinedSNRDB,
            sweep: shape?.sweep, score: found.score,
            repeatSamples: wave.samples, repeatRate: wave.rate, repeatOffset: channel.offset + (sum.lower + sum.upper) / 2,
            repeatBegins: Double(sum.origin) / rate)
    }

    /// `least` is the signal to noise ratio the sum must reach: less for a
    /// window that may hold only part of a burst.
    private func addUp(_ found: Candidate, in channel: Channel, least: Double, period known: MeasuredValue? = nil) -> Sum? {
        let rate = channel.sampleRate
        guard Double(found.count) >= 4 * found.lag,
              let spectrum = Self.powerSpectrum(channel, first: found.first, count: found.count,
                                                  // The added-up lines of a real find rise well above
                                                  // the noise and must not be cut.
                                                  cap: max(12, 4 * Double(found.count) / found.lag)) else { return nil }
        let period = known ?? Self.refinePeriod(spectrum, rate: rate, lag: found.lag, count: found.count, low: found.low, high: found.high)
        // Successive repeats turn by the Doppler shift.
        let repeats = Int(Double(found.count) / rate / period.value)
        let shift = Self.turning(spectrum, rate: rate, period: period.value, repeats: repeats, low: found.low, high: found.high)
        guard repeats >= 4 else { return nil }
        let used = Int((Double(repeats) * period.value * rate).rounded())

        // A repeating signal has all its power on lines one repetition rate
        // apart. Evaluating the spectrum exactly there adds the repeats
        // together; halfway between lines there is only noise.
        let half = channel.bandwidth / 2
        let step = 1 / period.value
        let firstLine = Int((-half / step).rounded(.up)), lastLine = Int((half / step).rounded(.down))
        guard lastLine - firstLine >= 8 else { return nil }
        let lines = Self.lines(channel, start: Double(found.first), period: period.value, repeats: repeats, shift: shift,
                               from: firstLine, to: lastLine)
        // Subtracting every second repeat puts the lines halfway.
        let between = Self.lines(channel, start: Double(found.first), period: period.value, repeats: repeats & ~1, shift: shift,
                                 from: firstLine, to: lastLine, alternate: true)
        guard lines.count == lastLine - firstLine + 1, between.count == lines.count else { return nil }
        let noise = between.map(\.power).sorted()[between.count / 2] / 0.693_147
        func index(_ f: Double) -> Int { min(max(Int((f / step).rounded()) - firstLine, 0), lines.count - 1) }
        guard noise > 0, let band = Self.occupied(lines.map(\.power), noise: noise, near: index(found.low) ... index(found.high))
        else { return nil }
        let inBand = Array(lines[band])
        let combined = inBand.map(\.power).reduce(0, +) / Double(inBand.count) / noise - 1
        let lower = (Double(firstLine + band.lowerBound) - 0.5) * step, upper = (Double(firstLine + band.upperBound) + 0.5) * step

        // Strength and likeness of neighbours, in the occupied band.
        func shared(periods: Double) -> Double {
            Self.match(spectrum, rate: rate, delay: periods * period.value, low: lower, high: upper).power.squareRoot()
                * Double(found.count) / (Double(found.count) - periods * period.value * rate)
        }
        let one = shared(periods: 1), two = shared(periods: 2)
        // A carrier with hum on it repeats too, but all its power is on a
        // few lines. A sweep or a code has power on most of them.
        let usual = inBand.map(\.power).sorted()[inBand.count / 2] / 0.693_147 / noise - 1
        guard usual > 0.2 * min(combined, 5), usual > 0.2 * least else { return nil }
        // What is left of a chance match at one delay is gone at twice it.
        guard one > 0, two > 0.4 * one, combined > least else { return nil }
        let whole = Self.match(spectrum, rate: rate, delay: 0, low: lower, high: upper).re
        // The spectrum was padded, so its sum is over all its bins, while
        // the noise per line above is over `used` samples.
        let binsInBand = (upper - lower) / rate * Double(spectrum.count)
        let noisePower = noise * Double(used) * binsInBand * Double(found.count)
        // What two repeats share is signal, however uncertain the noise.
        let signalPower = max(whole - noisePower, one)
        return Sum(period: period, lines: inBand, firstFrequency: Double(firstLine + band.lowerBound) * step + shift,
                   lower: lower, upper: upper, similarity: one / signalPower, snrDB: 10 * log10(signalPower / noisePower),
                   combinedSNRDB: 10 * log10(combined), origin: found.first)
    }

    struct Complex {
        var re: Double
        var im: Double
        var power: Double { re * re + im * im }
    }

    /// The match at any delay, whole samples or not, from a power spectrum.
    static func match(_ spectrum: [Float], rate: Double, delay: Double, low: Double, high: Double) -> Complex {
        let size = spectrum.count, binWidth = rate / Double(size)
        let from = Int((low / binWidth).rounded(.up)), to = Int((high / binWidth).rounded(.down))
        guard to >= from else { return Complex(re: 0, im: 0) }
        var out = Complex(re: 0, im: 0)
        dsp_repeat_match_at(spectrum, Int32(size), Int32(from), Int32(to), delay * rate, &out.re, &out.im)
        return out
    }

    /// The Doppler shift between repeats in Hz, from how far the signal has
    /// turned after one period and then after ever more. One period alone
    /// is too rough for a faint signal: its error grows with each repeat.
    static func turning(_ spectrum: [Float], rate: Double, period: Double, repeats: Int, low: Double, high: Double) -> Double {
        let most = max(min(2 * repeats / 5, Int(1 / period)), 1)
        var perPeriod = 0.0, m = 1
        while true {
            let at = match(spectrum, rate: rate, delay: Double(m) * period, low: low, high: high)
            let turned = atan2(at.im, at.re) - Double(m) * perPeriod
            perPeriod += turned.remainder(dividingBy: 2 * .pi) / Double(m)
            if m == most { return perPeriod / (2 * .pi * period) }
            m = min(3 * m, most)
        }
    }

    /// The period that lines up repeats several apart, and its uncertainty
    /// from how well four parts of the band agree on it.
    static func refinePeriod(_ spectrum: [Float], rate: Double, lag: Double, count: Int, low: Double, high: Double) -> MeasuredValue {
        let coarse = lag / rate
        // Repeats a second apart still match over the ionosphere; much
        // later ones may not.
        let most = max(min(Int(0.4 * Double(count) / lag), max(Int(1 / coarse), 4)), 1)
        var multiples = [most]
        while let m = multiples.last, m > 1 { multiples.append(m / 3 > 0 ? m / 3 : 1) }
        multiples.reverse()
        func best(_ low: Double, _ high: Double) -> Double {
            // Each stage lines up more distant repeats, over a range the
            // stage before has made safe.
            var at = coarse
            var reach = 0.5 / (high - low)
            for m in multiples {
                let grid = min(reach / 4, 0.1 / ((high - low) * Double(m)))
                let steps = Int((reach / grid).rounded(.up))
                let values = (-steps ... steps).map {
                    match(spectrum, rate: rate, delay: (at + Double($0) * grid) * Double(m), low: low, high: high).power
                }
                let pick = values.indices.max { values[$0] < values[$1] }!
                var between = 0.0
                if pick > 0, pick < values.count - 1 {
                    let before = values[pick - 1], after = values[pick + 1], bend = before - 2 * values[pick] + after
                    if bend < 0 { between = 0.5 * (before - after) / bend }
                }
                at += (Double(pick - steps) + between) * grid
                reach = max(0.7 / ((high - low) * Double(m)), grid)
            }
            return at
        }
        let period = best(low, high)
        let quarter = (high - low) / 4
        let parts = (0 ..< 4).map { best(low + Double($0) * quarter, low + Double($0 + 1) * quarter) }
        let mean = parts.reduce(0, +) / 4
        let spread = (parts.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 3).squareRoot()
        // Four estimates can agree by luck: never claim better than a
        // hundredth of the time resolution.
        return MeasuredValue(period, uncertainty: max(spread / 2, 0.01 / (high - low)), unit: .seconds)
    }

    /// The spectrum of repeats added together: one line for each multiple
    /// `from ... to` of the repetition rate, `start` in channel samples.
    static func lines(_ channel: Channel, start: Double, period: Double, repeats: Int, shift: Double, from: Int, to: Int,
                      alternate: Bool = false, taper: Bool = true) -> [Complex] {
        var points = 64
        while Double(points) < period * channel.sampleRate { points *= 2 }
        guard to - from < points, let fft = dsp_fft_create(Int32(points)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        var sum = [Float](repeating: 0, count: 2 * points)
        channel.samples.withUnsafeBufferPointer {
            dsp_repeat_fold($0.baseAddress, channel.count, start, period * channel.sampleRate, Int32(repeats),
                            shift / channel.sampleRate, alternate ? 1 : 0, taper ? 1 : 0, Int32(points), &sum)
        }
        sum.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        return (from ... to).map { k in
            let bin = k < 0 ? k + points : k
            return Complex(re: Double(sum[2 * bin]) / Double(points), im: Double(sum[2 * bin + 1]) / Double(points))
        }
    }

    /// The run of lines above the noise that best covers `near`, where the
    /// repeats were found. Other signals in the box may be far stronger.
    static func occupied(_ power: [Double], noise: Double, near: ClosedRange<Int>) -> ClosedRange<Int>? {
        // Paths fade single lines, and one carrier may tower over the rest,
        // so work on a running median. A wider gap may be a deep fade.
        let reach = max(min(power.count / 20, 12), 3)
        let smooth = power.indices.map { i -> Double in
            let around = power[max(i - reach, 0) ... min(i + reach, power.count - 1)].sorted()
            return max(around[around.count / 2] / 0.693_147 - noise, 0)
        }
        // The signal may cover only half of where it was found.
        let gap = max(3 * reach, near.count / 6)
        let sorted = smooth[near].sorted()
        let strong = sorted[Int(0.7 * Double(sorted.count - 1))]
        let level = max(strong / 4, min(0.6 * noise, strong / 2))
        guard level > 0 else { return nil }
        var best: ClosedRange<Int>?
        var most = 0
        var low: Int?, high = 0
        func close() {
            guard let from = low, high - from >= 9 else { return }
            let shared = min(high, near.upperBound) - max(from, near.lowerBound)
            if shared > most { most = shared; best = from ... high }
        }
        for i in smooth.indices where smooth[i] >= level {
            if low != nil, i - high > gap { close(); low = nil }
            if low == nil { low = i }
            high = i
        }
        close()
        return best
    }

    /// Tests whether one repeat is a straight sweep: undoing the right sweep
    /// rate gathers the whole repeat into one short pulse for each path.
    static func sweep(_ lines: [Complex], step: Double, width: Double, period: Double)
        -> (sweep: RepeatFinding.Sweep, firstArrival: Double)? {
        // The work grows with the square of this.
        guard lines.count <= 5_000 else { return nil }
        var size = 64
        while size < 4 * lines.count { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        let packed = lines.flatMap { [Float($0.re), Float($0.im)] }
        var shape = [Float](repeating: 0, count: size)
        func gathered(_ inverseRate: Double) -> Double {
            dsp_repeat_unsweep(fft, packed, Int32(lines.count), step, inverseRate, &shape)
        }
        // The slowest sweep that fits fills the period.
        let fullest = period / width
        let grid = 1 / (Double.pi * width * width)
        var scores: [(at: Double, score: Double)] = []
        var at = 0.03 * fullest
        while at <= 1.15 * fullest {
            scores.append((at, gathered(at)))
            scores.append((-at, gathered(-at)))
            at += grid
        }
        guard let best = scores.max(by: { $0.score < $1.score }) else { return nil }
        let ordinary = scores.map(\.score).sorted()[scores.count / 2]
        guard best.score > 2 * ordinary, best.score > 5 else { return nil }
        let near = scores.filter { $0.at * best.at > 0 && $0.score > 0.7 * best.score && abs($0.at - best.at) < 0.1 * fullest }
        let spread = max((near.map(\.at).max()! - near.map(\.at).min()!) / 4, grid / 2)
        let rate = 1 / best.at

        _ = gathered(best.at)
        let floor = Double(shape.sorted()[size / 2])
        let top = Double(shape.max()!)
        // One path is as wide as size / lines points.
        let apart = max(2 * size / lines.count, 1)
        var left = shape, delays: [Double] = []
        while delays.count < 8, let i = left.indices.max(by: { left[$0] < left[$1] }), Double(left[i]) > max(top / 5, 12 * floor) {
            delays.append(Double(i) / Double(size) * period)
            for d in -apart ... apart { left[(i + d + size) % size] = 0 }
        }
        let ordered = Self.fromFirst(delays, period: period)
        return (RepeatFinding.Sweep(
            rate: MeasuredValue(rate, uncertainty: abs(rate) * spread / abs(best.at), unit: .hertzPerSecond),
            duty: min(width * abs(best.at) / period, 1), arrivals: ordered.delays), ordered.first)
    }

    /// Delays are only known within one period, so the first arrival is the
    /// one after the longest empty stretch.
    static func fromFirst(_ delays: [Double], period: Double) -> (first: Double, delays: [Double]) {
        let sorted = delays.sorted()
        guard sorted.count > 1 else { return (sorted.first ?? 0, sorted.map { _ in 0 }) }
        var first = 0, longest = -1.0
        for i in sorted.indices {
            let before = i == 0 ? sorted[sorted.count - 1] - period : sorted[i - 1]
            if sorted[i] - before > longest { longest = sorted[i] - before; first = i }
        }
        return (sorted[first], sorted.map { ($0 - sorted[first] + period).truncatingRemainder(dividingBy: period) }.sorted())
    }

    /// One period of the added-up waveform.
    static func waveform(_ lines: [Complex], period: Double, width: Double) -> (samples: [Float], rate: Double) {
        var size = 64
        while size < 2 * lines.count { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return ([], 0) }
        defer { dsp_fft_destroy(fft) }
        var work = [Float](repeating: 0, count: 2 * size)
        for (i, line) in lines.enumerated() {
            let k = (i - lines.count / 2 + size) % size
            work[2 * k] = Float(line.re)
            work[2 * k + 1] = Float(-line.im)
        }
        work.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        for i in 0 ..< size { work[2 * i + 1] = -work[2 * i + 1] }
        return (work, Double(size) / period)
    }

    /// Follows the added-up waveform through all the samples to where it
    /// starts and stops.
    private func extent(_ channel: Channel, window: Candidate, sum: Sum) -> (from: Int, to: Int, step: Int) {
        let rate = channel.sampleRate, period = sum.period.value, lines = sum.lines, firstFrequency = sum.firstFrequency
        let all = (window.first, window.first + window.count)
        // Eight looks per period: fine enough to place the ends, long enough
        // to rise above the noise once a few are summed.
        let block = max(Int(period * rate / 8), 1)
        let blocks = channel.count / block
        var turns = [Complex](repeating: Complex(re: 0, im: 0), count: blocks)
        // The model at sample n is the sum over lines; made once per period
        // and stepped, since it repeats.
        var size = 64
        while size < 4 * lines.count { size *= 2 }
        guard blocks > 0, let fft = dsp_fft_create(Int32(size)) else { return (all.0, all.1, block) }
        defer { dsp_fft_destroy(fft) }
        var model = [Float](repeating: 0, count: 2 * size)
        for (i, line) in lines.enumerated() { model[2 * i] = Float(line.re); model[2 * i + 1] = Float(-line.im) }
        model.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        // model[j] is now the conjugate of the sum at time j / size of a
        // period, with the first line at 0 Hz.
        let perSample = Double(size) / (period * rate)
        let carrier = -2 * Double.pi * firstFrequency / rate
        for b in 0 ..< blocks {
            var re = 0.0, im = 0.0
            for i in (b * block) ..< ((b + 1) * block) {
                let n = Double(i - window.first)
                var place = (n * perSample).truncatingRemainder(dividingBy: Double(size))
                if place < 0 { place += Double(size) }
                let j = Int(place) % size, next = (j + 1) % size, part = place - place.rounded(.down)
                let mr = Double(model[2 * j]) * (1 - part) + Double(model[2 * next]) * part
                let mi = Double(model[2 * j + 1]) * (1 - part) + Double(model[2 * next + 1]) * part
                let c = cos(carrier * n), s = sin(carrier * n)
                let tr = mr * c - mi * s, ti = mr * s + mi * c
                let a = Double(channel.samples[2 * i]), q = Double(channel.samples[2 * i + 1])
                re += a * tr - q * ti
                im += a * ti + q * tr
            }
            turns[b] = Complex(re: re, im: im)
        }
        // Agreement with the model, each block judged against the phase of
        // the periods around it so a slow drift does no harm.
        let around = 16
        var agree = [Double](repeating: 0, count: blocks)
        for b in 0 ..< blocks {
            var re = 0.0, im = 0.0
            for d in -around ... around where d != 0 && turns.indices.contains(b + d) { re += turns[b + d].re; im += turns[b + d].im }
            let size = (re * re + im * im).squareRoot()
            if size > 0 { agree[b] = (turns[b].re * re + turns[b].im * im) / size }
        }
        let inside = min(window.first / block + 2, blocks - 1) ..< max(min(all.1 / block - 2, blocks), min(window.first / block + 3, blocks))
        let typical = agree[inside].sorted()[inside.count * 3 / 5]
        guard typical > 0 else { return (all.0, all.1, block) }
        return Self.steadyRun(agree, typical: typical, inside: inside, shortestPause: 6)
            .map { ($0.lowerBound * block, min($0.upperBound * block, channel.count), block) } ?? (all.0, all.1, block)
    }

    /// The longest run of `values`, reaching into `inside`, that keeps near `typical`, allowing for
    /// their scatter. A dip deeper than noise makes is a pause between two
    /// bursts, and ends the run.
    static func steadyRun(_ values: [Double], typical: Double, inside: Range<Int>, shortestPause: Double) -> Range<Int>? {
        // How much single values scatter, from the middle half.
        let scatter = values[inside].map { abs($0 - typical) }.sorted()[inside.count / 2] / 0.674 / typical
        let pause = shortestPause / 2 + scatter * scatter * log(Double(max(values.count, 2)))
        // No single value, such as one with a click in it, decides.
        let reach = max(3 * scatter, 1)
        var best = 0.0, from = 0, to = 0, total = 0.0, peak = 0.0, start = 0, top = 0
        func keep() {
            if peak > best, start < inside.upperBound, top > inside.lowerBound { best = peak; from = start; to = top }
        }
        for (b, value) in values.enumerated() {
            total += min(max(value / typical, 1 - reach), 1 + reach) - 0.5
            if total > peak { peak = total; top = b + 1 }
            if total <= 0 || total < peak - pause {
                keep()
                total = 0
                peak = 0
                start = b + 1
                top = b + 1
            }
        }
        keep()
        return to > from ? from ..< to : nil
    }

    /// Looks at each sweep on its own to find the first and the last.
    /// Unlike the sum, this does not mind paths that drift apart in phase
    /// over a long burst.
    private func sweeps(_ channel: Channel, sum: Sum, shape: RepeatFinding.Sweep, inverseRate: Double, firstArrival: Double,
                        around: ClosedRange<Double>) -> (start: Double, end: Double) {
        let rate = channel.sampleRate, period = sum.period.value, step = 1 / period
        var size = 64
        while size < 4 * sum.lines.count { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return (around.lowerBound, around.upperBound) }
        defer { dsp_fft_destroy(fft) }
        // A sweep crosses the middle of its band half its length after it
        // began, and that crossing is what an arrival time is.
        let phase = Double(sum.origin) / rate + firstArrival - 0.5 * period
        // Paths that drift apart can hide part of a burst from `extent`, so
        // look through all the samples.
        let first = Int((-phase / period).rounded(.up)), last = Int(((Double(channel.count) / rate - phase) / period).rounded(.down)) - 1
        // Everything from just before the first arrival to just after the
        // last, as places in one repeat.
        let guardTime = min(2 / (sum.upper - sum.lower) * 2, period / 8)
        let spread = min((shape.arrivals.last ?? 0) + 2 * guardTime, 0.6 * period)
        let from = Int((0.5 * period - guardTime) / period * Double(size)), width = max(Int(spread / period * Double(size)), 1)
        let firstLine = Int(((sum.lower * period) + 0.5).rounded())
        var shapePower = [Float](repeating: 0, count: size)
        let indices = Array(first ... max(last, first))
        let levels = indices.map { k -> Double in
            let begin = (phase + Double(k) * period) * rate
            guard begin >= 0, begin + period * rate <= Double(channel.count) else { return 0 }
            let shift = sum.firstFrequency - Double(firstLine) * step
            let lines = Self.lines(channel, start: begin, period: period, repeats: 1, shift: shift, from: firstLine,
                                   to: firstLine + sum.lines.count - 1, taper: false)
            guard lines.count == sum.lines.count else { return 0 }
            _ = dsp_repeat_unsweep(fft, lines.flatMap { [Float($0.re), Float($0.im)] }, Int32(lines.count), step, inverseRate, &shapePower)
            var inside = 0.0, all = 0.0
            for i in 0 ..< size { all += Double(shapePower[i]) }
            for i in 0 ..< width { inside += Double(shapePower[(from + i) % size]) }
            let outside = (all - inside) / Double(size - width)
            return outside > 0 ? inside / Double(width) / outside - 1 : 0
        }
        let burst = indices.indices.filter {
            let middle = phase + (Double(indices[$0]) + 0.5) * period
            return middle > around.lowerBound + period && middle < around.upperBound - period
        }
        guard let low = burst.first, let high = burst.last, high > low else { return (around.lowerBound, around.upperBound) }
        let typical = levels[low ... high].sorted()[(high - low + 1) / 2]
        guard typical > 0, let run = Self.steadyRun(levels, typical: typical, inside: low ..< (high + 1), shortestPause: 2)
        else { return (around.lowerBound, around.upperBound) }
        return (phase + Double(indices[run.lowerBound]) * period, phase + Double(indices[run.upperBound - 1] + 1) * period)
    }
}
