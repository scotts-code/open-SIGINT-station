// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One half of a site noise survey: the averaged spectrum with the antenna
/// connected or unplugged, and what was found in it.
public struct SiteNoiseMeasurement: Sendable, Equatable {
    public var spectrum: AveragedSpectrum
    /// The part inside the receiver's filters, hertz.
    public var range: ClosedRange<Double>
    public var centerFrequency: Double
    public var sampleRate: Double
    /// The gain and input it was measured at; both halves must match.
    public var conditions: String
    public var combs: [SpectralComb]
    /// Narrow lines outside every comb.
    public var lines: [SpectralLine]
    /// Level of the quiet parts of the spectrum per bin, dB: the 20th percentile.
    public var floorDB: Float

    /// - Parameter excluded: stretches left out, such as the receiver's center spike.
    public init(spectrum: AveragedSpectrum, range: ClosedRange<Double>, centerFrequency: Double, sampleRate: Double, conditions: String,
                excluded: [ClosedRange<Double>] = [], finder: CombFinder = CombFinder()) {
        self.spectrum = spectrum
        self.range = range
        self.centerFrequency = centerFrequency
        self.sampleRate = sampleRate
        self.conditions = conditions
        let found = finder.find(in: spectrum, range: range, excluded: excluded)
        combs = found.combs
        lines = found.otherLines
        let bins = Self.bins(of: range, in: spectrum)
        let sorted = spectrum.levelsDB[bins].filter(\.isFinite).sorted()
        floorDB = sorted.isEmpty ? -300 : sorted[sorted.count / 5]
    }

    static func bins(of range: ClosedRange<Double>, in spectrum: AveragedSpectrum) -> Range<Int> {
        let count = Double(spectrum.levelsDB.count)
        let low = Int(min(max(spectrum.bin(of: range.lowerBound).rounded(.up), 0), count))
        let high = Int(min(max(spectrum.bin(of: range.upperBound).rounded(.down) + 1, 0), count))
        return low ..< max(low, high)
    }

    /// Strongest bin within a few bins of a frequency, dB.
    func level(near frequency: Double) -> Float? {
        let bin = Int(spectrum.bin(of: frequency).rounded())
        let near = max(bin - 2, 0) ..< min(bin + 3, spectrum.levelsDB.count)
        return near.isEmpty ? nil : spectrum.levelsDB[near].max()
    }
}

/// A wide stretch that stands above the quiet parts of the spectrum.
public struct WideSignal: Sendable, Equatable, Codable {
    public var range: ClosedRange<Double>
    /// Height of its median above the quiet parts, dB.
    public var heightDB: Float
    public init(range: ClosedRange<Double>, heightDB: Float) {
        self.range = range
        self.heightDB = heightDB
    }
    public var center: Double { (range.lowerBound + range.upperBound) / 2 }
    public var width: Double { range.upperBound - range.lowerBound }
}

/// What unplugging the antenna tells: which signals the receiver makes
/// itself, and which arrive through the antenna connection. Of those,
/// combs are put down as local interference unless they fit broadcast
/// channels; single lines and wide signals can be either, and are listed as
/// arriving by the antenna without claiming more.
public struct SiteNoiseReport: Sendable, Equatable {
    public enum Problem: Error, Sendable, Equatable {
        /// Tuned or sampled differently, so the two can't be compared.
        case differentTuning
        /// Gain or input changed in between.
        case differentConditions
    }

    /// What the noise floor with the antenna is made of.
    public enum FloorVerdict: String, Sendable, Codable {
        /// The antenna adds nothing: the receiver's own noise is the limit.
        case receiverLimited
        /// Both matter.
        case mixed
        /// Noise from outside is well above the receiver's own.
        case externalNoise
    }

    /// Rise of the floor with the antenna connected, dB.
    public var floorRiseDB: Float
    public var floorVerdict: FloorVerdict
    /// Combs that arrive through the antenna connection.
    public var localCombs: [SpectralComb]
    /// Combs that fit broadcast channels: stations, not noise.
    public var stationCombs: [SpectralComb]
    /// Combs that stay with the antenna unplugged.
    public var receiverCombs: [SpectralComb]
    /// Lines that stay with the antenna unplugged: the receiver's own (or
    /// getting in through its power and USB cables).
    public var receiverLines: [SpectralLine]
    /// Single lines that go when the antenna does.
    public var antennaLines: [SpectralLine]
    /// Wide signals and raised noise that go when the antenna does.
    public var wideSignals: [WideSignal]
    /// Nothing changed at all: the antenna may still have been connected,
    /// or it was not working in the first place.
    public var nothingChanged: Bool

    /// How much a line may change between the halves and still count as the
    /// receiver's own, dB.
    static let sameLevelDB: Float = 6

    public init(connected: SiteNoiseMeasurement, unplugged: SiteNoiseMeasurement) throws {
        guard abs(connected.centerFrequency - unplugged.centerFrequency) < 1, connected.sampleRate == unplugged.sampleRate,
              connected.spectrum.levelsDB.count == unplugged.spectrum.levelsDB.count else { throw Problem.differentTuning }
        guard connected.conditions == unplugged.conditions else { throw Problem.differentConditions }
        let tolerance = 3 * connected.spectrum.binWidth

        floorRiseDB = connected.floorDB - unplugged.floorDB
        floorVerdict = floorRiseDB < 1 ? .receiverLimited : (floorRiseDB < 6 ? .mixed : .externalNoise)

        // A comb stays when the unplugged spectrum still shows it, even too
        // weakly to be found on its own.
        let finder = CombFinder()
        var local: [SpectralComb] = [], stations: [SpectralComb] = []
        // Set by set: a receiver can share a rate with something outside.
        for comb in connected.combs.flatMap(\.sets) {
            if unplugged.combs.flatMap(\.sets).contains(where: { $0.isSameComb(as: comb, toleranceHz: tolerance) }) { continue }
            let left = finder.height(of: comb, in: unplugged.spectrum, range: unplugged.range) ?? 0
            // Heights are above each half's own floor; compare levels.
            let before = comb.typicalLevelDB, after = unplugged.floorDB + left
            if left >= 3, before - after < Self.sameLevelDB { continue }
            if CombCauses.suggest(for: comb).first?.kind == .broadcastChannels { stations.append(comb) } else { local.append(comb) }
        }
        localCombs = SpectralComb.grouped(local)
        stationCombs = SpectralComb.grouped(stations)
        receiverCombs = unplugged.combs
        receiverLines = unplugged.lines
        antennaLines = connected.lines.filter { line in
            guard !unplugged.lines.contains(where: { abs($0.frequency - line.frequency) <= tolerance }),
                  let after = unplugged.level(near: line.frequency) else { return false }
            return line.levelDB - after >= Self.sameLevelDB
        }
        wideSignals = Self.wide(connected, unplugged)
        nothingChanged = abs(floorRiseDB) < 0.5 && local.isEmpty && stations.isEmpty && antennaLines.isEmpty && wideSignals.isEmpty
    }

    /// Stretches at least 1/150 of the range wide whose median stands 4 dB
    /// above the quiet parts with the antenna and 3 dB above the same
    /// stretch without it.
    private static func wide(_ connected: SiteNoiseMeasurement, _ unplugged: SiteNoiseMeasurement) -> [WideSignal] {
        let bins = SiteNoiseMeasurement.bins(of: connected.range, in: connected.spectrum)
        let columns = 300
        let per = bins.count / columns
        guard per >= 4 else { return [] }
        func median(_ m: SiteNoiseMeasurement, _ column: Int) -> Float {
            let start = bins.lowerBound + column * per
            return m.spectrum.levelsDB[start ..< start + per].sorted()[per / 2]
        }
        let with = (0 ..< columns).map { median(connected, $0) }
        let without = (0 ..< columns).map { median(unplugged, $0) }
        // The 20th percentile again, but of the column medians, so that a
        // bin's scatter doesn't count.
        let floor = with.sorted()[columns / 5]
        var found: [WideSignal] = []
        var column = 0
        while column < columns {
            guard with[column] - floor >= 4, with[column] - without[column] >= 3 else { column += 1; continue }
            var end = column
            while end + 1 < columns, with[end + 1] - floor >= 4 { end += 1 }
            if end > column {
                let heights = with[column ... end].map { $0 - floor }.sorted()
                let low = connected.spectrum.frequency(ofBin: Double(bins.lowerBound + column * per) - 0.5)
                let high = connected.spectrum.frequency(ofBin: Double(bins.lowerBound + (end + 1) * per) - 0.5)
                found.append(WideSignal(range: low ... high, heightDB: heights[heights.count / 2]))
            }
            column = end + 1
        }
        return found
    }
}

/// A line the receiver made with no antenna connected.
public struct ReceiverOwnLine: Sendable, Equatable, Codable {
    public var frequency: Double
    public var levelDB: Float
    /// Where the receiver was tuned when it was learned: most of a
    /// receiver's own lines move when it is retuned.
    public var tunedTo: Double
    public var sampleRate: Double

    public init(frequency: Double, levelDB: Float, tunedTo: Double, sampleRate: Double) {
        self.frequency = frequency
        self.levelDB = levelDB
        self.tunedTo = tunedTo
        self.sampleRate = sampleRate
    }
}

/// The lines each receiver was found to make itself.
///
/// A line is recognized again at the tuning it was learned at. One learned
/// at the same frequency from two different tunings stays put, so it is
/// recognized everywhere.
public struct ReceiverOwnLines: Sendable, Equatable, Codable {
    /// By receiver profile id.
    public private(set) var byReceiver: [String: [ReceiverOwnLine]] = [:]
    /// Rules confirmed with Check Signal, by receiver profile id.
    public private(set) var patterns: [String: [ClockPattern]] = [:]
    public static let maximumPerReceiver = 2_000

    public init() {}

    /// What is known of one receiver.
    public init(receiver: String, lines: [ReceiverOwnLine], patterns: [ClockPattern]) {
        if !lines.isEmpty { byReceiver[receiver] = lines }
        if !patterns.isEmpty { self.patterns[receiver] = patterns }
    }

    private enum CodingKeys: String, CodingKey { case byReceiver, patterns }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        byReceiver = try values.decode([String: [ReceiverOwnLine]].self, forKey: .byReceiver)
        // Not in files from before Check Signal.
        patterns = try values.decodeIfPresent([String: [ClockPattern]].self, forKey: .patterns) ?? [:]
    }

    /// Adds a rule, in place of the same one confirmed before.
    public mutating func add(_ pattern: ClockPattern, receiver: String) {
        var all = patterns[receiver] ?? []
        if let i = all.firstIndex(where: { $0.id == pattern.id }) { all[i] = pattern } else { all.append(pattern) }
        patterns[receiver] = all
    }

    public mutating func remove(pattern id: ClockPattern.ID, receiver: String) {
        patterns[receiver]?.removeAll { $0.id == id }
        if patterns[receiver]?.isEmpty == true { patterns[receiver] = nil }
    }

    /// Replaces what was known at this tuning.
    public mutating func learn(_ lines: [SpectralLine], receiver: String, tunedTo: Double, sampleRate: Double) {
        var kept = (byReceiver[receiver] ?? []).filter { !(abs($0.tunedTo - tunedTo) < 1 && $0.sampleRate == sampleRate) }
        kept += lines.map { ReceiverOwnLine(frequency: $0.frequency, levelDB: $0.levelDB, tunedTo: tunedTo, sampleRate: sampleRate) }
        if kept.count > Self.maximumPerReceiver { kept.removeFirst(kept.count - Self.maximumPerReceiver) }
        byReceiver[receiver] = kept
    }

    /// Learned lines that keep their frequency at every tuning, hertz: those
    /// seen at one frequency from two tunings.
    public func steady(receiver: String, in range: ClosedRange<Double>) -> [Double] {
        let all = (byReceiver[receiver] ?? []).filter { range.contains($0.frequency) }
        var out: [Double] = []
        for line in all where !out.contains(where: { abs($0 - line.frequency) < 100 }) {
            if all.contains(where: { abs($0.tunedTo - line.tunedTo) >= 1 && abs($0.frequency - line.frequency) <= max(100, line.frequency * 1e-6) }) {
                out.append(line.frequency)
            }
        }
        return out.sorted()
    }

    public mutating func forget(receiver: String) { byReceiver[receiver] = nil }

    /// The receiver's own lines to expect at a tuning, hertz.
    public func expected(receiver: String, tunedTo: Double, sampleRate: Double) -> [Double] {
        let all = byReceiver[receiver] ?? []
        var out: [Double] = []
        for line in all {
            let here = abs(line.tunedTo - tunedTo) < 1 && line.sampleRate == sampleRate
            let fixed = here ? false : all.contains {
                abs($0.tunedTo - line.tunedTo) >= 1 && abs($0.frequency - line.frequency) <= max(100, line.frequency * 1e-6)
            }
            guard here || fixed, abs(line.frequency - tunedTo) <= sampleRate / 2 else { continue }
            if !out.contains(where: { abs($0 - line.frequency) < 100 }) { out.append(line.frequency) }
        }
        return out.sorted()
    }
}
