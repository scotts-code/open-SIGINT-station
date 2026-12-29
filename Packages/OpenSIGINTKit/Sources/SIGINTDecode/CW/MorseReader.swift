// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One Morse character as it was heard.
struct MorseSymbol: Equatable {
    var pattern: String
    /// Start and end of its marks, seconds from the start of the samples.
    var start: Double
    var end: Double
    /// A word gap comes before it.
    var startsWord: Bool

    var text: String { MorseCode.character(pattern) }
}

/// A stretch of Morse at one speed, without a long pause.
struct MorseLine: Equatable {
    var symbols: [MorseSymbol]
    /// Length of a dot, seconds.
    var dot: Double
    /// Signal power while the key is down, over the noise density (hertz).
    var signalToDensity: Double
    /// How much better Morse explains the samples than silence or a steady
    /// carrier, in natural-log units per character.
    var evidence: Double
    /// Spread of the lengths around what they should be, in standard deviations.
    var unevenness: Double
    /// Share of the key-down likelihood that falls inside the marks read.
    var share: Double

    var wordsPerMinute: Double { 1.2 / dot }

    /// Whether the line only stopped because the samples were read in stretches.
    func continues(into next: MorseLine) -> Bool {
        guard let end = symbols.last?.end, let start = next.symbols.first?.start else { return false }
        return start - end < max(MorseReader.linePause, 15 * dot) && abs(log(dot / next.dot)) < 0.15
    }

    mutating func append(_ next: MorseLine) {
        let (a, b) = (Double(symbols.count), Double(next.symbols.count))
        func mean(_ x: Double, _ y: Double) -> Double { (a * x + b * y) / (a + b) }
        dot = mean(dot, next.dot)
        signalToDensity = mean(signalToDensity, next.signalToDensity)
        evidence = mean(evidence, next.evidence)
        unevenness = mean(unevenness, next.unevenness)
        share = mean(share, next.share)
        symbols += next.symbols
    }

    var text: String {
        symbols.enumerated().map { ($0.offset > 0 && $0.element.startsWord ? " " : "") + $0.element.text }.joined()
    }

    /// Noise, voice and data signals also give "characters". In real Morse
    /// the lengths fit, nearly all patterns exist, and few characters are
    /// single dots and dashes. A very uneven hand key is refused too.
    var isPlausible: Bool {
        guard symbols.count >= 3, evidence >= MorseReader.minimumEvidence, unevenness <= 0.85, share >= 0.8 else { return false }
        let known = symbols.filter { $0.text != MorseCode.unknown }.count
        let single = symbols.filter { $0.pattern.count == 1 }.count
        return 10 * known >= 8 * symbols.count && 2 * single <= symbols.count
    }
}

/// Reads Morse from a carrier at 0 Hz in complex samples.
///
/// The key's state is found together with the timing: for each speed from
/// 5 to 60 words a minute, dynamic programming finds the most likely
/// sequence of dots, dashes and gaps, given the level at each instant and
/// how long each should last. The speed that explains the samples best
/// wins. This holds up better in noise and fading than switching on a
/// fixed level and sorting the lengths afterwards.
struct MorseReader {
    static let sampleRate = 1_000.0
    static let speeds = 5.0 ... 60.0
    /// Time steps in a dot.
    static let steps = 8
    /// Longest stretch read at one speed, seconds.
    static let longestStretch = 60.0
    /// A pause this long ends a line (or 15 dots, if longer).
    static let linePause = 3.0
    static let minimumEvidence = 6.0

    private let re: [Double]
    private let im: [Double]
    /// Noise power per hertz.
    private let noiseDensity: Double

    init(iq: [Float], noiseDensity: Double) {
        let n = iq.count / 2
        re = (0 ..< n).map { Double(iq[2 * $0]) }
        im = (0 ..< n).map { Double(iq[2 * $0 + 1]) }
        self.noiseDensity = noiseDensity
    }

    var duration: Double { Double(re.count) / Self.sampleRate }

    /// Every line in the samples, in time order.
    func lines() -> [MorseLine] {
        var out: [MorseLine] = []
        var from = 0.0
        while duration - from > 0.3 {
            let to = min(duration, from + Self.longestStretch)
            let last = to >= duration
            guard let whole = bestReading(from: from, to: to), !whole.symbols.isEmpty else {
                from = last ? duration : to - 5
                continue
            }
            var pieces = Self.split(whole.symbols, pause: max(Self.linePause, 15 * whole.dot))
            var next = to
            // Only the line cut by the end of the stretch before may go on in this one.
            let earlier = out.count
            if !last {
                // The stretch may end inside a word: leave the last word for the next one.
                if let piece = pieces.last, let word = piece.lastIndex(where: \.startsWord), pieces.count > 1 || word > 0,
                   piece[word].start > from + 1 {
                    next = piece[word].start - 2 * whole.dot
                    pieces[pieces.count - 1].removeSubrange(word...)
                }
            }
            for piece in pieces {
                guard let first = piece.first, let end = piece.last?.end else { continue }
                // Two operators rarely send at the same speed: each line gets its own.
                let margin = 4 * whole.dot
                let lower = max(from, first.start - margin), upper = min(to, end + margin)
                let line = pieces.count > 1 || !last ? bestReading(from: lower, to: upper) : whole
                guard let line, !line.symbols.isEmpty else { continue }
                if let i = out.indices.last, i == earlier - 1, out[i].continues(into: line) { out[i].append(line) } else { out.append(line) }
            }
            from = max(next, from + 1)
        }
        return out
    }

    private static func split(_ symbols: [MorseSymbol], pause: Double) -> [[MorseSymbol]] {
        var out: [[MorseSymbol]] = []
        for s in symbols {
            if let end = out.last?.last?.end, s.start - end <= pause { out[out.count - 1].append(s) } else { out.append([s]) }
        }
        return out
    }

    // MARK: One stretch

    /// Weakest key-down level read, as a share of the strongest: low follows
    /// deep fading, high leaves out the clicks of a strong signal close by.
    private static let floors = (usual: 0.06, deep: 0.015)

    private func bestReading(from: Double, to: Double) -> MorseLine? {
        let usual = reading(from: from, to: to, floor: Self.floors.usual)
        if let usual, usual.line.unevenness < 0.2 { return usual.line }
        let deep = reading(from: from, to: to, floor: Self.floors.deep)
        return [usual, deep].compactMap { $0 }.max { $0.merit < $1.merit }?.line
    }

    private func reading(from: Double, to: Double, floor: Double) -> (line: MorseLine, merit: Double)? {
        var best: (dot: Double, merit: Double)?
        var speed = Self.speeds.lowerBound
        while speed <= Self.speeds.upperBound * 1.001 {
            let dot = 1.2 / speed
            if let merit = path(from: from, to: to, dot: dot, floor: floor)?.merit, merit > best?.merit ?? 0 { best = (dot, merit) }
            speed *= 1.12
        }
        guard var dot = best?.dot else { return nil }
        // The marks and short gaps found give the speed more closely.
        for _ in 0 ..< 2 {
            guard let refined = path(from: from, to: to, dot: dot, floor: floor)?.measuredDot else { break }
            dot = min(max(refined, 1.2 / Self.speeds.upperBound), 1.2 / Self.speeds.lowerBound)
        }
        let paths = Self.spacings.compactMap { path(from: from, to: to, dot: dot, floor: floor, spacing: $0) }
        guard let found = paths.max(by: { $0.score < $1.score }) else { return nil }
        return (line(found, from: from, dot: dot), found.merit)
    }

    private func line(_ found: Path, from: Double, dot: Double) -> MorseLine {
        let step = dot / Double(Self.steps)
        var symbols: [MorseSymbol] = []
        var pattern = "", start = 0.0, end = 0.0, startsWord = true
        func finish() {
            if !pattern.isEmpty { symbols.append(MorseSymbol(pattern: pattern, start: start, end: end, startsWord: startsWord)) }
            pattern = ""
        }
        for s in found.segments {
            let t0 = from + Double(s.start) * step, t1 = from + Double(s.end) * step
            switch s.kind {
            case .dot, .dash:
                if pattern.isEmpty { start = t0 }
                pattern += s.kind == .dot ? "." : "-"
                end = t1
            case .gap: break
            case .characterGap:
                finish()
                startsWord = false
            case .wordGap, .carrier:
                finish()
                startsWord = true
            }
        }
        finish()
        return MorseLine(symbols: symbols, dot: dot, signalToDensity: found.signalPower / max(noiseDensity, 1e-30),
                         evidence: symbols.isEmpty ? 0 : found.score / Double(symbols.count),
                         unevenness: found.unevenness, share: found.share)
    }

    enum Kind: Int { case dot, dash, carrier, gap, characterGap, wordGap }

    private struct Segment {
        var kind: Kind
        var start: Int
        var end: Int
    }

    private struct Path {
        var segments: [Segment]
        /// Log likelihood over the better of silence and a steady carrier.
        var score: Double
        var signalPower: Double

        /// Dot length from the marks and the gaps inside characters, seconds.
        var measuredDot: Double?
        var unevenness: Double
        var share: Double

        /// For comparing speeds. At too fast a speed long marks are left out,
        /// and at too slow a speed the lengths do not fit.
        var merit: Double { score * share * share * exp(-unevenness * unevenness) }
    }

    /// Log likelihood of a length, in steps, for a length that is usually
    /// `units` dots, spread by `spread` (log-normal). -infinity outside the range.
    private static func lengths(units: Double, spread: Double, range: ClosedRange<Double>, share: Double) -> [(steps: Int, cost: Double)] {
        let n = Double(steps)
        let lo = max(1, Int((range.lowerBound * n).rounded(.up))), hi = Int((range.upperBound * n).rounded(.down))
        return (lo ... hi).map { d in
            let x = log(Double(d) / (units * n)) / spread
            return (d, log(share / (Double(d) * spread * (2 * Double.pi).squareRoot())) - 0.5 * x * x)
        }
    }

    private static let dots = lengths(units: 1, spread: 0.25, range: 0.4 ... 1.9, share: 0.55)
    private static let dashes = lengths(units: 3, spread: 0.2, range: 1.8 ... 5.5, share: 0.45)
    private static let gaps = lengths(units: 1, spread: 0.3, range: 0.3 ... 2, share: 0.6)

    /// Gaps between characters and words. Practice transmissions send quick
    /// characters with longer gaps ("Farnsworth"), so these may be stretched.
    private struct Spacing {
        var stretch: Double
        var characters: [(steps: Int, cost: Double)]
        var words: [(steps: Int, cost: Double)]
        /// A pause between transmissions may last any time: its shortest length, steps, and what it costs.
        var pause: (steps: Int, cost: Double)

        init(_ stretch: Double) {
            self.stretch = stretch
            characters = lengths(units: 3.1 * stretch, spread: 0.25, range: 1.8 * stretch ... 5.2 * stretch, share: 0.3)
            words = lengths(units: 7 * stretch, spread: 0.3, range: 4.6 * stretch ... 14 * stretch, share: 0.1)
            pause = (Int(10 * stretch * Double(steps)), -12)
        }
    }

    private static let spacings = [1, 1.35, 1.8, 2.4, 3.2].map { Spacing($0) }
    /// A steady carrier: its shortest length, steps, and what it costs. Costly, or a
    /// faster speed would pass for this one with its dashes read as carriers.
    private static let carrier = (steps: 7 * steps, cost: -25.0)

    /// The most likely keying of a stretch at one speed.
    private func path(from: Double, to: Double, dot: Double, floor: Double, spacing: Spacing = spacings[0]) -> Path? {
        let step = dot / Double(Self.steps)
        let first = Int(from * Self.sampleRate)
        let n = Int((min(to, duration) - from) / step)
        guard n > 3 * Self.steps else { return nil }

        // Level at each step, smoothed over 0.8 dots.
        let half = max(1, Int((0.4 * dot * Self.sampleRate).rounded()))
        var taps = (0 ... 2 * half).map { 0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 1) / Double(2 * half + 2)) }
        let sum = taps.reduce(0, +)
        taps = taps.map { $0 / sum }
        // Noise power of the smoothed samples (flat noise across the sampled band).
        let noise = noiseDensity * Self.sampleRate * taps.reduce(0) { $0 + $1 * $1 }
        var power = [Double](repeating: 0, count: n)
        for i in 0 ..< n {
            let center = first + Int(((Double(i) + 0.5) * step * Self.sampleRate).rounded(.down))
            var a = 0.0, b = 0.0
            let lo = max(0, center - half), hi = min(re.count - 1, center + half)
            guard lo <= hi else { continue }
            for k in lo ... hi {
                let w = taps[k - center + half]
                a += w * re[k]
                b += w * im[k]
            }
            power[i] = a * a + b * b
        }

        // Key-down level: the mean power weighted by itself, which gaps
        // hardly lower. Once for the stretch, then near each step for fading,
        // carried over gaps while falling 15 dB a second (1 dB a dot when slow).
        func weighted(_ sums: (p: Double, pp: Double)) -> Double { sums.p > 0 ? sums.pp / sums.p : 0 }
        let total = weighted(power.reduce(into: (p: 0.0, pp: 0.0)) { $0.p += $1; $0.pp += $1 * $1 })
        guard total > 0 else { return nil }
        var p1 = [0.0], p2 = [0.0]
        p1.reserveCapacity(n + 1)
        p2.reserveCapacity(n + 1)
        for p in power {
            let limited = min(p, 4 * total)
            p1.append(p1[p1.count - 1] + limited)
            p2.append(p2[p2.count - 1] + limited * limited)
        }
        let reach = max(Int(0.2 / step), 3 * Self.steps)
        var level = [Double](repeating: 0, count: n)
        for i in 0 ..< n {
            let lo = max(0, i - reach), hi = min(n, i + reach)
            level[i] = max(0, weighted((p: p1[hi] - p1[lo], pp: p2[hi] - p2[lo])) - 2 * noise)
        }
        let fall = pow(10, -min(1.5 * step, 0.1 / Double(Self.steps)))
        for i in 1 ..< n { level[i] = max(level[i], level[i - 1] * fall) }
        for i in (0 ..< n - 1).reversed() { level[i] = max(level[i], level[i + 1] * fall) }
        // A signal far above the noise is judged as a moderate one, so clicks,
        // hum and filter ringing do not count as certain. In proportion to
        // the dot, so a second of signal weighs the same at every speed.
        let ceiling = 25 * dot / 0.06
        // Sum of log likelihood, key down over key up. Neighboring steps
        // share most of their samples, so each counts a quarter.
        var up = [0.0]
        up.reserveCapacity(n + 1)
        for i in 0 ..< n {
            let level = max(level[i], floor * total, 4 * noise)
            let variance = max(noise, level / ceiling)
            let x = 2 * (power[i] * level).squareRoot() / variance
            up.append(up[i] + 0.25 * (Self.logBesselI0(x) - level / variance))
        }

        // Best score of the first t steps, ending with the key up or down.
        let none = -Double.infinity
        var upScore = [Double](repeating: none, count: n + 1), downScore = upScore
        var upFrom = [Int32](repeating: 0, count: n + 1), downFrom = upFrom
        var upKind = [Kind](repeating: .wordGap, count: n + 1), downKind = [Kind](repeating: .dot, count: n + 1)
        upScore[0] = 0
        // Open word gap and open steady carrier: best score and where each began.
        var word = (score: 0.0, start: 0), steady = (score: none, start: 0)
        for t in 1 ... n {
            for (kind, list) in [(Kind.dot, Self.dots), (Kind.dash, Self.dashes)] {
                for (d, cost) in list {
                    guard d <= t else { break }
                    let s = upScore[t - d] + up[t] - up[t - d] + cost
                    if s > downScore[t] { (downScore[t], downFrom[t], downKind[t]) = (s, Int32(t - d), kind) }
                }
            }
            let c = t - Self.carrier.steps
            if c >= 0, upScore[c] - up[c] + Self.carrier.cost > steady.score { steady = (upScore[c] - up[c] + Self.carrier.cost, c) }
            if steady.score + up[t] > downScore[t] { (downScore[t], downFrom[t], downKind[t]) = (steady.score + up[t], Int32(steady.start), .carrier) }

            for (kind, list) in [(Kind.gap, Self.gaps), (Kind.characterGap, spacing.characters), (Kind.wordGap, spacing.words)] {
                for (d, cost) in list {
                    guard d <= t else { break }
                    let s = downScore[t - d] + cost
                    if s > upScore[t] { (upScore[t], upFrom[t], upKind[t]) = (s, Int32(t - d), kind) }
                }
            }
            let g = t - spacing.pause.steps
            if g >= 1, downScore[g] + spacing.pause.cost > word.score { word = (downScore[g] + spacing.pause.cost, g) }
            if word.score > upScore[t] { (upScore[t], upFrom[t], upKind[t]) = (word.score, Int32(word.start), .wordGap) }
        }

        // The samples may stop in the middle of a gap.
        var t = n, down = downScore[n] > upScore[n]
        var score = max(downScore[n], upScore[n])
        for d in 1 ... spacing.pause.steps where d < n && downScore[n - d] - 1 > score {
            (t, down, score) = (n - d, true, downScore[n - d] - 1)
        }
        var segments: [Segment] = []
        while t > 0 {
            let start = Int(down ? downFrom[t] : upFrom[t])
            segments.append(Segment(kind: down ? downKind[t] : upKind[t], start: start, end: t))
            t = start
            down.toggle()
        }
        segments.reverse()

        var misfit = 0.0, timed = 0, inside = 0.0
        func deviation(_ s: Segment, _ units: Double, _ spread: Double) {
            let x = log(Double(s.end - s.start) / (units * Double(Self.steps))) / spread
            misfit += x * x
            timed += 1
        }
        for s in segments {
            switch s.kind {
            case .dot: deviation(s, 1, 0.25)
            case .dash: deviation(s, 3, 0.2)
            case .gap: deviation(s, 1, 0.3)
            case .characterGap: deviation(s, 3.1 * spacing.stretch, 0.25)
            default: break
            }
            if s.kind.rawValue < 2 { inside += up[s.end] - up[s.start] }
        }
        var positive = 0.0
        for i in 0 ..< n { positive += max(0, up[i + 1] - up[i]) }
        var weight = 0.0, length = 0.0, energy = 0.0, keyed = 0
        for s in segments {
            let d = Double(s.end - s.start) * step
            switch s.kind {
            case .dot: length += d; weight += 1
            case .gap: length += d; weight += 1
            case .dash: length += d; weight += 3
            default: break
            }
            if s.kind == .dash || s.kind == .dot {
                // The middle of the mark, clear of its edges.
                let mid = (s.start + s.end) / 2
                energy += max(0, power[min(n - 1, mid)] - noise)
                keyed += 1
            }
        }
        return Path(segments: segments, score: score - max(0, up[n]), signalPower: keyed > 0 ? energy / Double(keyed) : 0,
                    measuredDot: weight > 0 ? length / weight : nil, unevenness: timed > 0 ? (misfit / Double(timed)).squareRoot() : 9,
                    share: positive > 0 ? inside / positive : 0)
    }

    /// log I0(x), within 0.01 (Abramowitz and Stegun 9.8.1 and 9.8.2, shortened).
    static func logBesselI0(_ x: Double) -> Double {
        if x < 3.75 {
            let t = (x / 3.75) * (x / 3.75)
            return log(1 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * 0.0360768)))))
        }
        return x - 0.5 * log(2 * Double.pi * x) + log(1 + 0.125 / x + 0.0703 / (x * x))
    }
}
