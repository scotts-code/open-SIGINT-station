// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// One picture while it is received: finds the lines by their sync pulses and
/// turns tones into brightness.
///
/// The signal is held with 1900 Hz of audio at 0 Hz and higher audio always
/// upward, 12,000 samples a second.
final class SSTVPicture {
    static let rate = SSTVFrontEnd.rate
    static let turn = 2 * Double.pi / rate
    /// Samples between two values of `pulses`.
    static let hop = 6

    let mode: SSTVMode
    /// Where 1900 Hz lies in the band given, hertz, and which way audio goes.
    let leaderHz: Double
    let sense: Double
    let late: Bool
    let number: Int
    /// Index, in the receiver's samples, of `iq[0]`.
    let origin: Int

    private(set) var iq: [Float] = []
    private var stage: (held: [Float], start: Int, made: Int) = ([], 0, 0)
    /// How much of the power is the sync tone, every `hop` samples.
    private(set) var pulses: [Float] = []

    /// Middle of the first line's sync pulse, and samples per line.
    private(set) var first: Double
    private(set) var period: Double
    /// Small shifts of single lines, from the straight line.
    private var bends: [Double] = []
    private var isAligned = false
    private let slack: Double

    /// Values 0 to 255 (some beyond) for each scan of the mode, `width` a line.
    private var planes: [[Float]]
    /// Lines rendered so far.
    private(set) var rendered = 0
    private var renderedWith: (first: Double, period: Double) = (0, 0)
    private(set) var lastHeard = 0
    private(set) var heardLines = 0
    private(set) var snrDB: Double?
    /// Whether an even line of Robot 36 holds R-Y.
    private var evenIsRed = true
    var isFinished = false

    /// - Parameters:
    ///   - firstSync: middle of the first sync pulse, in the receiver's samples.
    ///   - slack: how far off it may be, in samples.
    init(mode: SSTVMode, leaderHz: Double, sense: Double, firstSync: Double, slack: Double, late: Bool, number: Int, period: Double? = nil) {
        self.mode = mode
        self.leaderHz = leaderHz
        self.sense = sense
        self.late = late
        self.number = number
        self.slack = slack
        origin = Int(firstSync) - Int((mode.firstSync + 0.06) * Self.rate)
        first = firstSync - Double(origin)
        self.period = period ?? mode.period * Self.rate
        planes = mode.scans.map { _ in [Float](repeating: 0, count: mode.width * mode.lines) }
    }

    // MARK: Samples

    private static let half = 60

    /// Next sample wanted, in the receiver's count.
    var next: Int { origin + stage.start + stage.held.count / 2 }

    /// Adds samples that follow on from `next`.
    func add(_ samples: ArraySlice<Float>) {
        stage.held += samples
        let count = stage.start + stage.held.count / 2 - Self.half - stage.made
        guard count > 0 else { return }
        var out = [Float](repeating: 0, count: 2 * count)
        let radians = Self.turn * leaderHz
        let phase = (Double(stage.start) * radians).truncatingRemainder(dividingBy: 2 * Double.pi)
        // 1000 to 2800 Hz of audio.
        dsp_sstv_resample(stage.held, Int32(stage.held.count / 2), phase, radians, 1_000 / Self.rate, Double(Self.half),
                          Double(stage.made - stage.start), 1, &out, Int32(count))
        if sense < 0 { for k in 0 ..< count { out[2 * k + 1] = -out[2 * k + 1] } }
        iq += out
        stage.made += count
        let need = stage.made - Self.half
        if need > stage.start {
            stage.held.removeFirst(2 * (need - stage.start))
            stage.start = need
        }
        addPulses()
    }

    private var syncWindow: Int { Int(mode.sync * Self.rate) }

    private func addPulses() {
        let window = syncWindow, from = pulses.count
        let steps = (iq.count / 2 - window) / Self.hop + 1 - from
        guard steps > 0 else { return }
        var tone = [Float](repeating: 0, count: steps), total = tone
        let radians = (SSTVTone.sync - SSTVTone.leader) * Self.turn, start = from * Self.hop
        iq.withUnsafeBufferPointer { p in
            dsp_sstv_tone(p.baseAddress! + 2 * start, Int32(iq.count / 2 - start), radians, Int32(window), Int32(Self.hop), Int32(steps), &tone, &total)
        }
        for s in 0 ..< steps { tone[s] = total[s] > 0 ? tone[s] / total[s] : 0 }
        pulses += tone
    }

    /// Place in `pulses` for a sync pulse with its middle at a sample.
    private func place(_ middle: Double) -> Double { (middle - Double(syncWindow) / 2) / Double(Self.hop) }

    private func pulse(_ x: Double) -> Double {
        guard x >= 0, x < Double(pulses.count - 1) else { return 0 }
        let i = Int(x), part = x - Double(i)
        return Double(pulses[i]) * (1 - part) + Double(pulses[i + 1]) * part
    }

    // MARK: Lines

    /// Middle of a line's sync pulse.
    func middle(_ line: Int) -> Double {
        first + Double(line) * period + (bends.isEmpty ? 0 : bends[min(line, bends.count - 1)])
    }

    /// Lines whose signal is all here.
    var linesHere: Int {
        let after = (mode.scans.map { $0.start + $0.length }.max() ?? 0) - mode.sync / 2 + 0.004
        return max(0, min(mode.lines, Int(((Double(iq.count / 2) - after * Self.rate - first) / period).rounded(.down)) + 1))
    }

    /// Fits the straight line through all sync pulses so far, then lets it bend a little.
    func align() {
        let lines = linesHere
        guard lines >= 4 else { return }
        bends = []
        let here = min(lines, max(lastHeard + 40, 8)), hop = Double(Self.hop)
        // At first the clock may be off by 0.15 %; later only a bit from the last fit.
        let before = (first, period)
        let wide = isAligned ? min(slack, 12) : slack, nominal = mode.period * Self.rate
        let reach = isAligned ? min(1.5e-3 * nominal, 24 / Double(here)) : min(1.5e-3 * nominal, 60 / Double(here) + 0.2)
        var (start, step) = (place(first), 0.0), startStep = 0.5, starts = Int(2 * wide / hop / startStep) + 1
        var periodStep = 0.7 / Double(here), periods = Int(2 * reach / hop / periodStep) + 1
        var from = start - wide / hop, fromPeriod = (isAligned ? period : nominal) / hop - reach / hop
        for round in 0 ..< 2 {
            _ = dsp_sstv_align(pulses, Int32(pulses.count), Int32(here), from, startStep, Int32(starts), fromPeriod, periodStep, Int32(periods), &start, &step)
            guard round == 0 else { break }
            (from, fromPeriod) = (start - startStep, step - periodStep)
            (startStep, periodStep, starts, periods) = (startStep / 8, periodStep / 8, 17, 17)
        }
        first = start * hop + Double(syncWindow) / 2
        period = step * hop
        if abs(first - before.0) > 200 { first = before.0 }
        isAligned = true
        bend(here)
    }

    /// Follows slow shifts (a changing path, a clock that drifts): the mean
    /// place of the pulses of 33 lines about each.
    private func bend(_ lines: Int) {
        guard lines >= 24 else { return }
        let around = 16, shifts = (-8 ... 8).map { 0.5 * Double($0) }
        let table = (0 ..< lines).map { line in shifts.map { pulse(place(middle(line)) + $0) } }
        var out: [Double] = []
        for line in 0 ..< lines {
            var sums = [Double](repeating: 0, count: shifts.count)
            for near in max(0, line - around) ... min(lines - 1, line + around) {
                let w = 1 - Double(abs(near - line)) / Double(around + 1)
                for i in sums.indices { sums[i] += w * table[near][i] }
            }
            let best = sums.indices.max { sums[$0] < sums[$1] } ?? 8
            var shift = 0.0
            if best > 0, best < sums.count - 1, sums[best] > 1.15 * sums[8] || abs(best - 8) <= 2 {
                let (a, b, c) = (sums[best - 1], sums[best], sums[best + 1])
                let curve = a - 2 * b + c
                shift = shifts[best] + (curve < 0 ? 0.25 * (a - c) / curve : 0)
            }
            out.append(shift * Double(Self.hop))
        }
        // Smooth, so that no line jumps.
        bends = out.indices.map { i in
            let near = max(0, i - 6) ... min(out.count - 1, i + 6)
            return near.reduce(0) { $0 + out[$1] } / Double(near.count)
        }
    }

    /// How far a line's sync pulse stands out from the rest of the line, 0 to 1.
    func evidence(_ line: Int) -> Double {
        let on = pulse(place(middle(line)))
        var off = 0.0
        for k in 1 ... 12 { off += pulse(place(middle(line) + period * (0.08 + 0.84 * Double(k - 1) / 11))) }
        return on - off / 12
    }

    /// Which lines have sync pulses, from nine lines about each.
    func heard(_ lines: Int) -> [Bool] {
        let each = (0 ..< lines).map(evidence)
        return each.indices.map { i in
            let near = max(0, i - 4) ... min(lines - 1, i + 4)
            return near.reduce(0) { $0 + each[$1] } / Double(near.count) > Self.leastEvidence
        }
    }

    /// Evidence from which a sync pulse counts as heard.
    static let leastEvidence = 0.16

    // MARK: Checks

    /// Share of the scans whose tones lie between black and white.
    func inRange(_ lines: Range<Int>) -> Double {
        var inside = 0, all = 0
        let step = 0.001 * Self.rate
        for line in lines {
            for scan in mode.scans {
                let count = Int(scan.length * 1_000) - 1
                var turns = [Float](repeating: 0, count: count)
                dsp_sstv_turns(iq, Int32(iq.count / 2), middle(line) + (scan.start - mode.sync / 2) * Self.rate + step, step, Int32(count), step, &turns)
                for t in turns where abs(Double(t)) < 450 * Self.turn { inside += 1 }
                all += count
            }
        }
        return Double(inside) / Double(max(1, all))
    }

    /// Mean evidence of the lines, and how much of it another place in the
    /// line has: near 1 when the pulses come more often than the mode's.
    func pulseQuality(_ lines: Int) -> (evidence: Double, echo: Double, share: Double) {
        guard lines > 0 else { return (0, 1, 0) }
        let share = (0 ..< lines).reduce(0) { $0 + pulse(place(middle($1))) } / Double(lines)
        let mean = (0 ..< lines).reduce(0) { $0 + evidence($1) } / Double(lines)
        let places = Int(period / Double(Self.hop)), guardBand = Int(1.1 * Double(syncWindow) / Double(Self.hop)) + 2
        var most = 0.0, all = 0.0
        guard places > 2 * guardBand + 2, mean > 0 else { return (mean, 1, share) }
        for p in guardBand ..< places - guardBand {
            let sum = (0 ..< lines - 1).reduce(0.0) { $0 + pulse(place(middle($1)) + Double(p)) } / Double(max(1, lines - 1))
            most = max(most, sum)
            all += sum
        }
        return (mean, (most - all / Double(places - 2 * guardBand)) / mean, share)
    }

    /// How steady the level is in the scans of some lines, in pieces of 8 ms:
    /// 1 for a single tone, 0 for noise, less for several tones at once.
    func steadiness(_ lines: Range<Int>) -> Double {
        var second = 0.0, fourth = 0.0
        let size = 96
        for line in lines {
            for scan in mode.scans {
                let start = middle(line) + (scan.start - mode.sync / 2) * Self.rate
                var at = Int(start)
                while Double(at + size) < start + scan.length * Self.rate {
                    defer { at += size }
                    guard at >= 0, 2 * (at + size) <= iq.count else { continue }
                    var sum = 0.0, squares = 0.0
                    for k in at ..< at + size {
                        let p = Double(iq[2 * k] * iq[2 * k] + iq[2 * k + 1] * iq[2 * k + 1])
                        sum += p
                        squares += p * p
                    }
                    let mean = sum / Double(size)
                    second += mean * mean
                    fourth += squares / Double(size)
                }
            }
        }
        guard second > 0 else { return 0 }
        return max(0, 2 - fourth / second).squareRoot()
    }

    // MARK: Pictures

    /// What the sync pulses of the lines about one tell of the signal: its
    /// amplitude, the noise (mean square per sample, as if white), how far the
    /// tones are off, and the interference at each level.
    private struct Level {
        var amplitude = 0.0, noise = 1.0, offset = 0.0
        var floor = [Float](repeating: 0, count: SSTVPicture.levels)
        /// Carrier power over noise density, hertz.
        var density: Double { amplitude * amplitude / noise * SSTVPicture.rate }
    }

    static let levels = 39
    static let spacing = 25.0
    /// Audio of level 0, from 1900 Hz.
    static let lowest = -475.0

    private func level(_ line: Int, _ lines: Int) -> Level {
        let around = max(4, Int(4 / mode.period))
        let near = max(0, line - around) ... min(lines - 1, line + around)
        // The middle part of the pulse, clear of what went before.
        let size = Int(0.8 * mode.sync * Self.rate)
        var out = Level(), power = 0.0, count = 0.0, turnRe = 0.0, turnIm = 0.0
        var spectrum = [Double](repeating: 0, count: Self.levels)
        let sync = (SSTVTone.sync - SSTVTone.leader) * Self.turn
        for line in near {
            let at = Int((middle(line) - Double(size) / 2).rounded())
            guard at >= 0, 2 * (at + size) <= iq.count else { continue }
            var x = [(Double, Double)](), re = 0.0, im = 0.0
            var halves = [(0.0, 0.0), (0.0, 0.0)]
            for k in 0 ..< size {
                let c = cos(sync * Double(k)), s = sin(sync * Double(k))
                let a = Double(iq[2 * (at + k)]), b = Double(iq[2 * (at + k) + 1])
                let v = (a * c + b * s, b * c - a * s)
                x.append(v)
                re += v.0
                im += v.1
                let h = k < size / 2 ? 0 : 1
                halves[h].0 += v.0
                halves[h].1 += v.1
            }
            turnRe += halves[1].0 * halves[0].0 + halves[1].1 * halves[0].1
            turnIm += halves[1].1 * halves[0].0 - halves[1].0 * halves[0].1
            re /= Double(size)
            im /= Double(size)
            power += re * re + im * im
            count += 1
            // What is left without the pulse, at the tones of the picture.
            for l in 0 ..< Self.levels {
                let w = (Self.lowest + Double(l) * Self.spacing) * Self.turn - sync
                let (cw, sw) = (cos(w), sin(w))
                var c = 1.0, s = 0.0, a = 0.0, b = 0.0
                for k in 0 ..< size {
                    let u = x[k].0 - re, v = x[k].1 - im
                    a += u * c + v * s
                    b += v * c - u * s
                    (c, s) = (c * cw - s * sw, s * cw + c * sw)
                }
                spectrum[l] += (a * a + b * b) / Double(size)
            }
        }
        guard count > 0 else { return out }
        let noise = max(spectrum.sorted()[Self.levels / 2] / count, 1e-6 * power / count, 1e-30)
        out.noise = noise
        out.amplitude = max(0, power / count - noise / Double(size)).squareRoot()
        out.offset = atan2(turnIm, turnRe) / (Double(size) / 2)
        if abs(out.offset) > 60 * Self.turn { out.offset = 0 }
        // Interference has to stand out: a few lines give a rough value only.
        for l in 0 ..< Self.levels { out.floor[l] = Float(max(0, spectrum[l] / count / noise - 1 - 5 / count.squareRoot())) }
        return out
    }

    /// How long the signal is looked at for one level: this over the carrier
    /// to noise density ratio (hertz), and at most so many seconds.
    private static let energy = 40.0, longest = 0.0025
    /// What a step to the next level costs from one column to the next, and the most a jump costs.
    private static let stepCost = 0.35, mostCost = 4.0
    /// Density (dB Hz) above which the turns of the signal are used alone.
    private static let clear = 62.0
    /// Share of the lines above and below, when the signal is weak.
    private static let neighbors = 0.5

    /// Turns the lines received since the last time into levels; all of them
    /// again when the lines have moved.
    func render(everything: Bool = false) {
        let lines = linesHere
        guard lines > 0, isAligned else { return }
        let pixel = (mode.scans[0].length / Double(mode.width)) * Self.rate
        let shift = first - renderedWith.first
        let moved = max(abs(shift), abs(shift + Double(rendered) * (period - renderedWith.period)))
        var from = max(0, rendered - 1)
        if everything || moved > max(0.7 * pixel, 1.5) {
            from = 0
            renderedWith = (first, period)
        }
        let marks = heard(lines)
        lastHeard = (marks.lastIndex(of: true) ?? -1) + 1
        // Marks take in lines beside them: the last ones count by themselves.
        while lastHeard > 0, evidence(lastHeard - 1) < Self.leastEvidence { lastHeard -= 1 }
        heardLines = marks.filter { $0 }.count
        if mode.scans.contains(where: { $0.part == .chroma }) { findChromaOrder(marks) }

        var cache: [Int: [Float]] = [:]
        // Past the signal's end there is only noise, which says nothing about it.
        let known = max(lastHeard, min(lines, 4))
        var info = Level(), infoLine = -100, densities: [Double] = []
        let refresh = max(4, Int(2 / mode.period))
        for scan in mode.scans.indices {
            cache = [:]
            infoLine = -100
            let stride = mode.scans[scan].part == .chroma ? 2 : 1
            for line in from ..< lines {
                if abs(line - infoLine) >= refresh {
                    info = level(min(line, known - 1), known)
                    if scan == 0, line < known { densities.append(info.density) }
                    infoLine = line
                }
                renderLine(line, scan: scan, info: info, stride: stride, lines: lines, cache: &cache)
                cache[line - stride] = nil
            }
        }
        rendered = lines
        // The middle one: fading makes the strength vary.
        if !densities.isEmpty { snrDB = 10 * log10(max(densities.sorted()[densities.count / 2], 1e-3) / 2_500) }
    }

    /// Share of white noise that the filter passes.
    private static let passed = 0.18

    /// Mean square of the samples over a stretch.
    private func power(from start: Double, length: Double) -> Double {
        let lo = max(0, Int(start)), hi = min(iq.count / 2, Int(start + length))
        guard hi > lo else { return 0 }
        return iq.withUnsafeBufferPointer { Double(dsp_sstv_power($0.baseAddress! + 2 * lo, Int32(hi - lo))) }
    }

    private func renderLine(_ line: Int, scan index: Int, info: Level, stride: Int, lines: Int, cache: inout [Int: [Float]]) {
        let scan = mode.scans[index], width = mode.width
        let pixel = scan.length / Double(width) * Self.rate
        func start(_ line: Int) -> Double { middle(line) + (scan.start - mode.sync / 2) * Self.rate }
        var values = [Float](repeating: 0, count: width)
        // Fading may take a single line: each has its own strength.
        func amplitude(_ line: Int) -> Double {
            let power = power(from: start(line), length: scan.length * Self.rate) - Self.passed * info.noise
            return max(power, 0.01 * info.amplitude * info.amplitude, 0.02 * info.noise).squareRoot()
        }
        let own = amplitude(line), density = max(own * own / info.noise * Self.rate, 1)
        if 10 * log10(density) > Self.clear {
            dsp_sstv_turns(iq, Int32(iq.count / 2), start(line) + pixel / 2, pixel, Int32(width), max(pixel, 3), &values)
            for x in 0 ..< width { values[x] = brightness(Double(values[x]) - info.offset) }
        } else {
            let seconds = min(Self.longest, max(scan.length / Double(width), 3 / Self.rate, Self.energy / density))
            let window = max(3, Int((seconds * Self.rate).rounded()))
            let columns = min(width, 320), step = scan.length * Self.rate / Double(columns)
            let here = line
            func likelihood(_ line: Int) -> [Float] {
                if let known = cache[line] { return known }
                var out = [Float](repeating: 0, count: columns * Self.levels)
                dsp_sstv_likelihood(iq, Int32(iq.count / 2), start(line) + step / 2, step, Int32(columns), Int32(window),
                                    Self.lowest * Self.turn + info.offset, Self.spacing * Self.turn, Int32(Self.levels), line == here ? own : amplitude(line), info.noise,
                                    min(1, step / Double(window)), info.floor, &out)
                cache[line] = out
                return out
            }
            var sum = likelihood(line)
            let share = Float(Self.neighbors * min(1, max(0, (47 - 10 * log10(density)) / 8)))
            if share > 0 {
                for near in [line - stride, line + stride] where near >= 0 && near < lines {
                    let other = likelihood(near)
                    for i in sum.indices { sum[i] += share * other[i] }
                }
            }
            var found = [Float](repeating: 0, count: columns)
            _ = dsp_sstv_smooth(sum, Int32(columns), Int32(Self.levels), Self.stepCost, Self.mostCost, &found)
            for x in 0 ..< width {
                let at = (Double(x) + 0.5) * Double(columns) / Double(width) - 0.5
                let i = min(max(Int(at.rounded(.down)), 0), columns - 1), j = min(i + 1, columns - 1)
                let part = Float(min(max(at - Double(i), 0), 1))
                let l = found[i] * (1 - part) + found[j] * part
                values[x] = brightness((Self.lowest + Double(l) * Self.spacing) * Self.turn)
            }
        }
        for x in 0 ..< width { planes[index][line * width + x] = values[x] }
    }

    private func brightness(_ radians: Double) -> Float {
        let hz = radians / Self.turn + SSTVTone.leader
        return Float(min(max((hz - SSTVTone.black) / (SSTVTone.white - SSTVTone.black) * 255, 0), 255))
    }

    /// Robot 36 marks each line's color difference: the lines vote on which are which.
    private func findChromaOrder(_ marks: [Bool]) {
        var vote = 0.0
        let length = SSTVMode.chromaMark.length * Self.rate
        for line in marks.indices where marks[line] {
            var x: Float = 0
            let at = middle(line) + (SSTVMode.chromaMark.start - mode.sync / 2) * Self.rate + length / 2
            dsp_sstv_turns(iq, Int32(iq.count / 2), at, 1, 1, 0.7 * length, &x)
            vote += (x > 0 ? 1.0 : -1.0) * (line % 2 == 0 ? -1 : 1)
        }
        evenIsRed = vote >= 0
    }

    /// The picture so far, with the lines from `skip` on.
    func image(from skip: Int = 0, lines end: Int) -> DecodedPicture {
        let width = mode.width, height = mode.height, count = max(0, min(end, rendered) - skip)
        var rgb = Data(count: 3 * width * height)
        func byte(_ x: Double) -> UInt8 { UInt8(min(max(x.rounded(), 0), 255)) }
        func plane(_ part: SSTVMode.Part) -> [Float] { mode.scans.firstIndex { $0.part == part }.map { planes[$0] } ?? [] }
        let isYUV = mode.isLuminance, chroma = plane(.chroma)
        let one = plane(isYUV ? .y : .red), two = plane(isYUV ? .redMinusY : .green), three = plane(isYUV ? .blueMinusY : .blue)
        let second = plane(.y2)
        rgb.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for n in 0 ..< count {
                let line = n + skip, at = line * width
                // Robot 36: the other color difference is sent with the next or the last line.
                let isRed = (line % 2 == 0) == evenIsRed, pair = isRed ? line + 1 : line - 1
                let hasPair = pair >= 0 && pair < rendered
                for sub in 0 ..< mode.rowsPerLine {
                    var i = 3 * (n * mode.rowsPerLine + sub) * width
                    for x in 0 ..< width {
                        var color = (0.0, 0.0, 0.0)
                        if !isYUV {
                            color = (Double(one[at + x]), Double(two[at + x]), Double(three[at + x]))
                        } else if !chroma.isEmpty {
                            let other = hasPair ? Double(chroma[pair * width + x]) : 128, own = Double(chroma[at + x])
                            color = SSTVColor.rgb(y: Double(one[at + x]), redMinusY: isRed ? own : other, blueMinusY: isRed ? other : own)
                        } else {
                            color = SSTVColor.rgb(y: Double(sub == 0 ? one[at + x] : second[at + x]), redMinusY: Double(two[at + x]),
                                                  blueMinusY: Double(three[at + x]))
                        }
                        out[i] = byte(color.0)
                        out[i + 1] = byte(color.1)
                        out[i + 2] = byte(color.2)
                        i += 3
                    }
                }
            }
        }
        return DecodedPicture(width: width, height: height, rgb: rgb, rows: count * mode.rowsPerLine, isFinished: isFinished)
    }
}

extension SSTVPicture {
    /// Hertz the sync tone is above where it should be.
    func syncOffset(_ lines: Int) -> Double {
        let size = Int(0.8 * mode.sync * Self.rate), sync = (SSTVTone.sync - SSTVTone.leader) * Self.turn
        var re = 0.0, im = 0.0
        for line in 0 ..< lines {
            let at = Int((middle(line) - Double(size) / 2).rounded())
            guard at >= 0, 2 * (at + size) <= iq.count else { continue }
            var halves = [(0.0, 0.0), (0.0, 0.0)]
            for k in 0 ..< size {
                let c = cos(sync * Double(k)), s = sin(sync * Double(k)), h = k < size / 2 ? 0 : 1
                let a = Double(iq[2 * (at + k)]), b = Double(iq[2 * (at + k) + 1])
                halves[h].0 += a * c + b * s
                halves[h].1 += b * c - a * s
            }
            re += halves[1].0 * halves[0].0 + halves[1].1 * halves[0].1
            im += halves[1].1 * halves[0].0 - halves[1].0 * halves[0].1
        }
        return atan2(im, re) / (Double(size) / 2) / Self.turn
    }
}
