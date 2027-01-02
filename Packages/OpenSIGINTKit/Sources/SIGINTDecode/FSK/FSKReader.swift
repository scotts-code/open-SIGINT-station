// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// A two-tone signal read into bits, whatever they mean.
public struct FSKReading: Sendable, Equatable {
    /// The two tones, hertz from the center of the samples.
    public var upperHz: Double
    public var lowerHz: Double
    /// Bits a second, as measured.
    public var baud: Double
    /// Speed of the clock on which the tone changes, when that is not the
    /// speed of the bits: 75 for 50 baud data sent by a 75 baud modem.
    public var clockBaud: Double?
    /// Start of the first bit, seconds.
    public var start: Double
    /// One value a bit, from -1 to 1: above zero for the upper tone, and
    /// near zero for a bit that noise or fading hides.
    public var bits: [Double]
    /// Mean power of the two tones, and noise per hertz.
    var power: Double
    var noiseDensity: Double

    /// Each tone was measured by itself.
    var isApart = true

    public var shiftHz: Double { upperHz - lowerHz }
    public var centerHz: Double { (upperHz + lowerHz) / 2 }
    /// Mean of how sure the bits are, 0 to 1.
    public var clarity: Double { bits.isEmpty ? 0 : bits.reduce(0) { $0 + abs($1) } / Double(bits.count) }
    func moved(by hz: Double) -> FSKReading {
        var out = self
        out.upperHz += hz
        out.lowerHz += hz
        return out
    }
    public func time(ofBit i: Int) -> Double { start + Double(i) / baud }
    /// In 2500 Hz, as the other modes report it.
    var snrDB: Double { 10 * log10(max(power, 1e-30) / max(noiseDensity * 2_500, 1e-30)) }

    /// Below this a bit is shown as unknown.
    public static let least = 0.35
}

/// Finds two-tone signals of any shift and speed, and reads their bits.
///
/// Two ways, because a signal whose tones are far apart for its speed and one
/// whose tones run together look different. Far apart, each tone is a peak of
/// its own, and is measured by itself, so that fading may take either one.
/// Close together, the signal is one hump, and its frequency is followed.
struct FSKReader {
    /// Speeds read, bits a second.
    static let slowest = 20.0, fastest = 20_000.0
    /// Least shift for tones that stand apart, hertz.
    static let leastShift = 40.0
    /// Fewest bits worth calling a signal.
    static let fewest = 60
    /// Bits read at most from one signal.
    static let most = 40_000
    /// How the two tones must go together: in one signal each is there when
    /// the other is not. Faded fleet broadcasts give -0.56, and two signals
    /// beside each other, such as Morse or voice, no less than -0.3.
    static let taking = -0.42
    /// Least mean certainty of the bits. Noise alone reaches about 0.45.
    static let clear = 0.62

    let iq: [Float]
    let sampleRate: Double
    let lower: Double
    let upper: Double

    private var noiseDensity: Double {
        AveragedSpectrum(iq, sampleRate: sampleRate, from: lower, to: upper).map { $0.floor } ?? 1e-30
    }

    /// The signals, clearest first.
    /// - Parameters:
    ///   - limit: most signals returned.
    ///   - known: a signal read here a moment ago. While it is still there, it
    ///     is the only one returned, without searching.
    func signals(limit: Int, known: FSKReading? = nil) -> [FSKReading] {
        if let known, known.isApart {
            let pair = Pair(upper: known.upperHz, lower: known.lowerHz, power: 0, noiseDensity: noiseDensity, half: known.baud, least: known.baud)
            if let reading = apart(pair, baud: known.clockBaud ?? known.baud) { return [reading] }
        }
        // Several pairs of peaks may belong to one signal, or to none: the
        // pair that changes tone to the clearest clock is the real one.
        var clocked: [(pair: Pair, line: FSKClock.Line)] = []
        for pair in pairs().prefix(limit == 1 ? 10 : 16) {
            // Nothing weaker is the real one where a clear clock was found.
            if clocked.contains(where: { $0.line.strength > 300 && $0.pair.power > 3 * pair.power && $0.pair.lower < pair.upper && $0.pair.upper > pair.lower }) { continue }
            if let line = clock(pair) { clocked.append((pair, line)) }
        }
        var out: [FSKReading] = [], tries = 0
        func overlaps(_ lo: Double, _ hi: Double) -> Bool {
            out.contains { r in
                let edge = 0.6 * r.baud
                return hi > r.lowerHz - edge && lo < r.upperHz + edge
            }
        }
        for (pair, line) in clocked.sorted(by: { $0.line.strength > $1.line.strength }) where out.count < limit && tries < 12 {
            if overlaps(pair.lower, pair.upper) { continue }
            tries += 1
            if let reading = apart(pair, baud: line.baud) { out.append(reading) }
        }
        for hump in humps().prefix(3) where out.count < limit && !overlaps(hump.lowerBound, hump.upperBound) {
            if let reading = together(hump) { out.append(reading) }
        }
        return out
    }

    // MARK: Tones apart

    struct Pair: Equatable {
        var upper: Double
        var lower: Double
        var power: Double
        var noiseDensity: Double
        /// Half the widths over which the spectrum was smoothed and showed
        /// the pair, least and most.
        var half: Double
        var least: Double
    }

    /// Pairs of peaks that may be the two tones of a signal, strongest first.
    /// Keying spreads a tone over about its speed in hertz, which is not
    /// known, so the spectrum is smoothed by several widths.
    func pairs() -> [Pair] {
        guard let spectrum = AveragedSpectrum(iq, sampleRate: sampleRate, from: lower, to: upper) else { return [] }
        let density = spectrum.density, bin = spectrum.bin
        var sums = [0.0]
        for d in density { sums.append(sums[sums.count - 1] + d) }
        let floor = spectrum.floor
        var out: [Pair] = []
        var half = max(12, 1.5 * bin)
        while 5 * half < upper - lower {
            defer { half *= 2.5 }
            let reach = max(1, Int(half / bin)), apart = max(1, Int(2 * half / bin))
            let smooth = density.indices.map { i -> Double in
                let a = max(0, i - reach), b = min(density.count, i + reach + 1)
                return (sums[b] - sums[a]) / Double(b - a)
            }
            let factor = 1.25 + 2.5 / (Double(spectrum.pieces) * Double(2 * reach + 1) / 2).squareRoot()
            var peaks: [(hz: Double, power: Double)] = []
            for i in smooth.indices where smooth[i] > factor * floor {
                let near = max(0, i - apart) ... min(smooth.count - 1, i + apart)
                guard !near.contains(where: { smooth[$0] > smooth[i] || (smooth[$0] == smooth[i] && $0 < i) }) else { continue }
                peaks.append((Double(spectrum.first + i) * bin, smooth[i] - floor))
            }
            peaks = Array(peaks.sorted { $0.power > $1.power }.prefix(12))
            for a in peaks {
                for b in peaks where a.hz - b.hz >= max(Self.leastShift, 2.5 * half) && a.hz - b.hz < 60 * half {
                    // Tones of one signal fade apart, but not without end.
                    guard max(a.power, b.power) < 300 * min(a.power, b.power) else { continue }
                    out.append(Pair(upper: a.hz, lower: b.hz, power: (a.power * b.power).squareRoot() * half, noiseDensity: floor, half: half, least: half))
                }
            }
        }
        // The same pair seen with another smoothing says only how wide its tones may be.
        var kept: [Pair] = []
        for p in out.sorted(by: { $0.power > $1.power }) {
            if let i = kept.firstIndex(where: { abs($0.upper - p.upper) < p.half && abs($0.lower - p.lower) < p.half }) {
                kept[i].half = max(kept[i].half, p.half)
                kept[i].least = min(kept[i].least, p.least)
            } else {
                kept.append(p)
            }
        }
        return kept
    }

    /// The pair's signal around 0 Hz, and its sample rate.
    private func base(upper high: Double, lower low: Double, baud: Double = 0) -> (iq: [Float], rate: Double) {
        // Some ten samples a bit keep one tone out of the other's sum.
        let shift = high - low, rate = max(2.5 * shift + 4 * min(shift, 300), 10 * baud)
        return (Resampler.baseband(iq, sampleRate: sampleRate, shiftHz: (high + low) / 2, outputRate: rate), rate)
    }

    private static func track(_ reader: RTTYReader) -> FSKTrack {
        FSKTrack(values: reader.evidence.map { -tanh($0 / 4) }, rate: reader.baud * Double(RTTYReader.steps))
    }

    /// The speed at which a pair changes tone; nil when there is none.
    private func clock(_ pair: Pair) -> FSKClock.Line? {
        let shift = pair.upper - pair.lower, (base, rate) = base(upper: pair.upper, lower: pair.lower)
        func read(_ baud: Double) -> RTTYReader? {
            // Some thousand bits show the clock as well as more would.
            let n = base.count / 2, used = min(n, Int(4_000 * rate / baud)), from = (n - used) / 2
            let part = used < n ? Array(base[2 * from ..< 2 * (from + used)]) : base
            return RTTYReader(iq: part, sampleRate: rate, shiftHz: shift, baud: baud, noiseDensity: pair.noiseDensity, rounds: 1)
        }
        // A guess within about 1.5 times the speed shows the clock best, and
        // nearer guesses always beat its multiples.
        var guess = min(shift / 1.2, Self.fastest), best: FSKClock.Line?
        // The smoothing that found the tones says roughly how fast they change.
        while guess > max(Self.slowest / 1.5, pair.least / 4) {
            defer { guess /= 1.8 }
            guard guess < 12 * pair.half, let reader = read(guess) else { continue }
            let found = FSKClock.lines(Self.track(reader), from: max(Self.slowest, guess / 3), to: min(Self.fastest, 3 * guess, shift / 0.9))
            if let line = found.first, line.strength > (best?.strength ?? FSKClock.clear) { best = line }
        }
        if let line = best, 4 * line.baud < shift / 0.9,
           let reader = read(4 * line.baud), FSKClock.isThird(Self.track(reader), baud: line.baud) { best?.baud *= 3 }
        return best
    }

    private func apart(_ pair: Pair, baud: Double) -> FSKReading? {
        var high = pair.upper, low = pair.lower, baud = baud
        // Again when the tones turn out to lie elsewhere.
        for round in 0 ..< 5 {
            let shift = high - low
            guard shift >= 0.8 * Self.leastShift else { return nil }
            let (base, rate) = base(upper: high, lower: low, baud: baud)
            func read() -> RTTYReader? { RTTYReader(iq: base, sampleRate: rate, shiftHz: shift, baud: baud, noiseDensity: pair.noiseDensity) }
            guard var reader = read() else { return nil }
            let correction = reader.correction, most = max(abs(correction.upper), abs(correction.lower))
            if round < 2, most > 0.03 * baud {
                high += correction.upper
                low += correction.lower
                continue
            }
            guard let line = FSKClock.refine(Self.track(reader), near: baud), line.strength > FSKClock.clear else { return nil }
            baud = line.baud
            reader = read() ?? reader
            var clockBaud: Double?
            if FSKClock.carriesTwoInThree(Self.track(reader), baud: baud) {
                clockBaud = baud
                baud *= 2.0 / 3
                reader = read() ?? reader
            }
            guard let cut = Self.slice(Self.track(reader).values, by: reader.evidence, steps: RTTYReader.steps, baud: baud) else { return nil }
            let middles = Array(stride(from: cut.first, to: cut.steps.upperBound, by: RTTYReader.steps)), shared = reader.sharing(middles)
            let exact = reader.correction(middles)
            if round < 4, max(abs(exact.upper), abs(exact.lower)) > 0.01 * baud {
                // Close tones pull the peaks of their spectrum together.
                high += exact.upper
                low += exact.lower
                baud = clockBaud ?? baud
                continue
            }
            guard cut.clarity > Self.clear, cut.bits.count >= Self.fewest, shared.single > 0.75, shared.upper > 0.1, shared.upper < 0.9,
                  reader.together(middles) < Self.taking else { return nil }
            let level = zip(reader.upperLevel, reader.lowerLevel).reduce(0) { $0 + ($1.0 + $1.1) / 2 } / Double(max(1, reader.upperLevel.count))
            return FSKReading(upperHz: high + exact.upper, lowerHz: low + exact.lower, baud: baud, clockBaud: clockBaud, start: cut.start,
                              bits: cut.bits, power: level, noiseDensity: pair.noiseDensity)
        }
        return nil
    }

    /// The bits of the clearest stretch, at the phase where they are
    /// clearest, and the steps they span. A signal may start and end in the samples.
    /// - Parameter evidence: what tells how clear a place is, when the values are held to 1.
    static func slice(_ values: [Double], by evidence: [Double]? = nil, steps: Int, baud: Double) -> (bits: [Double], start: Double, clarity: Double, first: Int, steps: Range<Int>)? {
        guard values.count > 8 * steps else { return nil }
        let evidence = evidence ?? values
        func bits(_ range: Range<Int>) -> (first: Int, bits: [Double]) {
            var sums = [Double](repeating: 0, count: steps)
            for i in range { sums[i % steps] += abs(evidence[i]) }
            let phase = sums.indices.max { sums[$0] < sums[$1] } ?? 0
            let first = range.lowerBound + (phase - range.lowerBound % steps + steps) % steps
            return (first, stride(from: first, to: range.upperBound, by: steps).map { values[$0] })
        }
        var range = 0 ..< values.count
        for _ in 0 ..< 2 {
            let all = bits(range)
            // Noise alone reaches about 0.45, so the sum above this is most over the signal.
            var sum = 0.0, from = 0, best = (sum: 0.0, range: 0 ..< 0)
            for (i, b) in all.bits.enumerated() {
                sum += abs(b) - 0.55
                if sum <= 0 { (sum, from) = (0, i + 1) } else if sum > best.sum { best = (sum, from ..< i + 1) }
            }
            guard best.range.count >= fewest else { return nil }
            // A few unclear bits at either end belong to the whole when it is nearly all.
            let whole = best.range.count + 8 >= all.bits.count
            let a = whole ? range.lowerBound : max(range.lowerBound, all.first + best.range.lowerBound * steps - steps / 2)
            let b = whole ? range.upperBound : min(range.upperBound, all.first + best.range.upperBound * steps - steps / 2)
            range = a ..< min(b, a + most * steps)
        }
        let all = bits(range)
        guard !all.bits.isEmpty else { return nil }
        return (all.bits, Double(all.first) / Double(steps) / baud, all.bits.reduce(0) { $0 + abs($1) } / Double(all.bits.count), all.first, range)
    }

    // MARK: Tones together

    /// Stretches of the spectrum that stand out, strongest first.
    func humps() -> [ClosedRange<Double>] {
        guard let spectrum = AveragedSpectrum(iq, sampleRate: sampleRate, from: lower, to: upper) else { return [] }
        let density = spectrum.density, bin = spectrum.bin, floor = spectrum.floor
        let reach = max(1, Int((upper - lower) / 200 / bin))
        var sums = [0.0]
        for d in density { sums.append(sums[sums.count - 1] + d) }
        let smooth = density.indices.map { i -> Double in
            let a = max(0, i - reach), b = min(density.count, i + reach + 1)
            return (sums[b] - sums[a]) / Double(b - a)
        }
        var out: [(ClosedRange<Double>, Double)] = [], i = 0
        while i < smooth.count {
            guard smooth[i] > 4 * floor else { i += 1; continue }
            var j = i, power = 0.0, gap = 0
            while j < smooth.count, gap <= 2 * reach {
                gap = smooth[j] > 4 * floor ? 0 : gap + 1
                power += smooth[j] - floor
                j += 1
            }
            let end = j - gap
            // The part that holds nearly all of its power.
            var a = i, b = end - 1, left = 0.0, right = 0.0
            while a < b, left + max(0, density[a] - floor) < 0.005 * power { left += max(0, density[a] - floor); a += 1 }
            while b > a, right + max(0, density[b] - floor) < 0.005 * power { right += max(0, density[b] - floor); b -= 1 }
            if Double(b - a) * bin > 1.5 * Self.leastShift {
                out.append((Double(spectrum.first + a) * bin ... Double(spectrum.first + b) * bin, power))
            }
            i = j
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func together(_ hump: ClosedRange<Double>) -> FSKReading? {
        var width = hump.upperBound - hump.lowerBound, middle = (hump.lowerBound + hump.upperBound) / 2
        // Nearly all of the power may lie in less room than the bits need.
        guard var track = Discriminator(self, middle: middle, width: 1.8 * width) else { return nil }
        var best: FSKClock.Line?, guess = min(1.7 * width, Self.fastest)
        while guess > max(Self.slowest, width / 12) {
            defer { guess /= 1.8 }
            guard let t = track.read(guess) else { continue }
            let found = FSKClock.lines(FSKTrack(values: t.values, rate: guess * Double(RTTYReader.steps)), from: guess / 3, to: min(3 * guess, 3 * width))
            if let line = found.first, line.strength > (best?.strength ?? FSKClock.clear) { best = line }
        }
        guard let found = best, var t = track.read(found.baud) else { return nil }
        // Again with no more noise than the signal needs room for.
        middle += (t.upper + t.lower) / 2
        width = min(3 * width, t.upper - t.lower + 1.8 * found.baud)
        guard let tight = Discriminator(self, middle: middle, width: width), let again = tight.read(found.baud),
              let line = FSKClock.refine(FSKTrack(values: again.values, rate: found.baud * Double(RTTYReader.steps)), near: found.baud) else { return nil }
        track = tight
        t = track.read(line.baud) ?? again
        guard let cut = Self.slice(t.values, steps: RTTYReader.steps, baud: line.baud), cut.bits.count >= Self.fewest else { return nil }
        // At the middle of its bits a two-tone signal rests on two values.
        let high = cut.bits.filter { $0 > 0 }, low = cut.bits.filter { $0 <= 0 }
        guard Double(min(high.count, low.count)) > 0.1 * Double(cut.bits.count) else { return nil }
        func spread(_ x: [Double]) -> Double {
            let m = x.reduce(0, +) / Double(x.count)
            return (x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count)).squareRoot()
        }
        let level = track.level(from: cut.start, to: cut.start + Double(cut.bits.count) / line.baud, baud: line.baud)
        // The level of FSK is steady. Voice and many-tone signals vary, and
        // changes of phase instead of tone take it down with them.
        guard cut.clarity > 0.7, spread(high) < 0.35, spread(low) < 0.35, level.uneven < 0.5, level.dip < 0.2 else { return nil }
        // The tones, from the bits between others like them.
        var sums = (0.0, 0.0), counts = (0.0, 0.0)
        for i in cut.bits.indices.dropFirst().dropLast() where cut.bits[i] * cut.bits[i - 1] > 0 && cut.bits[i] * cut.bits[i + 1] > 0 {
            let hz = t.hertz[cut.first + i * RTTYReader.steps]
            if hz.isNaN { continue }
            if cut.bits[i] > 0 { sums.0 += hz; counts.0 += 1 } else { sums.1 += hz; counts.1 += 1 }
        }
        let up = counts.0 > 7 ? sums.0 / counts.0 : t.upper, down = counts.1 > 7 ? sums.1 / counts.1 : t.lower
        let density = noiseDensity
        return FSKReading(upperHz: middle + up, lowerHz: middle + down, baud: line.baud, start: cut.start, bits: cut.bits,
                          power: max(level.power - density * width, 0), noiseDensity: density, isApart: false)
    }

    /// The frequency of one signal over time.
    private struct Discriminator {
        let rate: Double
        /// Phase so far, in turns, and the power of each sample.
        private let turns: [Double], powers: [Double]

        init?(_ reader: FSKReader, middle: Double, width: Double) {
            // The resampler keeps 0.8 of the rate, and then more samples
            // show the changes better without letting noise in.
            let narrow = 1.25 * width
            rate = 4 * narrow
            let base = Resampler.baseband(Resampler.baseband(reader.iq, sampleRate: reader.sampleRate, shiftHz: middle, outputRate: narrow),
                                          sampleRate: narrow, shiftHz: 0, outputRate: rate)
            let n = base.count / 2
            guard n > 64 else { return nil }
            powers = (0 ..< n).map { Double(base[2 * $0] * base[2 * $0] + base[2 * $0 + 1] * base[2 * $0 + 1]) }
            var turns = [Double](repeating: 0, count: n + 1)
            dsp_twotone_turns(base, Int32(n), &turns)
            self.turns = turns
        }

        /// The mean frequency over one bit at each step, -1 to 1 between the two levels, and the levels.
        func read(_ baud: Double) -> (hertz: [Double], values: [Double], upper: Double, lower: Double)? {
            let steps = RTTYReader.steps, step = rate / baud / Double(steps), span = rate / baud
            let count = Int((Double(powers.count) - span) / step)
            guard count > 8 * steps else { return nil }
            func at(_ t: Double) -> Double {
                let i = min(powers.count - 1, Int(t)), f = t - Double(i)
                return turns[i] + f * (turns[i + 1] - turns[i])
            }
            var sums = [0.0]
            for p in powers { sums.append(sums[sums.count - 1] + p) }
            let level = (0 ..< count).map { sums[min(powers.count, Int(Double($0) * step + span) + 1)] - sums[Int(Double($0) * step)] }
            // Between bursts there is only noise, which has a frequency too.
            let least = 0.15 * level.sorted()[Int(0.95 * Double(count))]
            let hz = (0 ..< count).map { level[$0] < least ? Double.nan : (at(Double($0) * step + span) - at(Double($0) * step)) * baud }
            // The two levels: where the frequency stays most, either side of the middle.
            let ordered = hz.filter { !$0.isNaN }.sorted(), all = Double(ordered.count)
            guard ordered.count > 8 * steps else { return nil }
            func rest(_ from: Double, _ to: Double) -> Double {
                let part = ordered[Int(from * all) ..< max(Int(to * all), Int(from * all) + 1)]
                return part.reduce(0, +) / Double(part.count)
            }
            var middle = (rest(0.05, 0.15) + rest(0.85, 0.95)) / 2, high = 0.0, low = 0.0
            for _ in 0 ..< 3 {
                let up = ordered.firstIndex { $0 > middle } ?? ordered.count
                let share = Double(up) / all
                guard share > 0.1, share < 0.9 else { return nil }
                // The outer half of each side; the inner half is on its way across.
                (high, low) = (rest(share + 0.5 * (1 - share), 1 - 0.05 * (1 - share)), rest(0.05 * share, 0.5 * share))
                middle = (high + low) / 2
            }
            guard high > low else { return nil }
            return (hz, hz.map { $0.isNaN ? 0 : max(-1, min(1, ($0 - middle) / (0.5 * (high - low)))) }, high, low)
        }

        /// The mean power between two times, its mean square change over its
        /// square, and how far it dips once a bit, as a share of it.
        func level(from: Double, to: Double, baud: Double) -> (power: Double, uneven: Double, dip: Double) {
            let range = max(0, Int(from * rate)) ..< max(1, min(powers.count, Int(to * rate)))
            let mean = powers[range].reduce(0, +) / Double(range.count)
            guard mean > 0 else { return (0, .infinity, .infinity) }
            var sums = [Double](repeating: 0, count: 8), counts = sums, square = 0.0
            for i in range {
                let phase = (Double(i) * baud / rate).truncatingRemainder(dividingBy: 1)
                sums[Int(8 * phase)] += powers[i]
                counts[Int(8 * phase)] += 1
                square += (powers[i] - mean) * (powers[i] - mean)
            }
            let means = zip(sums, counts).map { $0 / max(1, $1) }
            return (mean, square / Double(range.count) / (mean * mean), ((means.max() ?? 0) - (means.min() ?? 0)) / mean)
        }
    }
}
