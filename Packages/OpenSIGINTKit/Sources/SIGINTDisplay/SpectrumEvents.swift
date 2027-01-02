// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Something worth a second look that the waterfall showed.
public enum SpectrumEventKind: String, CaseIterable, Sendable, Codable {
    /// The whole noise floor jumped for a moment: lightning, an electric
    /// fence, a switch or motor nearby.
    case impulse
    /// A signal appeared where the band had been quiet.
    case newCarrier
    /// A run of rises that share a band: one signal going on and off, such
    /// as a cellular carrier with its traffic, not separate impulses.
    case burstySignal

    public var name: String {
        switch self {
        case .burstySignal: return "Bursty signal"
        case .impulse: return "Broadband impulse"
        case .newCarrier: return "New carrier"
        }
    }
}

/// One marked event: when, where in the spectrum, and how strong.
public struct SpectrumEvent: Identifiable, Sendable, Equatable {
    public var id: Int
    public var kind: SpectrumEventKind
    public var channel: Int
    /// Wall-clock seconds since 2001-01-01, as `HistoryLine.time`.
    public var startTime: Double
    public var endTime: Double
    /// Display history line numbers.
    public var firstLine: Int
    public var lastLine: Int
    /// Sample indices covered (first sample of the first line to the last
    /// sample of the last line).
    public var firstSample: Int
    public var lastSample: Int
    public var sampleRate: Double
    /// Frequencies covered, hertz (absolute when the center is known).
    public var frequency: ClosedRange<Double>
    /// Highest rise above the background, dB.
    public var peakExcessDB: Float
    /// Strongest level seen, dBFS.
    public var peakLevelDB: Float
    /// Still going on.
    public var isOpen: Bool
    /// The bursts of a bursty signal, nil for the other kinds.
    public var bursts: Bursts?

    public struct Bursts: Sendable, Equatable {
        public var count: Int
        /// Seconds it was on, all bursts together.
        public var onSeconds: Double
        /// The impulses first marked that turned out to be its bursts.
        public var replaces: Set<Int>
        /// No edge was seen: the bursts reach across all that is received, so
        /// they can be one wider signal or repeated noise.
        public var fillsSpan = false
    }

    /// What it is called in lists.
    public var name: String { bursts?.fillsSpan == true ? "Bursts across the span" : kind.name }

    /// One signal with a place on the band: not an impulse, nor bursts
    /// whose edges were never seen.
    public var isOneSignal: Bool { kind != .impulse && bursts?.fillsSpan != true }

    /// Share of the time a bursty signal was on, 0 to 1.
    public var onShare: Double? {
        guard let bursts, duration > 0 else { return nil }
        return min(bursts.onSeconds / duration, 1)
    }

    public var duration: Double { max(endTime - startTime, 0) }
    public var bandwidth: Double { frequency.upperBound - frequency.lowerBound }
    public var centerFrequency: Double { (frequency.lowerBound + frequency.upperBound) / 2 }
}

/// Marks broadband impulses and new carriers in the stream of spectrum
/// lines, as they arrive.
///
/// Impulses: the median level across the usable band (the outer 5% each
/// side is left out, where the anti-alias filter rolls off) rises above its
/// slowly tracked baseline by `impulseThresholdDB`. A broadband burst lifts
/// the whole floor, so the median moves, while narrow signals coming and
/// going do not move it.
///
/// Bursty signals: impulses that keep rising in the same band are one signal
/// going on and off (`BurstRun`), listed once in place of its bursts.
///
/// New carriers: each column keeps a slow background (an exponential
/// average over `backgroundSeconds`). A column whose smoothed level stays
/// `carrierThresholdDB` above that background for `carrierSeconds` is a new
/// signal; neighbouring columns join the same event. Signals present from
/// the start become part of the background and are not marked. While a
/// carrier is marked its columns' background is held, so a long carrier is
/// one event that ends when it goes away.
public struct SpectrumEventDetector: Sendable {
    public var impulseThresholdDB: Float = 3
    public var carrierThresholdDB: Float = 10
    public var carrierSeconds: Double = 1
    public var backgroundSeconds: Double = 60
    /// Seconds after a start or retune before anything is marked.
    public var warmUpSeconds: Double = 2
    /// Columns the detector works on.
    public var columns = 1_024
    /// Share of the span inside the receiver's filters; the rest (the
    /// roll-off at both edges) is ignored, so the falling floor there is
    /// not marked as carriers or impulses.
    public var usableFraction: Double = 0.9
    /// The receiver's center spike (`ReceiverCenter`), absolute hertz: read
    /// as noise, so it is never marked. Nil for receivers without one.
    public var centerExclusion: ClosedRange<Double>?
    /// Background zones (absolute frequencies, hertz). When set, impulses are
    /// judged on the median of the zones' bins alone, so strong signals
    /// elsewhere in the band cannot mask a small broadband rise.
    public var zones: [ClosedRange<Double>] = []
    /// Which detectors run. One that is off does no work and ends its open events.
    public var detectImpulses = true
    public var detectCarriers = true
    /// New carriers narrower than this are not marked (0 marks any width).
    public var carrierMinimumBandwidthHz: Double = 0

    private var nextID = 1
    private var axis: (Double?, Double, Int) = (nil, 0, -1)
    private var warmUpLines = 0
    private var linesSeen = 0
    private var baselineMedian: Float?
    private var background: [Float] = []
    private var smoothed: [Float] = []
    private var aboveCount: [Int] = []
    private var heldBy: [Int] = []
    private var impulse: SpectrumEvent?
    private var blockBaseline: [Float] = []
    private var runs = BurstRun()
    private var carriers: [Int: SpectrumEvent] = [:]
    private var carrierQuiet: [Int: Int] = [:]

    public init() {}

    /// Forgets everything, as after a retune.
    public mutating func reset() {
        axis = (nil, 0, -1)
        baselineMedian = nil
        blockBaseline = []
        runs = BurstRun()
        background = []
        smoothed = []
        aboveCount = []
        heldBy = []
        impulse = nil
        carriers = [:]
        carrierQuiet = [:]
        linesSeen = 0
    }

    /// Takes one spectrum line (dBFS, lowest frequency first). Returns the
    /// events that started, changed or ended with it.
    public mutating func process(_ powerDB: [Float], line: Int, time: Double, sampleIndex: Int, samplesPerLine: Int,
                                 channel: Int, centerFrequency: Double?, sampleRate: Double,
                                 linesPerSecond: Double) -> [SpectrumEvent] {
        guard !powerDB.isEmpty, sampleRate > 0 else { return [] }
        let powerDB = centerExclusion.map {
            ReceiverCenter.masked(powerDB, span: ReceiverCenter.span(center: centerFrequency, sampleRate: sampleRate), zone: $0)
        } ?? powerDB
        var changed: [SpectrumEvent] = []
        if axis.0 != centerFrequency || axis.1 != sampleRate || axis.2 != channel {
            changed += closeAll(time: time, line: line - 1, sampleIndex: sampleIndex - samplesPerLine)
            reset()
            axis = (centerFrequency, sampleRate, channel)
        }
        changed += stopDisabled(time: time, line: line - 1, sampleIndex: sampleIndex - samplesPerLine)
        guard detectImpulses || detectCarriers else { return changed }
        let rate = max(linesPerSecond, 0.1)
        warmUpLines = Int(warmUpSeconds * rate)
        let width = min(columns, powerDB.count)
        let peaks = width == powerDB.count
            ? powerDB
            : WaterfallHistory.decimate(powerDB, binRange: 0 ... Double(powerDB.count), columns: width)
        let edgeShare = min(max((1 - usableFraction) / 2, 0.02), 0.4)
        let edge = Int(Double(width) * edgeShare)
        let usable = edge ..< max(width - edge, edge + 1)
        let binEdge = Int(Double(powerDB.count) * edgeShare)
        let center = centerFrequency ?? 0
        let median = detectImpulses
            ? Self.zoneMedian(powerDB, zones: zones, center: center, sampleRate: sampleRate)
                ?? Self.median(powerDB, from: binEdge, to: powerDB.count - binEdge)
            : 0
        let perColumn = sampleRate / Double(width)
        func frequency(ofColumn c: Int) -> Double { center - sampleRate / 2 + (Double(c) + 0.5) * perColumn }
        // The event may have begun anywhere since the previous line.
        let samplesBetweenLines = max(Int(sampleRate / max(linesPerSecond, 0.1)), samplesPerLine)
        let firstSample = sampleIndex - samplesBetweenLines

        if detectCarriers && background.count != width {
            background = peaks
            smoothed = peaks
            aboveCount = [Int](repeating: 0, count: width)
            heldBy = [Int](repeating: 0, count: width)
        }
        linesSeen += 1
        let warming = linesSeen <= warmUpLines

        // Impulse.
        let blocks = detectImpulses ? Self.blockLevels(powerDB, from: binEdge, to: powerDB.count - binEdge) : []
        if blockBaseline.count != blocks.count { blockBaseline = blocks }
        let baseline = baselineMedian ?? median
        let rise = median - baseline
        var inImpulse = false
        if !detectImpulses {
            // Off: nothing to judge.
        } else if !warming && rise >= impulseThresholdDB {
            inImpulse = true
            var low = Int.max, high = Int.min
            let haveBackground = background.count == width
            for c in usable where peaks[c] - (haveBackground ? background[c] : baseline) >= impulseThresholdDB {
                low = min(low, c)
                high = max(high, c)
            }
            if low > high { low = usable.lowerBound; high = usable.upperBound - 1 }
            let range = (frequency(ofColumn: low) - perColumn / 2) ... (frequency(ofColumn: high) + perColumn / 2)
            let peakLevel = peaks.max() ?? median
            let band = BurstRun.band(rises: zip(blocks, blockBaseline).map { $0 - $1 }, over: rise / 2, levels: blocks)
            let share = Double(powerDB.count - 2 * binEdge) / Double(max(blocks.count, 1)) * sampleRate / Double(powerDB.count)
            let bottom = center - sampleRate / 2 + Double(binEdge) * sampleRate / Double(powerDB.count)
            if let open = runs.extend(band: band, blocks: blocks.count, rise: rise, level: peakLevel, time: time, line: line,
                                      sampleIndex: sampleIndex, secondsPerLine: 1 / rate,
                                      frequency: { bottom + Double($0) * share }) {
                // A click that ran into a burst ends where the burst goes on.
                if var click = impulse {
                    click.isOpen = false
                    impulse = nil
                    runs.forget()
                    changed.append(click)
                }
                changed.append(open)
            } else if var open = impulse {
                runs.see(band: band, rise: rise)
                open.endTime = time
                open.lastLine = line
                open.lastSample = sampleIndex
                open.frequency = min(open.frequency.lowerBound, range.lowerBound) ... max(open.frequency.upperBound, range.upperBound)
                open.peakExcessDB = max(open.peakExcessDB, rise)
                open.peakLevelDB = max(open.peakLevelDB, peakLevel)
                impulse = open
                changed.append(open)
            } else {
                runs.start(band: band, rise: rise)
                let event = SpectrumEvent(id: takeID(), kind: .impulse, channel: channel, startTime: time - 1 / rate, endTime: time,
                                          firstLine: line, lastLine: line, firstSample: firstSample, lastSample: sampleIndex,
                                          sampleRate: sampleRate, frequency: range, peakExcessDB: rise, peakLevelDB: peakLevel,
                                          isOpen: true)
                impulse = event
                changed.append(event)
            }
        } else {
            if var open = impulse {
                open.isOpen = false
                impulse = nil
                changed.append(open)
                let first = binEdge, perBin = sampleRate / Double(powerDB.count), id = nextID
                let perBlock = Double(powerDB.count - 2 * binEdge) / Double(max(blocks.count, 1))
                if let run = runs.end(open, id: id, blocks: blocks.count, frequency: { block in
                    center - sampleRate / 2 + (Double(first) + Double(block) * perBlock) * perBin
                }) {
                    nextID += 1
                    changed.append(run)
                }
            }
            if let ended = runs.quiet(at: time) { changed.append(ended) }
            let alpha = Float(warming ? 0.2 : 1 / (10 * rate))
            for i in blocks.indices { blockBaseline[i] += alpha * (blocks[i] - blockBaseline[i]) }
            baselineMedian = baseline + alpha * (median - baseline)
        }

        // Carriers. Impulse lines would make every column jump: skip them.
        if !inImpulse && detectCarriers {
            let slow = Float(warming ? 0.2 : 1 / (backgroundSeconds * rate))
            let needed = max(Int(carrierSeconds * rate), 1)
            for c in 0 ..< width {
                smoothed[c] += 0.3 * (peaks[c] - smoothed[c])
                let excess = smoothed[c] - background[c]
                if !warming && usable.contains(c) && excess >= carrierThresholdDB {
                    aboveCount[c] += 1
                } else {
                    aboveCount[c] = 0
                }
                if heldBy[c] == 0 { background[c] += slow * (peaks[c] - background[c]) }
            }
            changed += updateCarriers(needed: needed, line: line, time: time, sampleIndex: sampleIndex,
                                      firstSample: firstSample, rate: rate, channel: channel, sampleRate: sampleRate,
                                      perColumn: perColumn, frequency: frequency)
        }
        return changed
    }

    /// Ends every open event, as when the stream stops.
    public mutating func closeAll(time: Double, line: Int, sampleIndex: Int) -> [SpectrumEvent] {
        var out: [SpectrumEvent] = []
        if var open = impulse {
            open.isOpen = false
            out.append(open)
        }
        for (_, var event) in carriers.sorted(by: { $0.key < $1.key }) {
            event.isOpen = false
            out.append(event)
        }
        if let run = runs.close() { out.append(run) }
        impulse = nil
        carriers = [:]
        carrierQuiet = [:]
        for c in heldBy.indices { heldBy[c] = 0 }
        return out
    }

    /// Ends the open events of detectors that were switched off, and
    /// forgets their state so they start fresh when switched back on.
    private mutating func stopDisabled(time: Double, line: Int, sampleIndex: Int) -> [SpectrumEvent] {
        var out: [SpectrumEvent] = []
        if !detectImpulses {
            if var open = impulse {
                open.isOpen = false
                out.append(open)
                impulse = nil
            }
            if let run = runs.close() { out.append(run) }
            baselineMedian = nil
            blockBaseline = []
        }
        if !detectCarriers, !background.isEmpty || !carriers.isEmpty {
            for (_, var event) in carriers.sorted(by: { $0.key < $1.key }) {
                event.isOpen = false
                out.append(event)
            }
            carriers = [:]
            carrierQuiet = [:]
            background = []
            smoothed = []
            aboveCount = []
            heldBy = []
        }
        return out
    }

    private mutating func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private mutating func updateCarriers(needed: Int, line: Int, time: Double, sampleIndex: Int, firstSample: Int, rate: Double,
                                         channel: Int, sampleRate: Double, perColumn: Double,
                                         frequency: (Int) -> Double) -> [SpectrumEvent] {
        var changed: [SpectrumEvent] = []
        let width = smoothed.count
        // New ones: a run of columns that has stayed high long enough.
        var c = 0
        while c < width {
            guard aboveCount[c] >= needed, heldBy[c] == 0 else { c += 1; continue }
            var low = c, high = c
            while low > 0 && aboveCount[low - 1] > 0 && heldBy[low - 1] == 0 { low -= 1 }
            while high < width - 1 && aboveCount[high + 1] > 0 && heldBy[high + 1] == 0 { high += 1 }
            if Double(high - low + 1) * perColumn < carrierMinimumBandwidthHz {
                c = high + 1
                continue
            }
            var excess: Float = 0
            var level: Float = -300
            for k in low ... high {
                excess = max(excess, smoothed[k] - background[k])
                level = max(level, smoothed[k])
            }
            let id = takeID()
            let range = (frequency(low) - perColumn / 2) ... (frequency(high) + perColumn / 2)
            let start = time - Double(needed) / rate
            let event = SpectrumEvent(id: id, kind: .newCarrier, channel: channel, startTime: start, endTime: time,
                                      firstLine: line - needed + 1, lastLine: line,
                                      firstSample: firstSample - (needed - 1) * (sampleIndex - firstSample),
                                      lastSample: sampleIndex, sampleRate: sampleRate, frequency: range,
                                      peakExcessDB: excess, peakLevelDB: level, isOpen: true)
            for k in low ... high { heldBy[k] = id }
            carriers[id] = event
            carrierQuiet[id] = 0
            changed.append(event)
            c = high + 1
        }
        // Open ones: still there, or gone for a second.
        for id in carriers.keys.sorted() {
            guard var event = carriers[id] else { continue }
            var stillThere = false
            var excess: Float = -300
            for k in 0 ..< width where heldBy[k] == id {
                let e = smoothed[k] - background[k]
                excess = max(excess, e)
                if e >= carrierThresholdDB / 2 { stillThere = true }
            }
            if stillThere {
                carrierQuiet[id] = 0
                event.endTime = time
                event.lastLine = line
                event.lastSample = sampleIndex
                event.peakExcessDB = max(event.peakExcessDB, excess)
                carriers[id] = event
            } else {
                let quiet = (carrierQuiet[id] ?? 0) + 1
                carrierQuiet[id] = quiet
                if quiet >= needed {
                    event.isOpen = false
                    carriers[id] = nil
                    carrierQuiet[id] = nil
                    for k in 0 ..< width where heldBy[k] == id { heldBy[k] = 0 }
                    changed.append(event)
                }
            }
        }
        return changed
    }

    /// Median of `values[from ..< to]`, sampling at most 4,096 of them so a
    /// 64k-point spectrum stays cheap 30 times a second.
    /// Median of the bins inside the zones (sampled to about 4,096), or nil
    /// when no zone falls in the band.
    static func zoneMedian(_ values: [Float], zones: [ClosedRange<Double>], center: Double, sampleRate: Double) -> Float? {
        guard !zones.isEmpty, !values.isEmpty, sampleRate > 0 else { return nil }
        let low = center - sampleRate / 2
        let perBin = sampleRate / Double(values.count)
        var sample: [Float] = []
        for zone in zones {
            let first = max(Int(((zone.lowerBound - low) / perBin).rounded(.up)), 0)
            let last = min(Int(((zone.upperBound - low) / perBin).rounded(.down)), values.count - 1)
            guard last >= first else { continue }
            let step = max(1, (last - first + 1) / 1_024)
            var i = first
            while i <= last {
                sample.append(values[i])
                i += step
            }
        }
        guard !sample.isEmpty else { return nil }
        sample.sort()
        return sample[sample.count / 2]
    }

    static func median(_ values: [Float], from: Int, to: Int) -> Float {
        let lower = max(0, min(from, values.count - 1))
        let upper = max(lower + 1, min(to, values.count))
        let step = max(1, (upper - lower) / 4_096)
        var sample: [Float] = []
        sample.reserveCapacity((upper - lower) / step + 1)
        var i = lower
        while i < upper {
            sample.append(values[i])
            i += step
        }
        sample.sort()
        return sample[sample.count / 2]
    }
}

/// Tells one signal going on and off from separate impulses.
///
/// An impulse (lightning, a switch) lifts the whole band for a moment.
/// `minimumBursts` rises within `windowSeconds` that cover the same band, or
/// parts of it, are one bursty signal when that band ends inside the
/// receiver's, or when the rises last longer than an impulse does on an
/// averaged display. It ends after `windowSeconds` without a burst.
///
/// A signal wider than the span has no edge to go by. Single clicks don't
/// come `manySpanBursts` to the window, so that many are listed once too,
/// as bursts that fill the span.
struct BurstRun: Sendable {
    static let minimumBursts = 6
    static let windowSeconds = 10.0
    static let longBurstSeconds = 0.3
    static let manySpanBursts = 30
    /// The usable band is looked at in this many blocks.
    static let blocks = 64
    /// Band edges this many blocks apart are the same edge.
    static let tolerance = 4
    /// A band that starts or stops this many blocks inside the usable band
    /// has an edge of its own.
    static let edgeMargin = 2
    /// Blocks this far below the rest of a rise are what a strong signal
    /// spills beside itself. An impulse adds the same power everywhere, so
    /// one that lifts a signal's own band comes out level with it outside.
    static let spillDB: Float = 8
    /// More quiet blocks than this side by side are a gap between signals.
    static let gapBlocks = 2

    private var recent: [(event: SpectrumEvent, band: ClosedRange<Int>)] = []
    private var run: SpectrumEvent?
    private var runBand = 0 ... 0
    /// Lines that reached clearly past `runBand`, and the least they reached.
    private var wider: (lines: Int, band: ClosedRange<Int>)?
    /// The band of the impulse going on, from its strongest line.
    private var current: (band: ClosedRange<Int>, rise: Float)?

    /// The blocks that rose by `threshold`, from the first to the last,
    /// leaving out spill. A quiet gap splits them: two signals that burst at
    /// the same moment, of which the one with the most risen blocks counts.
    /// An impulse leaves no gap, since it adds the same power everywhere;
    /// blocks it can't lift because a signal there is stronger are not quiet.
    static func band(rises: [Float], over threshold: Float, levels: [Float]) -> ClosedRange<Int>? {
        let risen = rises.indices.filter { rises[$0] >= threshold }
        guard !risen.isEmpty else { return nil }
        let sorted = risen.map { levels[$0] }.sorted()
        let floor = sorted[sorted.count / 2] - spillDB
        var best: (band: ClosedRange<Int>, risen: Int)?
        var current: (band: ClosedRange<Int>, risen: Int)?
        var quiet = 0
        for block in levels.indices {
            guard levels[block] >= floor else {
                quiet += 1
                if quiet > gapBlocks { current = nil }
                continue
            }
            quiet = 0
            guard rises[block] >= threshold else { continue }
            let grown = current.map { ($0.band.lowerBound ... block, $0.risen + 1) } ?? (block ... block, 1)
            current = grown
            if grown.1 > best?.risen ?? 0 { best = grown }
        }
        return best?.band
    }

    private static func hasOwnEdge(_ band: ClosedRange<Int>, blocks: Int) -> Bool {
        band.lowerBound >= edgeMargin || band.upperBound <= blocks - 1 - edgeMargin
    }

    /// Whether a rise in `band` can come from the signal seen in `other`: the
    /// same band, or for a band with an edge of its own, mostly inside it or
    /// around it, since traffic can load a part of a signal only.
    private static func related(_ band: ClosedRange<Int>, _ other: ClosedRange<Int>, blocks: Int) -> Bool {
        if abs(band.lowerBound - other.lowerBound) <= tolerance && abs(band.upperBound - other.upperBound) <= tolerance {
            return hasOwnEdge(band, blocks: blocks) || !hasOwnEdge(other, blocks: blocks)
        }
        guard hasOwnEdge(band, blocks: blocks), hasOwnEdge(other, blocks: blocks) else { return false }
        let shared = min(band.upperBound, other.upperBound) - max(band.lowerBound, other.lowerBound) + 1
        return Double(shared) >= 0.8 * Double(min(band.count, other.count))
    }

    private static func coversMost(_ band: ClosedRange<Int>, blocks: Int) -> Bool { band.count * 2 >= blocks }

    /// Drops the impulse going on, whose rest belongs to the running signal.
    mutating func forget() { current = nil }

    mutating func start(band: ClosedRange<Int>?, rise: Float) { current = band.map { ($0, rise) } }

    mutating func see(band: ClosedRange<Int>?, rise: Float) {
        if let band, rise > current?.rise ?? -.infinity { current = (band, rise) }
    }

    /// Adds a line on which the running signal is on; nil when there is
    /// none, or the rise is not the signal's. `frequency` gives the lower
    /// edge of a block.
    mutating func extend(band: ClosedRange<Int>?, blocks: Int, rise: Float, level: Float, time: Double, line: Int,
                         sampleIndex: Int, secondsPerLine: Double, frequency: (Int) -> Double) -> SpectrumEvent? {
        guard var open = run, let band, Self.related(band, runBand, blocks: blocks)
            // A signal that fills the span can be loaded in a part of it.
            || open.bursts?.fillsSpan == true && Self.coversMost(band, blocks: blocks) else { return nil }
        // First seen partly loaded: widen once a few lines show more of it.
        if band.lowerBound < runBand.lowerBound - Self.tolerance || band.upperBound > runBand.upperBound + Self.tolerance {
            let reach = min(band.lowerBound, runBand.lowerBound) ... max(band.upperBound, runBand.upperBound)
            let least = wider.map { max($0.band.lowerBound, reach.lowerBound) ... min($0.band.upperBound, reach.upperBound) } ?? reach
            wider = ((wider?.lines ?? 0) + 1, least)
            if let seen = wider, seen.lines >= 3 {
                runBand = seen.band
                wider = nil
                open.frequency = frequency(runBand.lowerBound) ... frequency(runBand.upperBound + 1)
            }
        }
        if line > open.lastLine + 1 { open.bursts?.count += 1 }
        open.bursts?.onSeconds += secondsPerLine
        open.endTime = time
        open.lastLine = line
        open.lastSample = sampleIndex
        open.peakExcessDB = max(open.peakExcessDB, rise)
        open.peakLevelDB = max(open.peakLevelDB, level)
        run = open
        return open
    }

    /// Takes an impulse that ended. Returns the bursty signal it completes,
    /// if it does. `frequency` gives the lower edge of a block.
    mutating func end(_ event: SpectrumEvent, id: Int, blocks: Int, frequency: (Int) -> Double) -> SpectrumEvent? {
        guard let band = current?.band else { return nil }
        current = nil
        recent.removeAll { event.endTime - $0.event.endTime > Self.windowSeconds }
        recent.append((event, band))
        guard run == nil else { return nil }
        var alike = recent.filter { Self.related($0.band, band, blocks: blocks) }
        guard alike.count >= Self.minimumBursts else { return nil }
        // An edge at the end of the usable band is the receiver's own.
        let hasEdge = alike.allSatisfy { $0.band.lowerBound >= Self.edgeMargin }
            || alike.allSatisfy { $0.band.upperBound <= blocks - 1 - Self.edgeMargin }
        let durations = alike.map(\.event.duration).sorted()
        let fillsSpan = !hasEdge && durations[durations.count / 2] < Self.longBurstSeconds
        if fillsSpan {
            guard alike.count >= Self.manySpanBursts else { return nil }
            alike = recent.filter { Self.coversMost($0.band, blocks: blocks) }
        }
        guard let first = alike.first?.event else { return nil }
        // The widest it was seen, bar one stray reading at each edge.
        let whole = alike.map(\.band.lowerBound).sorted()[1] ... alike.map(\.band.upperBound).sorted()[alike.count - 2]
        var signal = event
        signal.id = id
        signal.kind = .burstySignal
        signal.isOpen = true
        signal.startTime = first.startTime
        signal.firstLine = first.firstLine
        signal.firstSample = first.firstSample
        signal.peakExcessDB = alike.map(\.event.peakExcessDB).max() ?? event.peakExcessDB
        signal.peakLevelDB = alike.map(\.event.peakLevelDB).max() ?? event.peakLevelDB
        signal.frequency = frequency(whole.lowerBound) ... frequency(whole.upperBound + 1)
        signal.bursts = .init(count: alike.count, onSeconds: alike.reduce(0) { $0 + $1.event.duration },
                              replaces: Set(alike.map(\.event.id)), fillsSpan: fillsSpan)
        run = signal
        runBand = whole
        wider = nil
        recent.removeAll { signal.bursts?.replaces.contains($0.event.id) ?? false }
        return signal
    }

    /// A line without a rise: ends the signal once it has been off for long.
    mutating func quiet(at time: Double) -> SpectrumEvent? {
        guard let run, time - run.endTime > Self.windowSeconds else { return nil }
        return close()
    }

    mutating func close() -> SpectrumEvent? {
        defer { self = BurstRun() }
        guard var ended = run else { return nil }
        ended.isOpen = false
        return ended
    }
}

extension SpectrumEventDetector {
    /// The median level in each of `BurstRun.blocks` parts of the bins.
    static func blockLevels(_ powerDB: [Float], from lower: Int, to upper: Int) -> [Float] {
        let count = min(BurstRun.blocks, upper - lower)
        guard count > 0 else { return [] }
        return (0 ..< count).map { block in
            median(powerDB, from: lower + (upper - lower) * block / count, to: lower + (upper - lower) * (block + 1) / count)
        }
    }
}

/// The marked events, newest last, kept for as long as the display history
/// reaches back.
public struct SpectrumEventList: Sendable {
    public private(set) var events: [SpectrumEvent] = []
    /// Events the user cleared. They are still followed, so one that is
    /// going on doesn't come back by itself, and Undo can restore them.
    public private(set) var clearedEvents: [SpectrumEvent] = []
    /// Most events kept; the oldest go first.
    public var limit: Int

    public init(limit: Int = 5_000) {
        self.limit = limit
    }

    /// Adds new events and updates ones already listed (matched by id).
    public mutating func apply(_ changes: [SpectrumEvent]) {
        for event in changes {
            if let index = events.lastIndex(where: { $0.id == event.id }) {
                events[index] = event
            } else if let index = clearedEvents.lastIndex(where: { $0.id == event.id }) {
                clearedEvents[index] = event
            } else {
                // A bursty signal takes the place of its first bursts.
                if let bursts = event.bursts {
                    events.removeAll { bursts.replaces.contains($0.id) }
                    clearedEvents.removeAll { bursts.replaces.contains($0.id) }
                }
                events.append(event)
            }
        }
        if events.count > limit { events.removeFirst(events.count - limit) }
    }

    /// Drops events that start before `line` (they have scrolled out of the
    /// display history).
    public mutating func prune(before line: Int) {
        events.removeAll { $0.lastLine < line }
        clearedEvents.removeAll { $0.lastLine < line }
    }

    public mutating func removeAll() {
        events.removeAll()
        clearedEvents.removeAll()
    }

    /// Takes events off the list.
    public mutating func clear(_ ids: Set<Int>) {
        clearedEvents += events.filter { ids.contains($0.id) }
        events.removeAll { ids.contains($0.id) }
        if clearedEvents.count > limit { clearedEvents.removeFirst(clearedEvents.count - limit) }
    }

    /// Puts cleared events back, those still in the history, as they are now.
    public mutating func restore(_ ids: Set<Int>) {
        events = (events + clearedEvents.filter { ids.contains($0.id) }).sorted { $0.id < $1.id }
        clearedEvents.removeAll { ids.contains($0.id) }
    }

    /// The event after (or before) the one with `id`, among `kinds`; the
    /// newest (or oldest) when `id` is nil.
    public func step(from id: Int?, forward: Bool, kinds: Set<SpectrumEventKind>) -> SpectrumEvent? {
        let candidates = events.filter { kinds.contains($0.kind) }
        guard !candidates.isEmpty else { return nil }
        guard let id, let index = candidates.firstIndex(where: { $0.id == id }) else {
            return forward ? candidates.first : candidates.last
        }
        let next = forward ? index + 1 : index - 1
        return candidates.indices.contains(next) ? candidates[next] : nil
    }
}

/// How regularly a kind of event repeats: the median gap between starts
/// and a robust spread, from at least three events.
public struct RepetitionSummary: Sendable, Equatable {
    public var count: Int
    public var medianInterval: Double
    /// 1.4826 times the median absolute deviation of the intervals, which
    /// estimates their standard deviation when they are normally spread.
    public var spread: Double
    public var shortestDuration: Double
    public var longestDuration: Double

    public init?(_ events: [SpectrumEvent]) {
        let sorted = events.sorted { $0.startTime < $1.startTime }
        guard sorted.count >= 3 else { return nil }
        var gaps: [Double] = []
        for i in 1 ..< sorted.count { gaps.append(sorted[i].startTime - sorted[i - 1].startTime) }
        let median = Self.median(gaps)
        var deviations: [Double] = []
        for gap in gaps { deviations.append(abs(gap - median)) }
        count = sorted.count
        medianInterval = median
        spread = 1.4826 * Self.median(deviations)
        shortestDuration = sorted.map(\.duration).min() ?? 0
        longestDuration = sorted.map(\.duration).max() ?? 0
    }

    static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
