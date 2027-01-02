// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// One five-bit character received.
struct RTTYSymbol: Equatable {
    var code: Int
    /// From the start element to the beginning of the stop element, seconds.
    var start: Double
    var end: Double
    /// Evidence for the frame (start and stop elements as they should be)
    /// and against it, natural-log units.
    var good: Double
    var bad: Double
    /// Mean evidence of its bits.
    var strength: Double
    /// Mean power of the tone chosen for each bit, over that tone's level there.
    var fill: Double
    /// Share of its bits with one tone there and the other not.
    var single: Double
}

/// A signal read with one set of settings.
struct RTTYReading {
    var format: RTTYFormat
    var symbols: [RTTYSymbol]
    /// Power of the tones the reading says were sent, less that of the
    /// other one, averaged over the whole stretch. A wrong speed or sense
    /// makes it less.
    var captured: Double
    /// Mean power of the two tones where characters were read.
    var power: Double
    /// Hertz to add to the two tone frequencies.
    var correctionHz: Double
}

/// Reads two-tone signals around 0 Hz as start-stop characters.
///
/// Each tone is measured over one bit at a time, at sixteen times a bit.
/// Its level is followed separately, because fading often takes one tone
/// and leaves the other, and each bit is then judged by whichever tone
/// tells more. Dynamic programming finds the characters that fit the whole
/// stretch best, instead of trusting each start element as it comes.
struct RTTYReader {
    static let steps = 16
    static let codes = 5
    /// Evidence is held to this for one bit, so a click cannot outweigh a character.
    static let limit = 30.0

    let baud: Double
    /// Power of the upper and lower tone over the bit that starts at each step.
    private let upper: [Double], lower: [Double]
    /// How far each tone is off in the bit that starts at each step, hertz.
    private let upperDrift: [Double], lowerDrift: [Double]
    /// Evidence that the lower tone was sent, less that for the upper one.
    let evidence: [Double]
    let upperLevel: [Double], lowerLevel: [Double]
    private let noise: Double
    /// Hertz to add to each tone.
    let correction: (upper: Double, lower: Double)

    /// - Parameters:
    ///   - iq: interleaved samples with the tones at +/- half the shift.
    ///   - noiseDensity: noise power per hertz.
    ///   - rounds: how often the levels are sharpened; one is enough to find a speed.
    init?(iq: [Float], sampleRate: Double, shiftHz: Double, baud: Double, noiseDensity: Double, rounds: Int = 4) {
        self.baud = baud
        let n = iq.count / 2
        let step = sampleRate / baud / Double(Self.steps)
        let count = Int(Double(n) / step) - Self.steps
        guard count > 8 * Self.steps else { return nil }
        func tone(_ hz: Double) -> (power: [Double], drift: [Double]) {
            var power = [Double](repeating: 0, count: count), drift = power
            _ = dsp_twotone_tone(iq, Int32(n), sampleRate, hz, baud, step, Int32(Self.steps), Int32(count), &power, &drift)
            return (power, drift)
        }
        let (up, upDrift) = tone(shiftHz / 2), (low, lowDrift) = tone(-shiftHz / 2)
        let noise = max(noiseDensity * baud, 1e-6 * (up.reduce(0, +) + low.reduce(0, +)) / Double(count), 1e-30)
        let reach = Int(0.8 * baud * Double(Self.steps))

        var l = [Double](repeating: 0, count: count), a = l, b = l
        _ = dsp_twotone_judge(up, low, Int32(count), noise, Int32(reach), Int32(Self.steps), Int32(rounds), Self.limit, &l, &a, &b)
        (upper, lower, evidence, upperLevel, lowerLevel) = (up, low, l, a, b)
        self.noise = noise
        (upperDrift, lowerDrift) = (upDrift, lowDrift)
        correction = Self.correction(baud, l, (up, upDrift, a), (low, lowDrift, b), l.indices)
    }

    /// How far off the tones are where a tone fills the whole bit, from how its phase turns there.
    private static func correction(_ baud: Double, _ l: [Double], _ upper: (power: [Double], drift: [Double], level: [Double]),
                                   _ lower: (power: [Double], drift: [Double], level: [Double]), _ places: some Sequence<Int>) -> (upper: Double, lower: Double) {
        func off(_ tone: (power: [Double], drift: [Double], level: [Double]), _ sign: Double) -> Double {
            var x = 0.0, y = 0.0
            for k in places where sign * l[k] > 3 && tone.power[k] > 0.8 * tone.level[k] {
                let angle = 2 * Double.pi * tone.drift[k] / (2 * baud)
                x += tone.power[k] * cos(angle)
                y += tone.power[k] * sin(angle)
            }
            return atan2(y, x) / (2 * Double.pi) * 2 * baud
        }
        return (off(upper, -1), off(lower, 1))
    }

    /// The same, from the bits that start at some steps.
    func correction(_ places: [Int]) -> (upper: Double, lower: Double) {
        Self.correction(baud, evidence, (upper, upperDrift, upperLevel), (lower, lowerDrift, lowerLevel), places)
    }

    /// How much farther apart the tones are than `shiftHz` said, hertz.
    var shiftError: Double { correction.upper - correction.lower }

    /// How the two tones share the time any is there: the part with only
    /// one, the part with the upper one, and the mean evidence.
    func sharing(_ chosen: [Int]? = nil) -> (single: Double, upper: Double, strength: Double) {
        var some = 0.0, one = 0.0, up = 0.0, strength = 0.0
        let places = chosen ?? Array(evidence.indices)
        // Around a short burst the levels hold much that is only noise.
        var least = (upper: 1e-30, lower: 1e-30)
        if let chosen {
            let up = chosen.filter { evidence[$0] < 0 }, low = chosen.filter { evidence[$0] > 0 }
            least.upper = max(1e-30, 0.5 * up.reduce(0) { $0 + upper[$1] } / Double(max(1, up.count)))
            least.lower = max(1e-30, 0.5 * low.reduce(0) { $0 + lower[$1] } / Double(max(1, low.count)))
        }
        for k in places {
            let u = upper[k] / max(upperLevel[k], least.upper), l = lower[k] / max(lowerLevel[k], least.lower)
            guard max(u, l) > 0.2 else { continue }
            some += 1
            if min(u, l) < 0.4 { one += 1 }
            if evidence[k] < 0 { up += 1 }
            strength += abs(evidence[k])
        }
        // A tone that comes and goes by itself is not half of a pair.
        guard some > 0.5 * Double(places.count) else { return (0, 0, 0) }
        return (one / some, up / some, strength / some)
    }

    /// How the powers of the two tones go together in the bits that start at
    /// some steps, -1 to 1. In one signal a tone is sent when the other is
    /// not, which is near -1; two signals beside each other are near 0.
    func together(_ places: [Int]) -> Double {
        var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        for k in places {
            let u = min(1.5, upper[k] / max(upperLevel[k], 1e-30)), l = min(1.5, lower[k] / max(lowerLevel[k], 1e-30))
            x += u
            y += l
            xx += u * u
            yy += l * l
            xy += u * l
        }
        let n = Double(max(1, places.count)), a = xx / n - x / n * x / n, b = yy / n - y / n * y / n
        return a > 0 && b > 0 ? (xy / n - x / n * y / n) / (a * b).squareRoot() : 0
    }

    /// The best reading with the mark tone the upper or the lower one, over the usual stop lengths.
    func read(markIsLower: Bool, shiftHz: Double) -> RTTYReading {
        let l = markIsLower ? evidence.map { -$0 } : evidence
        var best = (score: -Double.infinity, starts: [Int](), stop: 1.5)
        for stop in [1.5, 1, 2] {
            let found = Self.characters(l, stopSteps: Int(stop * Double(Self.steps)))
            // The usual length unless another fits clearly better.
            if found.score > best.score + (best.starts.isEmpty ? 0 : 3) { best = (found.score, found.starts, stop) }
        }
        let perStep = 1 / Double(Self.steps)
        var symbols: [RTTYSymbol] = []
        var power = 0.0
        let markPower = markIsLower ? lower : upper, spacePower = markIsLower ? upper : lower
        let markLevel = markIsLower ? lowerLevel : upperLevel, spaceLevel = markIsLower ? upperLevel : lowerLevel
        var captured = 0.0
        func rest(from a: Int, to b: Int) {
            guard b > a else { return }
            let place = max(0, a - Self.steps) ... min(max(a - Self.steps, b), markPower.count - 1)
            let sum = markPower[place].reduce(0, +) - spacePower[place].reduce(0, +)
            captured += sum / Double(place.count) * Double(b - a) * perStep
        }
        rest(from: 0, to: best.starts.first ?? markPower.count)
        for (i, k) in best.starts.enumerated() {
            var code = 0, sum = abs(l[k]), fill = 0.0, single = 0.0
            func add(_ j: Int, mark: Bool) {
                let ofMark = markPower[j] / max(markLevel[j], 1e-30), ofSpace = spacePower[j] / max(spaceLevel[j], 1e-30)
                let (p, chosen, other) = mark ? (markPower[j], ofMark, ofSpace) : (spacePower[j], ofSpace, ofMark)
                fill += min(1.5, chosen) / 7
                if chosen > 0.2, other < 0.4 { single += 1.0 / 7 }
                captured += mark ? markPower[j] - spacePower[j] : spacePower[j] - markPower[j]
                power += p / 7
            }
            add(k, mark: false)
            for b in 0 ..< Self.codes {
                let j = k + (b + 1) * Self.steps
                if l[j] <= 0 { code |= 1 << b }
                sum += abs(l[j])
                add(j, mark: l[j] <= 0)
            }
            let stop = k + (Self.codes + 1) * Self.steps
            add(stop, mark: true)
            sum += abs(l[stop])
            var good = max(0, l[k]) + max(0, -l[stop]), bad = max(0, -l[k]) + max(0, l[stop])
            // Space where the line should rest at mark, up to the next character.
            let next = i + 1 < best.starts.count ? best.starts[i + 1] : l.count
            rest(from: stop + Self.steps, to: next)
            for j in stride(from: stop + Self.steps, to: min(next - Self.steps, stop + 40 * Self.steps), by: 1) {
                bad += max(0, l[j]) * perStep
                good += max(0, -l[j]) * perStep
            }
            let bit = 1 / baud
            let start = Double(k) * perStep * bit
            symbols.append(RTTYSymbol(code: code, start: start, end: start + (1 + Double(Self.codes)) * bit, good: good, bad: bad,
                                      strength: sum / 7, fill: fill, single: single))
        }
        return RTTYReading(format: RTTYFormat(baud: baud, shiftHz: shiftHz + correction.upper - correction.lower, reversed: markIsLower,
                                              stopBits: best.stop),
                           symbols: symbols, captured: captured / (Double(l.count) * perStep) - 0.7 * noise, power: power / Double(max(1, best.starts.count)),
                           correctionHz: markIsLower ? correction.lower : correction.upper)
    }

    /// Start steps of the likeliest characters, and their score over a line
    /// resting at mark. `l` is the evidence for space at each step.
    static func characters(_ l: [Double], stopSteps: Int) -> (score: Double, starts: [Int]) {
        let length = (codes + 2) * steps
        let count = l.count - (codes + 1) * steps
        guard count > 0 else { return (0, []) }
        // Characters follow each other directly while a text is sent; one
        // after a rest has to be worth more.
        let rest = 5.0, each = 1.5
        let extra = stopSteps - steps
        // Best score with a character's end at each step, or by then.
        var ending = [Double](repeating: -.infinity, count: count + length + 1), upTo = ending
        var lastEnd = [Int](repeating: -1, count: count + length + 1)
        var from = [Int](repeating: -1, count: count)
        upTo[0] = 0
        for k in 0 ..< count + length {
            if k > 0 {
                if ending[k] > upTo[k - 1] {
                    upTo[k] = ending[k]
                    lastEnd[k] = k
                } else {
                    upTo[k] = upTo[k - 1]
                    lastEnd[k] = lastEnd[k - 1]
                }
            }
            guard k < count else { continue }
            var score = upTo[k] - rest, before = lastEnd[k]
            for j in -1 ... 1 {
                let e = k - extra + j
                guard e >= 0, e <= k, ending[e] - 0.5 * Double(abs(j)) > score else { continue }
                score = ending[e] - 0.5 * Double(abs(j))
                before = e
            }
            score += l[k] - each
            for b in 1 ... codes { score += max(0, l[k + b * steps]) }
            ending[k + length] = score
            from[k] = before
        }
        var starts: [Int] = []
        var e = lastEnd[count + length - 1]
        while e >= length {
            starts.append(e - length)
            e = from[e - length]
        }
        return (upTo[count + length - 1], starts.reversed())
    }
}
