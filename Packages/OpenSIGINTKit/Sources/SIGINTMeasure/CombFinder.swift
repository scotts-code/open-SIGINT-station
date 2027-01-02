// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A power spectrum averaged over many frames: what the comb finder and the
/// site noise survey work on.
public struct AveragedSpectrum: Sendable, Equatable, Codable {
    /// Mean power per bin, dB, lowest frequency first.
    public var levelsDB: [Float]
    /// Frequency at the middle of bin 0, hertz.
    public var lowestFrequency: Double
    public var binWidth: Double
    /// Frames averaged.
    public var averages: Int

    public init(levelsDB: [Float], lowestFrequency: Double, binWidth: Double, averages: Int) {
        self.levelsDB = levelsDB
        self.lowestFrequency = lowestFrequency
        self.binWidth = binWidth
        self.averages = averages
    }

    /// Frequency of a (possibly fractional) bin, hertz.
    public func frequency(ofBin bin: Double) -> Double { lowestFrequency + bin * binWidth }
    /// The (fractional) bin of a frequency.
    public func bin(of frequency: Double) -> Double { (frequency - lowestFrequency) / binWidth }

    /// The same spectrum with every `factor` bins averaged into one (power,
    /// not dB): lines that wander or are broad stand out better.
    public func decimated(by factor: Int) -> AveragedSpectrum {
        guard factor > 1, levelsDB.count >= factor else { return self }
        let count = levelsDB.count / factor
        var out = [Float](repeating: 0, count: count)
        for i in 0 ..< count {
            var sum = 0.0
            for j in 0 ..< factor { sum += pow(10, Double(levelsDB[i * factor + j]) / 10) }
            out[i] = Float(10 * log10(max(sum / Double(factor), 1e-30)))
        }
        return AveragedSpectrum(levelsDB: out, lowestFrequency: lowestFrequency + Double(factor - 1) / 2 * binWidth,
                                binWidth: binWidth * Double(factor), averages: averages * factor)
    }
}

/// A narrow line in a spectrum.
public struct SpectralLine: Sendable, Equatable, Codable {
    /// Hertz, interpolated between bins.
    public var frequency: Double
    /// Level of its strongest bin, dB.
    public var levelDB: Float
    /// Height above the local floor, dB.
    public var heightDB: Float

    public init(frequency: Double, levelDB: Float, heightDB: Float) {
        self.frequency = frequency
        self.levelDB = levelDB
        self.heightDB = heightDB
    }
}

/// Whether a comb's lines sit on exact multiples of its spacing.
public enum CombAlignment: String, Sendable, Codable {
    /// Every line is a harmonic of the spacing: one oscillator at that rate.
    case harmonics
    /// Evenly spaced but shifted: something at the spacing's rate modulates
    /// a carrier or a clock.
    case shifted
    /// The spacing isn't known well enough to tell at this frequency.
    case unknown
}

/// Evenly spaced lines from one source.
public struct SpectralComb: Sendable, Equatable, Codable {
    /// Distance between neighboring lines, hertz. The uncertainty is the
    /// fit's; the receiver's clock error adds its parts per million.
    public var spacing: MeasuredValue
    /// A frequency the comb passes through, hertz: every line is a whole
    /// number of spacings from it.
    public var anchor: Double
    /// The lines found, lowest first.
    public var lines: [SpectralLine]
    /// Lines the spacing predicts where one as strong as the comb's typical
    /// line would show.
    public var expectedLines: Int
    /// log10 of the probability that unrelated lines fall this evenly by
    /// chance, after allowing for every spacing tried.
    public var log10Chance: Double
    public var alignment: CombAlignment
    /// More sets of lines at the same spacing (or a small multiple of it),
    /// shifted against this one. A source that mixes two rates makes several.
    /// Never nested.
    public var companions: [SpectralComb] = []

    public init(spacing: MeasuredValue, anchor: Double, lines: [SpectralLine], expectedLines: Int, log10Chance: Double,
                alignment: CombAlignment) {
        self.spacing = spacing
        self.anchor = anchor
        self.lines = lines
        self.expectedLines = expectedLines
        self.log10Chance = log10Chance
        self.alignment = alignment
    }

    /// From the lowest line found to the highest, hertz.
    public var range: ClosedRange<Double> { (lines.first?.frequency ?? anchor) ... (lines.last?.frequency ?? anchor) }
    /// This set of lines, then its companions.
    public var sets: [SpectralComb] {
        var own = self
        own.companions = []
        return [own] + companions
    }
    /// The lines found in every set, lowest first.
    public var allLines: [SpectralLine] {
        companions.isEmpty ? lines : sets.flatMap(\.lines).sorted { $0.frequency < $1.frequency }
    }
    /// From the lowest line found in any set to the highest, hertz.
    public var fullRange: ClosedRange<Double> {
        companions.reduce(range) { min($0.lowerBound, $1.range.lowerBound) ... max($0.upperBound, $1.range.upperBound) }
    }
    /// Median height of the lines above the floor, dB.
    public var typicalHeightDB: Float { Self.median(lines.map(\.heightDB)) }
    /// Median level of the lines, dB.
    public var typicalLevelDB: Float { Self.median(lines.map(\.levelDB)) }

    /// The comb line nearest a frequency (found or not), hertz.
    public func nearestLine(to frequency: Double) -> Double {
        anchor + ((frequency - anchor) / spacing.value).rounded() * spacing.value
    }

    /// Every predicted line within a range, hertz.
    public func predictedLines(in range: ClosedRange<Double>) -> [Double] {
        guard spacing.value > 0 else { return [] }
        let first = ((range.lowerBound - anchor) / spacing.value).rounded(.up)
        let last = ((range.upperBound - anchor) / spacing.value).rounded(.down)
        guard first <= last, last - first < 100_000 else { return [] }
        return (Int(first) ... Int(last)).map { anchor + Double($0) * spacing.value }
    }

    /// True when both are the same comb measured twice: spacings and lines agree.
    public func isSameComb(as other: SpectralComb, toleranceHz: Double) -> Bool {
        let count = max((range.upperBound - range.lowerBound) / spacing.value, 1)
        guard abs(spacing.value - other.spacing.value) * count <= 2 * toleranceHz + 3 * count * other.spacing.standardUncertainty
        else { return false }
        let middle = (range.lowerBound + range.upperBound) / 2
        return abs(nearestLine(to: middle) - other.nearestLine(to: nearestLine(to: middle))) <= toleranceHz
    }

    /// True when the spacings are equal, or one is a small multiple of the
    /// other, or both are parts of one finer comb: lines that are shifted but keep the same rate. Unrelated
    /// sources rarely agree this closely.
    public func sharesRate(with other: SpectralComb) -> Bool {
        let small = spacing.value <= other.spacing.value ? spacing : other.spacing
        let large = spacing.value <= other.spacing.value ? other.spacing : spacing
        guard small.value > 0 else { return false }
        let ratio = (large.value / small.value).rounded()
        guard ratio >= 1, ratio <= 8 else { return false }
        if sharesGrid(with: other) { return true }
        let error = 3 * quadratureSum(large.standardUncertainty, ratio * small.standardUncertainty)
        // A fit that slips from one set to the next is off by up to a
        // thousandth; a multiple has more ways to agree by luck.
        let slack = (ratio == 1 ? 1e-3 : 2e-4) * large.value
        return abs(large.value - ratio * small.value) <= min(max(error, slack), 3e-3 * large.value)
    }

    /// True when both are parts of one finer comb of which only some lines
    /// show: spacings such as 2:3 or 3:4, with the lines of both on the grid
    /// of their common divisor.
    func sharesGrid(with other: SpectralComb) -> Bool {
        let (small, large) = spacing.value <= other.spacing.value ? (self, other) : (other, self)
        for divisor in 2 ... 4 {
            let common = small.spacing.value / Double(divisor)
            let count = (large.spacing.value / common).rounded()
            guard count <= 8, abs(large.spacing.value - count * common) <= 1e-4 * large.spacing.value else { continue }
            let steps = (large.anchor - small.anchor) / common
            if abs(steps - steps.rounded()) <= 0.1 { return true }
        }
        return false
    }

    /// The same comb with the set `other` leads by in front, if it has it, so
    /// that a level followed from one measurement to the next is of one set.
    public func led(by other: SpectralComb, toleranceHz: Double) -> SpectralComb {
        var sets = sets
        guard let i = sets.firstIndex(where: { $0.isSameComb(as: other, toleranceHz: toleranceHz) }), i > 0 else { return self }
        var lead = sets.remove(at: i)
        lead.companions = sets
        return lead
    }

    /// One comb for each rate, its sets of lines together. The sets keep the
    /// order given within a rate; the smallest spacing leads.
    public static func grouped(_ combs: [SpectralComb]) -> [SpectralComb] {
        var out: [SpectralComb] = []
        for comb in combs {
            guard let i = out.firstIndex(where: { $0.sharesRate(with: comb) }) else { out.append(comb); continue }
            var sets = out[i].sets + comb.sets
            let smallest = sets.map(\.spacing.value).min() ?? 0
            let lead = sets.remove(at: sets.firstIndex { $0.spacing.value < 1.5 * smallest } ?? 0)
            out[i] = lead
            out[i].companions = sets
        }
        return out
    }

    /// True when most of the other comb's lines sit on this one's grid: a
    /// subset of the same lines (every sixth of them, say), or the same comb
    /// measured less well.
    public func covers(_ other: SpectralComb, toleranceHz: Double) -> Bool {
        // A tolerance near the spacing would take in anything.
        sets.contains { set in
            let tolerance = min(toleranceHz, set.spacing.value / 8)
            let on = other.lines.filter { abs(set.nearestLine(to: $0.frequency) - $0.frequency) <= tolerance }.count
            return !other.lines.isEmpty && Double(on) >= 0.7 * Double(other.lines.count)
        }
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }
}

/// What to look for.
public struct CombFinderSettings: Sendable, Equatable, Codable {
    /// A line stands this many standard deviations of the local noise above
    /// the local floor, and at least `minimumHeightDB`.
    public var thresholdSigma: Float = 5
    public var minimumHeightDB: Float = 1.5
    public var minimumLines = 5
    /// Share of the expected lines that must be there. Low, because a comb
    /// near the noise shows only its stronger lines. The chance test does
    /// the rest: were much more asked, a weak 8 kHz comb would fail while
    /// lucky subsets of its lines passed, at 48, 64 or 120 kHz.
    public var minimumFilled = 0.15
    /// Chance probability (log10, all trials counted) a comb must beat.
    public var maximumLog10Chance = -4.0
    /// Most sets of lines looked for. One source can make several.
    public var maximumCombs = 12
    /// Standard uncertainty of the receiver's frequency, parts per million.
    public var receiverPPM = 1.0

    public init() {}
}

/// Finds evenly spaced lines in an averaged spectrum: the signature of
/// switching power supplies, digital clocks and data links.
///
/// 1. Narrow lines are picked where a bin stands clear of the local median.
/// 2. Distances between pairs of lines vote for candidate spacings.
/// 3. Each candidate is grown outwards from a pair, refitting the spacing at
///    every line it meets, so it stays in step over hundreds of lines.
/// 4. The candidate least likely to be chance wins. That also settles the
///    ambiguity between a spacing, its half and its double: half predicts
///    lines that aren't there, double leaves half of them unexplained.
/// 5. Its lines are taken out and the search repeats.
/// 6. Sets of lines at one rate are reported as one comb.
public struct CombFinder: Sendable {
    public var settings: CombFinderSettings

    public init(settings: CombFinderSettings = CombFinderSettings()) { self.settings = settings }

    /// What one search found.
    public struct Result: Sendable, Equatable {
        /// Least likely to be chance first.
        public var combs: [SpectralComb] = []
        /// Narrow lines that belong to no comb, lowest first.
        public var otherLines: [SpectralLine] = []
        public init() {}
    }

    /// Bins the local floor is taken over.
    static let floorWindow = 129
    /// Most lines considered; beyond it the strongest are kept.
    static let maximumLineCount = 600
    /// How far a line may lie from its predicted place, bins.
    static let matchBins = 1.5

    /// - Parameters:
    ///   - range: the part inside the receiver's filters (nil: all of it).
    ///   - excluded: stretches to leave out, such as the receiver's center spike.
    ///   - straightened: the same time with a source's wander taken out.
    public func find(in spectrum: AveragedSpectrum, range: ClosedRange<Double>? = nil,
                     excluded: [ClosedRange<Double>] = [], straightened: AveragedSpectrum? = nil) -> Result {
        // Fine bins find steady lines and tell close ones apart; coarse bins
        // gather up lines that wander while they are averaged.
        var best = search(spectrum, range: range, excluded: excluded)
        var others = [4, 16].filter { spectrum.levelsDB.count / $0 >= 1_024 }.map { spectrum.decimated(by: $0) }
        // A source that wanders a lot only shows once that is taken out.
        if let straightened { others.append(straightened) }
        for (i, other) in others.enumerated() {
            let coarse = search(other, range: range, excluded: excluded)
            let tolerance = 2 * other.binWidth
            for comb in coarse.combs {
                if straightened != nil, i == others.count - 1 {
                    // A blurred version has a spacing of its own.
                    let blurred = best.combs.filter { $0.log10Chance > comb.log10Chance && $0.spacing.value > 0.9 * comb.spacing.value && $0.sharesRate(with: comb) }
                    best.combs.removeAll { blurred.contains($0) }
                }
                // Lines that jitter by more than a fine bin or two leave the
                // fine search with subsets; the coarse one sees them whole.
                let parts = best.combs.filter { comb.covers($0, toleranceHz: tolerance) }
                if let surest = parts.map(\.log10Chance).min(), comb.log10Chance < surest,
                   comb.lines.count > parts.map(\.lines.count).max() ?? 0 {
                    best.combs.removeAll { parts.contains($0) }
                    best.combs.append(comb)
                    best.otherLines.removeAll { abs(comb.nearestLine(to: $0.frequency) - $0.frequency) <= tolerance }
                    continue
                }
                // Every line of a comb already found, or of a multiple or
                // fraction of it, is on the finer comb's grid.
                let known = best.combs.contains { fine in
                    comb.lines.filter { abs(fine.nearestLine(to: $0.frequency) - $0.frequency) <= tolerance }.count * 2 > comb.lines.count
                }
                guard !known, best.combs.count < settings.maximumCombs else { continue }
                best.combs.append(comb)
                best.otherLines.removeAll { abs(comb.nearestLine(to: $0.frequency) - $0.frequency) <= tolerance }
            }
        }
        best.combs.sort { $0.log10Chance < $1.log10Chance }
        // What is left on a surer comb's grid belongs to it.
        var kept: [SpectralComb] = []
        for comb in best.combs where !kept.contains(where: { $0.covers(comb, toleranceHz: 5 * spectrum.binWidth) }) { kept.append(comb) }
        best.combs = SpectralComb.grouped(kept)
        return best
    }

    private func search(_ spectrum: AveragedSpectrum, range: ClosedRange<Double>?, excluded: [ClosedRange<Double>]) -> Result {
        var result = Result()
        guard let picker = LinePicker(spectrum, range: range, excluded: excluded, settings: settings) else { return result }
        var lines = picker.lines
        while result.combs.count < settings.maximumCombs, lines.count >= settings.minimumLines,
              let comb = bestComb(lines, picker: picker) {
            result.combs.append(comb)
            let tolerance = Self.matchBins * spectrum.binWidth
            lines.removeAll { abs(comb.nearestLine(to: $0.frequency) - $0.frequency) <= tolerance }
        }
        result.otherLines = lines
        return result
    }

    /// How far a comb's lines stand above the floor in a later spectrum,
    /// dB, averaged over its lines: this still reads when the
    /// single lines are too weak to pick out, so a source that was turned
    /// down can be followed. 0 means gone. Nil when none of it is in range.
    public func height(of comb: SpectralComb, in spectrum: AveragedSpectrum, range: ClosedRange<Double>? = nil,
                       excluded: [ClosedRange<Double>] = []) -> Float? {
        guard let picker = LinePicker(spectrum, range: range, excluded: excluded, settings: settings, pickLines: false) else { return nil }
        var ratios: [Double] = []
        let predicted = comb.predictedLines(in: comb.range)
        // Where fewer than half stood out, the median would read a gap.
        let places = comb.lines.count * 2 < predicted.count ? comb.lines.map { comb.nearestLine(to: $0.frequency) } : predicted
        for frequency in places {
            let bin = Int(spectrum.bin(of: frequency).rounded())
            guard picker.isUsable(bin) else { continue }
            ratios.append(pow(10, Double(picker.excess[bin]) / 10) - 1)
        }
        guard !ratios.isEmpty else { return nil }
        // The median shrugs off predicted lines that fall on a station.
        ratios.sort()
        return Float(10 * log10(max(1 + ratios[ratios.count / 2], 1)))
    }

    // MARK: One comb

    private struct Fit {
        var spacing: Double
        var anchor: Double
    }

    private func bestComb(_ lines: [SpectralLine], picker: LinePicker) -> SpectralComb? {
        let bins = lines.map { picker.spectrum.bin(of: $0.frequency) }
        let span = Double(picker.usable.count)
        let largest = span / Double(settings.minimumLines - 1)
        // Closer than this, the lines' own widths fill the gaps.
        let smallest = 12.0
        guard largest > smallest else { return nil }

        // Votes for each distance, to the nearest bin.
        var votes = [UInt16](repeating: 0, count: Int(largest) + 3)
        for i in bins.indices {
            for j in (i + 1) ..< max(bins.count, i + 1) {
                let d = bins[j] - bins[i]
                if d > largest { break }
                if d >= smallest { votes[Int(d.rounded())] &+= 1 }
            }
        }
        // A distance can straddle two bins, so neighbors count together.
        var smoothed: [(distance: Int, votes: Int)] = []
        for d in Int(smallest) ... Int(largest) {
            let total = Int(votes[d - 1]) + 2 * Int(votes[d]) + Int(votes[d + 1])
            if votes[d] >= 2 { smoothed.append((d, total)) }
        }
        smoothed.sort { $0.votes != $1.votes ? $0.votes > $1.votes : $0.distance < $1.distance }

        var best: SpectralComb?
        for candidate in smoothed.prefix(150) {
            var tried = 0
            // Pairs at this distance, spread over the span.
            let step = max(bins.count / 24, 1)
            for offset in 0 ..< step where tried < 6 {
                for i in stride(from: offset, to: bins.count, by: step) where tried < 6 {
                    let wanted = bins[i] + Double(candidate.distance)
                    guard let j = Self.nearest(bins, to: wanted), j != i, abs(bins[j] - wanted) <= 1 else { continue }
                    tried += 1
                    guard let fit = grow(from: bins[i], spacing: bins[j] - bins[i], bins: bins, usable: picker.usable) else { continue }
                    guard let comb = judge(fit, lines: lines, bins: bins, picker: picker) else { continue }
                    if comb.log10Chance < best?.log10Chance ?? settings.maximumLog10Chance { best = comb }
                }
            }
        }
        return best
    }

    /// Follows a comb outwards from one line, least-squares fitting the
    /// spacing as it goes.
    private func grow(from start: Double, spacing: Double, bins: [Double], usable: ClosedRange<Int>) -> Fit? {
        // Sums for the fit of position against line number.
        var n = 2.0, sm = 1.0, smm = 1.0, sy = spacing, smy = spacing
        var s = spacing, a = 0.0
        func outside(_ x: Double) -> Bool { x < Double(usable.lowerBound) - 1 || x > Double(usable.upperBound) + 1 }
        var up = 2, down = -1
        var upOpen = true, downOpen = true
        while upOpen || downOpen {
            for direction in [1, -1] {
                if direction == 1 ? !upOpen : !downOpen { continue }
                let m = direction == 1 ? up : down
                let predicted = start + a + Double(m) * s
                if outside(predicted) {
                    if direction == 1 { upOpen = false } else { downOpen = false }
                    continue
                }
                if direction == 1 { up += 1 } else { down -= 1 }
                // The prediction gets less sure with distance from the
                // lines already fitted.
                let mean = sm / n
                let spread = max(smm - n * mean * mean, 0.5)
                let doubt = 0.4 * (1 / n + (Double(m) - mean) * (Double(m) - mean) / spread).squareRoot()
                let tolerance = min(Self.matchBins + 2 * doubt, s / 5)
                guard let hit = Self.nearest(bins, to: predicted), abs(bins[hit] - predicted) <= tolerance else { continue }
                let y = bins[hit] - start
                n += 1
                sm += Double(m)
                smm += Double(m * m)
                sy += y
                smy += Double(m) * y
                let determinant = n * smm - sm * sm
                s = (n * smy - sm * sy) / determinant
                a = (sy - s * sm) / n
            }
        }
        return n >= Double(settings.minimumLines) && s > 0 ? Fit(spacing: s, anchor: start + a) : nil
    }

    /// Counts a fit's lines, refits it on them and works out how likely it
    /// is by chance.
    private func judge(_ fit: Fit, lines: [SpectralLine], bins: [Double], picker: LinePicker) -> SpectralComb? {
        let low = Double(picker.usable.lowerBound), high = Double(picker.usable.upperBound)
        var spacing = fit.spacing, anchor = fit.anchor
        var hits: [(m: Double, line: Int)] = []
        for pass in 0 ..< 2 {
            hits = []
            var m = ((low - anchor) / spacing).rounded(.up)
            while anchor + m * spacing <= high {
                let predicted = anchor + m * spacing
                if let i = Self.nearest(bins, to: predicted), abs(bins[i] - predicted) <= Self.matchBins { hits.append((m, i)) }
                m += 1
            }
            guard hits.count >= settings.minimumLines else { return nil }
            guard pass == 0 else { break }
            let n = Double(hits.count)
            let mean = hits.reduce(0) { $0 + $1.m } / n
            let center = hits.reduce(0) { $0 + bins[$1.line] } / n
            var sxy = 0.0, sxx = 0.0
            for h in hits {
                sxy += (h.m - mean) * (bins[h.line] - center)
                sxx += (h.m - mean) * (h.m - mean)
            }
            guard sxx > 0 else { return nil }
            spacing = sxy / sxx
            anchor = center - mean * spacing
        }

        // Expected: predicted places where the comb's typical line would show.
        let heights = hits.map { lines[$0.line].heightDB }.sorted()
        let typical = heights[heights.count / 2]
        var expected = 0
        var m = ((low - anchor) / spacing).rounded(.up)
        while anchor + m * spacing <= high {
            let bin = Int((anchor + m * spacing).rounded())
            if picker.isUsable(bin), picker.threshold(atBin: bin) <= typical { expected += 1 }
            m += 1
        }
        expected = max(expected, hits.count)
        // Look only at the stretch the comb covers: a source's lines can
        // die out before the edge of the span.
        let covered = Int((hits.last!.m - hits.first!.m).rounded()) + 1
        let slots = min(expected, covered)
        let filled = Double(hits.count) / Double(max(slots, hits.count))
        guard filled >= settings.minimumFilled else { return nil }

        // Chance that one slot holds an unrelated line, then a Chernoff
        // bound on this many hits, times every pair that was tried.
        // Lines are counted near each slot: a quiet gap between stations
        // can hold nearly all of them, and there they agree by luck more.
        let reach = max(Double(picker.usable.count) / 32, 1)
        var density = 0.0
        for k in 0 ..< covered {
            let place = anchor + (hits[0].m + Double(k)) * spacing
            let from = max(place - reach, low), to = min(place + reach, high)
            density += Double(Self.firstIndex(bins, atLeast: to) - Self.firstIndex(bins, atLeast: from)) / max(to - from, 1)
        }
        density = max(density / Double(covered), Double(lines.count) / Double(picker.usable.count))
        let p = min(max(density * (2 * Self.matchBins + 1), 1e-6), 0.5)
        let share = min(filled, 1 - 1e-9)
        guard share > p else { return nil }
        let divergence = share * log(share / p) + (1 - share) * log((1 - share) / (1 - p))
        let trials = Double(lines.count * lines.count) / 2 * Double(max(covered, 1))
        let chance = -Double(max(slots, hits.count)) * divergence / log(10) + log10(max(trials, 1))

        // Uncertainty of the spacing from the scatter about the fit.
        let n = Double(hits.count)
        let mean = hits.reduce(0) { $0 + $1.m } / n
        var squares = 0.0, sxx = 0.0
        for h in hits {
            let error = bins[h.line] - (anchor + h.m * spacing)
            squares += error * error
            sxx += (h.m - mean) * (h.m - mean)
        }
        let scatter = max((squares / max(n - 2, 1)).squareRoot(), 0.1)
        let width = picker.spectrum.binWidth
        let spacingHz = spacing * width
        let spacingError = scatter / sxx.squareRoot() * width
        // The line nearest the middle, where the fit is surest.
        let middle = picker.spectrum.frequency(ofBin: anchor + mean.rounded() * spacing)
        return SpectralComb(
            spacing: MeasuredValue(spacingHz, uncertainty: spacingError, unit: .hertz),
            anchor: middle,
            lines: hits.map { lines[$0.line] }, expectedLines: max(slots, hits.count), log10Chance: chance,
            alignment: alignment(middle: middle, middleError: scatter / n.squareRoot() * width, spacing: spacingHz,
                                 spacingError: spacingError))
    }

    /// Follows the comb from its line at `middle` down to 0 Hz: does it pass
    /// through it?
    func alignment(middle: Double, middleError: Double, spacing: Double, spacingError: Double) -> CombAlignment {
        guard middle > 0 else { return .unknown }
        let order = (middle / spacing).rounded()
        let error = quadratureSum(middleError, order * spacingError, middle * settings.receiverPPM * 1e-6)
        guard 3 * error < spacing / 10 else { return .unknown }
        return abs(middle - order * spacing) <= 3 * error ? .harmonics : .shifted
    }

    /// Index of the first value of a sorted array that is at least `target`.
    static func firstIndex(_ sorted: [Double], atLeast target: Double) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < target { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Index of the value nearest `target` in a sorted array.
    static func nearest(_ sorted: [Double], to target: Double) -> Int? {
        guard !sorted.isEmpty else { return nil }
        let low = firstIndex(sorted, atLeast: target)
        if low == sorted.count { return low - 1 }
        if low > 0, target - sorted[low - 1] < sorted[low] - target { return low - 1 }
        return low
    }
}

/// The narrow lines of a spectrum against its local floor.
struct LinePicker {
    let spectrum: AveragedSpectrum
    let usable: ClosedRange<Int>
    /// Level less the local median, dB (0 outside `usable`).
    private(set) var excess: [Float]
    private(set) var lines: [SpectralLine] = []
    private var masked: [ClosedRange<Int>] = []
    private var sigma: [Float] = []
    private let settings: CombFinderSettings
    private static let sigmaBlock = 512

    init?(_ spectrum: AveragedSpectrum, range: ClosedRange<Double>?, excluded: [ClosedRange<Double>], settings: CombFinderSettings,
          pickLines: Bool = true) {
        let count = spectrum.levelsDB.count
        guard count >= 256, spectrum.binWidth > 0 else { return nil }
        var low = 0, high = count - 1
        if let range {
            // Clamped as doubles first: a range far from the spectrum must
            // not overflow an integer.
            low = Int(min(max(spectrum.bin(of: range.lowerBound).rounded(.up), 0), Double(count)))
            high = Int(min(max(spectrum.bin(of: range.upperBound).rounded(.down), -1), Double(count - 1)))
        }
        guard high - low >= 255 else { return nil }
        self.spectrum = spectrum
        self.settings = settings
        usable = low ... high
        for zone in excluded {
            let a = spectrum.bin(of: zone.lowerBound), b = spectrum.bin(of: zone.upperBound)
            guard b >= Double(low), a <= Double(high) else { continue }
            masked.append(Int(max(a, 0)) ... Int(min(b.rounded(.up), Double(count - 1))))
        }

        // Local floor: a running median, kept as a sorted window.
        let levels = spectrum.levelsDB
        excess = [Float](repeating: 0, count: count)
        let half = CombFinder.floorWindow / 2
        var window = Array(levels[low ... min(low + half, high)]).map { $0.isFinite ? $0 : -300 }.sorted()
        func position(_ value: Float) -> Int {
            var a = 0, b = window.count
            while a < b {
                let m = (a + b) / 2
                if window[m] < value { a = m + 1 } else { b = m }
            }
            return a
        }
        for i in low ... high {
            let level = levels[i].isFinite ? levels[i] : -300
            excess[i] = level - window[window.count / 2]
            let entering = i + half + 1, leaving = i - half
            if entering <= high {
                let value = levels[entering].isFinite ? levels[entering] : -300
                window.insert(value, at: position(value))
            }
            if leaving >= low {
                let value = levels[leaving].isFinite ? levels[leaving] : -300
                window.remove(at: position(value))
            }
        }

        // Noise about the floor, per block, from the median absolute
        // deviation: larger on a station, so its ripple isn't taken for lines.
        var start = low
        while start <= high {
            let part = excess[start ... min(start + Self.sigmaBlock - 1, high)].map { abs($0) }.sorted()
            sigma.append(1.4826 * part[part.count / 2])
            start += Self.sigmaBlock
        }
        if sigma.count > 1, (high - low + 1) % Self.sigmaBlock < 64, (high - low + 1) % Self.sigmaBlock > 0 {
            sigma[sigma.count - 1] = sigma[sigma.count - 2]
        }
        if pickLines { pick() }
    }

    func isUsable(_ bin: Int) -> Bool { usable.contains(bin) && !masked.contains { $0.contains(bin) } }

    /// Height a line needs at a bin, dB.
    func threshold(atBin bin: Int) -> Float {
        let block = min(max((bin - usable.lowerBound) / Self.sigmaBlock, 0), sigma.count - 1)
        return max(settings.thresholdSigma * sigma[block], settings.minimumHeightDB)
    }

    /// A line that wandered while it was averaged is a ragged lump with
    /// several maxima: only the highest counts. Two maxima belong to one
    /// lump when the spectrum between them stays up.
    private static func oneLinePerLump(_ lines: [SpectralLine], excess: [Float], spectrum: AveragedSpectrum) -> [SpectralLine] {
        let reach = 64
        var kept: [(line: SpectralLine, bin: Int)] = []
        for line in lines {
            let bin = Int(spectrum.bin(of: line.frequency).rounded())
            if let last = kept.last, bin - last.bin <= reach,
               let dip = excess[last.bin ... bin].min(), dip > 0.3 * min(last.line.heightDB, line.heightDB) {
                if line.heightDB > last.line.heightDB { kept[kept.count - 1] = (line, bin) }
            } else {
                kept.append((line, bin))
            }
        }
        return kept.map(\.line)
    }

    private mutating func pick() {
        var i = usable.lowerBound + 2
        while i <= usable.upperBound - 2 {
            let height = excess[i]
            guard height >= threshold(atBin: i), isUsable(i), height >= excess[i - 1], height > excess[i + 1],
                  height >= excess[i - 2], height >= excess[i + 2] else { i += 1; continue }
            // Refined with a parabola through the dB values.
            let a = Double(excess[i - 1]), b = Double(height), c = Double(excess[i + 1])
            let curve = a - 2 * b + c
            let shift = curve < 0 ? min(max(0.5 * (a - c) / curve, -0.5), 0.5) : 0
            lines.append(SpectralLine(frequency: spectrum.frequency(ofBin: Double(i) + shift), levelDB: spectrum.levelsDB[i], heightDB: height))
            i += 3
        }
        lines = Self.oneLinePerLump(lines, excess: excess, spectrum: spectrum)
        if lines.count > CombFinder.maximumLineCount {
            lines = lines.sorted { $0.heightDB > $1.heightDB }.prefix(CombFinder.maximumLineCount).sorted { $0.frequency < $1.frequency }
        }
    }
}
