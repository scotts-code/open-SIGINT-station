// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The narrow lines seen with the receiver's center at one frequency.
public struct TuningObservation: Sendable, Equatable {
    /// The receiver's center, hertz.
    public var center: Double
    /// When it was measured, seconds on any clock.
    public var time: Double
    public var lines: [SpectralLine]
    /// The part of the spectrum that can be judged.
    public var range: ClosedRange<Double>
    /// Stretches where a line can't be seen, such as the center spike.
    public var hidden: [ClosedRange<Double>]
    public var binWidth: Double

    public init(center: Double, time: Double, lines: [SpectralLine], range: ClosedRange<Double>, hidden: [ClosedRange<Double>] = [],
                binWidth: Double) {
        self.center = center
        self.time = time
        self.lines = lines
        self.range = range
        self.hidden = hidden
        self.binWidth = binWidth
    }

    public init(spectrum: AveragedSpectrum, center: Double, time: Double, range: ClosedRange<Double>, hidden: [ClosedRange<Double>] = []) {
        let lines = LinePicker(spectrum, range: range, excluded: hidden, settings: CombFinderSettings())?.lines ?? []
        self.init(center: center, time: time, lines: lines, range: range, hidden: hidden, binWidth: spectrum.binWidth)
    }

    func shows(_ frequency: Double) -> Bool { range.contains(frequency) && !hidden.contains { $0.contains(frequency) } }
}

/// Tells where a line is made from how it moves when the receiver retunes.
///
/// A receiver's mixer moves what is at radio frequency `s` to `s - c`, where
/// `c` is its center. Its imperfections make false copies: the mirror image
/// at `c - s`, and copies by the n-th multiple of the tuning oscillator at
/// `s - n c` or `n c - s`. What is made after the mixer doesn't move at all.
/// So the line's distance from the center is `k c + b` with a whole number
/// `k`: -1 for a real signal, +1 for a mirror image, 0 for a line made after
/// the mixer, and anything else for a multiple. `|b|` is the frequency of
/// what is really being received.
public struct TuningResponse: Sendable, Equatable {
    /// How many times the center's own move the line's distance from it changed.
    public var multiple: Int
    /// Where the line was at first, hertz.
    public var frequency: Double
    /// The receiver's center at first, hertz.
    public var center: Double
    /// Drift of the line itself while it was watched, hertz.
    public var drift: Double
    /// Its level at first, dB.
    public var levelDB: Float = 0

    public init(multiple: Int, frequency: Double, center: Double, drift: Double = 0) {
        self.multiple = multiple
        self.frequency = frequency
        self.center = center
        self.drift = drift
    }

    public enum Kind: Sendable, Equatable {
        /// Keeps its frequency: comes in from outside, station or interference.
        case real
        /// Moves the opposite way.
        case mirror
        /// Keeps its distance from the center.
        case fixed
        /// Moves with this multiple of the tuning oscillator.
        case oscillatorMultiple(Int)
    }

    public var kind: Kind {
        switch multiple {
        case -1: return .real
        case 1: return .mirror
        case 0: return .fixed
        default: return .oscillatorMultiple(abs(multiple))
        }
    }

    /// The radio frequency of what is really received, hertz; nil for a line
    /// that doesn't depend on the tuning. Holds only for a receiver whose
    /// oscillator runs at its center frequency.
    public var source: Double? { multiple == 0 ? nil : abs(frequency - center - Double(multiple) * center) }

    /// Which multiple of the receiver's own clock `source` is, if any. Both
    /// come from the same clock, so its error cancels out.
    public func clockMultiple(_ clock: Double, toleranceHz: Double = 200) -> Int? {
        guard let source, clock > 0 else { return nil }
        let n = (source / clock).rounded()
        return n >= 1 && abs(source - n * clock) <= toleranceHz ? Int(n) : nil
    }

    /// The shortest move of the center that takes a false copy `halfWidth`
    /// away from it, hertz, positive upwards. Nil where moving doesn't help.
    public func moveToAvoid(halfWidth: Double) -> Double? {
        guard multiple != 0, multiple != -1 else { return nil }
        let offset = frequency - center
        let k = Double(multiple)
        let moves = [(halfWidth - offset) / k, (-halfWidth - offset) / k]
        return moves.min { abs($0) < abs($1) }
    }

    public enum Doubt: Error, Sendable, Equatable {
        /// No line stands out where the user pointed.
        case noLine
        /// It wasn't there any more, or much stronger or weaker, at the end.
        case cameAndWent
        /// It wandered too far by itself.
        case drifts
        /// No line was where any of the rules puts it.
        case lost
        /// Several rules fit, because of other lines nearby.
        case severalFit
    }

    /// Two sightings of what is taken to be one line, by hand: `first` and
    /// `second` are its frequency and the receiver's center each time, and
    /// `uncertainty` how far off either frequency may be. Nil when they
    /// don't settle on one whole multiple: the center moved too little, the
    /// line drifted, or it isn't the same line.
    public static func compare(first: (frequency: Double, center: Double), second: (frequency: Double, center: Double),
                               uncertainty: Double) -> TuningResponse? {
        let move = second.center - first.center
        guard abs(move) >= 8 * uncertainty, move != 0 else { return nil }
        let shift = second.frequency - first.frequency
        let whole = (shift / move - 1).rounded()
        // In hertz, not as a share of the move: after a move of hundreds of
        // megahertz any two signals come close to a whole ratio.
        let miss = abs(shift - (whole + 1) * move)
        guard miss <= min(3 * uncertainty, abs(move) / 4), whole >= Double(multiples.lowerBound), whole <= Double(multiples.upperBound) else { return nil }
        return TuningResponse(multiple: Int(whole), frequency: first.frequency, center: first.center)
    }

    /// Where the line should be with the receiver's center at `center`.
    public func expectedFrequency(center: Double) -> Double { frequency + Double(multiple + 1) * (center - self.center) }

    /// The move among `candidates` after which other lines are least likely
    /// to be taken for the one at `frequency`: no rule but the one for a real
    /// signal should put it where some line already is. The first that is
    /// clearly good wins.
    public static func clearestMove(of frequency: Double, in seen: TuningObservation, candidates: [Double]) -> Double? {
        let lines = seen.lines.map(\.frequency)
        func clearance(_ move: Double) -> Double {
            var least = Double.infinity
            for k in multiples where k != -1 {
                let place = frequency + Double(k + 1) * move
                guard seen.range.contains(place) else { continue }
                for line in lines { least = min(least, abs(line - place)) }
            }
            return least
        }
        let enough = 10 * seen.binWidth
        var best: (move: Double, clearance: Double)?
        for move in candidates {
            let room = clearance(move)
            if room >= enough { return move }
            if room > best?.clearance ?? -1 { best = (move, room) }
        }
        return best?.move
    }

    /// A larger move of the center to check the answer with, hertz: up to
    /// `most`, less when the line would leave the middle `halfWidth` each
    /// side. Nil when there is no room for one worth making.
    public func confirmingMove(most: Double, halfWidth: Double, atLeast: Double) -> Double? {
        let offset = frequency - center
        // Room for the line's distance from the center, which changes by
        // `multiple` times the move.
        let room = { (direction: Double) -> Double in
            guard multiple != 0 else { return most }
            return direction * Double(multiple) > 0 ? (halfWidth - offset) / Double(abs(multiple)) : (halfWidth + offset) / Double(abs(multiple))
        }
        let up = min(room(1), most), down = min(room(-1), most)
        let move = up >= down ? up : -down
        return abs(move) >= atLeast ? move : nil
    }

    /// The line where the answer puts it at another center, nil if it isn't there.
    public func found(in seen: TuningObservation, levelDB: Float) -> SpectralLine? {
        let expected = expectedFrequency(center: seen.center)
        guard seen.shows(expected) else { return nil }
        return seen.lines.filter { abs($0.frequency - expected) <= 4 * seen.binWidth + abs(drift) && abs($0.levelDB - levelDB) <= Self.levelToleranceDB }
            .min { abs($0.frequency - expected) < abs($1.frequency - expected) }
    }

    /// How each line stands to the receiver, from one move of the center:
    /// those that fit exactly one rule. Meant for a receiver with nothing on
    /// its input, whose lines are steady and few.
    public static func sort(before: TuningObservation, moved: TuningObservation) -> [TuningResponse] {
        before.lines.compactMap { line in
            guard before.shows(line.frequency) else { return nil }
            return try? judge(target: line.frequency ... line.frequency, before: before, moved: [moved], after: before).get()
        }
    }

    /// Multiples tried. Far past the ninth the copies are too weak to see.
    static let multiples = -13 ... 13
    /// A line must stand this far above the floor to be followed, dB.
    public static let minimumHeightDB: Float = 10
    /// How much its level may differ from one tuning to the next, dB.
    static let levelToleranceDB: Float = 10
    /// The most a line may wander by itself, hertz.
    static let maximumDrift = 600.0

    /// - Parameters:
    ///   - target: where the user pointed; the strongest line in it is followed.
    ///   - before, after: seen at the same center, first and last.
    ///   - moved: seen at other centers in between. One is enough where
    ///     no other line can fit a rule by chance (`clearestMove`).
    public static func judge(target: ClosedRange<Double>, before: TuningObservation, moved: [TuningObservation],
                             after: TuningObservation) -> Result<TuningResponse, Doubt> {
        switch rules(target: target, before: before, moved: moved, after: after) {
        case .failure(let doubt): return .failure(doubt)
        case .success(let found):
            guard let k = found.multiples.first else { return .failure(.lost) }
            guard found.multiples.count == 1 else { return .failure(.severalFit) }
            return .success(found.response(k, center: before.center))
        }
    }

    /// The same for a comb, whose lines move together: each of its strongest
    /// lines is judged, and most of them have to agree. One line alone could
    /// be taken for its neighbor.
    /// - Returns: how the strongest of the lines that agree moved, and how
    ///   many did of how many that could be followed.
    public static func judge(comb: SpectralComb, before: TuningObservation, moved: [TuningObservation],
                             after: TuningObservation) -> Result<(response: TuningResponse, agreeing: Int, followed: Int), Doubt> {
        let reach = min(comb.spacing.value / 4, 1_000)
        var followed: [Followed] = []
        var doubts: [Doubt] = []
        for line in checkable(comb, in: before) {
            switch rules(target: (line.frequency - reach) ... (line.frequency + reach), before: before, moved: moved, after: after) {
            case .success(let found): followed.append(found)
            case .failure(let doubt): doubts.append(doubt)
            }
        }
        guard followed.count >= 2 else { return .failure(doubts.first ?? .noLine) }
        let votes = multiples.map { k in (k: k, count: followed.filter { $0.multiples.contains(k) }.count) }.sorted { $0.count > $1.count }
        guard votes[0].count >= 2, 3 * votes[0].count >= 2 * followed.count else { return .failure(.lost) }
        guard votes[0].count > votes[1].count, let first = followed.first(where: { $0.multiples.contains(votes[0].k) }) else {
            return .failure(.severalFit)
        }
        return .success((first.response(votes[0].k, center: before.center), votes[0].count, followed.count))
    }

    /// The lines of a comb worth following, strongest first.
    public static func checkable(_ comb: SpectralComb, in seen: TuningObservation) -> [SpectralLine] {
        let reach = min(comb.spacing.value / 4, 1_000)
        let lines = comb.allLines.compactMap { line in
            seen.lines.filter { abs($0.frequency - line.frequency) <= reach && $0.heightDB >= minimumHeightDB }.max { $0.levelDB < $1.levelDB }
        }
        return Array(lines.sorted { $0.levelDB > $1.levelDB }.prefix(7))
    }

    /// One line followed through a move, and every rule that fits it.
    private struct Followed {
        var line: SpectralLine
        var drift: Double
        var multiples: [Int]

        func response(_ k: Int, center: Double) -> TuningResponse {
            var response = TuningResponse(multiple: k, frequency: line.frequency, center: center, drift: drift)
            response.levelDB = line.levelDB
            return response
        }
    }

    private static func rules(target: ClosedRange<Double>, before: TuningObservation, moved: [TuningObservation],
                              after: TuningObservation) -> Result<Followed, Doubt> {
        guard let line = before.lines.filter({ target.contains($0.frequency) }).max(by: { $0.levelDB < $1.levelDB }),
              line.heightDB >= minimumHeightDB else { return .failure(.noLine) }
        let base = 4 * before.binWidth
        // The same line at the end: how it changed by itself.
        let near = after.lines.filter { abs($0.frequency - line.frequency) <= maximumDrift + base && abs($0.levelDB - line.levelDB) <= levelToleranceDB }
        guard let last = near.min(by: { abs($0.frequency - line.frequency) < abs($1.frequency - line.frequency) }) else {
            return .failure(.cameAndWent)
        }
        let drift = last.frequency - line.frequency
        guard abs(drift) <= maximumDrift else { return .failure(.drifts) }
        let tolerance = base + 0.5 * abs(drift)
        let duration = max(after.time - before.time, 1e-9)

        var fits: [Int] = []
        for k in multiples {
            let found = moved.allSatisfy { seen in
                let own = drift * (seen.time - before.time) / duration
                let expected = line.frequency + Double(k + 1) * (seen.center - before.center) + own
                guard seen.shows(expected) else { return false }
                return seen.lines.contains { abs($0.frequency - expected) <= tolerance && abs($0.levelDB - line.levelDB) <= levelToleranceDB }
            }
            if found { fits.append(k) }
        }
        return .success(Followed(line: line, drift: drift, multiples: moved.isEmpty ? [] : fits))
    }
}
