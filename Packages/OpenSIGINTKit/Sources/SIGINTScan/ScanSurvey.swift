// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// The whole scanned span on one frequency grid: every visit's spectrum
/// stitched in, with statistics over visits.
public struct ScanSurveyGrid: Sendable {
    public static let maximumColumns = 4_096
    /// Passes kept for the stitched waterfall.
    public static let passLimit = 720

    public let span: ClosedRange<Double>
    public let columnWidth: Double
    public var columnCount: Int { maxHold.count }

    /// One byte histogram (as `DisplayHistory` quantizes) of visit medians per column.
    private var histogram: [UInt32]
    public private(set) var maxHold: [Float]
    /// The newest visit's median per column.
    public private(set) var latest: [Float]
    private var floorSum: [Double]
    private var floorCount: [UInt32]
    private var aboveLines: [Double]
    private var totalLines: [Double]
    public private(set) var visits: [UInt32]
    /// The pass being built (NaN where not visited yet this pass).
    public private(set) var currentPass: [Float]
    /// Finished passes, oldest first, quantized like the display history.
    public private(set) var passRows: [[UInt8]] = []
    public private(set) var passTimes: [Double] = []
    /// Noise bandwidth of one FFT bin, hertz (the newest visit's).
    public private(set) var noiseBandwidthHz: Double = 0

    /// - Parameter resolutionHz: the finest column wanted (the FFT bin width
    ///   is a good choice); the grid uses at most `maximumColumns`.
    public init(span: ClosedRange<Double>, resolutionHz: Double) {
        self.span = span
        let width = max(span.upperBound - span.lowerBound, 1)
        let count = min(Self.maximumColumns, max(16, Int((width / max(resolutionHz, 1)).rounded(.up))))
        columnWidth = width / Double(count)
        histogram = [UInt32](repeating: 0, count: count * 256)
        maxHold = [Float](repeating: .nan, count: count)
        latest = [Float](repeating: .nan, count: count)
        floorSum = [Double](repeating: 0, count: count)
        floorCount = [UInt32](repeating: 0, count: count)
        aboveLines = [Double](repeating: 0, count: count)
        totalLines = [Double](repeating: 0, count: count)
        visits = [UInt32](repeating: 0, count: count)
        currentPass = [Float](repeating: .nan, count: count)
    }

    public func frequency(ofColumn c: Int) -> Double { span.lowerBound + (Double(c) + 0.5) * columnWidth }
    public var frequencies: [Double] { (0 ..< columnCount).map(frequency(ofColumn:)) }

    /// Column index of a frequency (clamped).
    public func column(of frequency: Double) -> Int {
        min(max(Int(((frequency - span.lowerBound) / columnWidth).rounded(.down)), 0), columnCount - 1)
    }

    /// Stitches in one visit.
    public mutating func add(_ result: ScanStepResult) {
        let f = result.frequencies
        guard f.count > 0 else { return }
        noiseBandwidthHz = result.noiseBandwidthHz
        let stepWidth = f.count > 1 ? f[1] - f[0] : result.step.usableHighHz - result.step.usableLowHz
        let first = column(of: result.step.usableLowHz), last = column(of: result.step.usableHighHz)
        var s = 0
        for c in first ... last {
            let center = frequency(ofColumn: c)
            guard center >= result.step.usableLowHz, center <= result.step.usableHighHz else { continue }
            let low = center - columnWidth / 2, high = center + columnWidth / 2
            // Step columns inside this grid column (or the nearest one).
            while s + 1 < f.count && f[s] + stepWidth / 2 < low { s += 1 }
            var e = s
            while e + 1 < f.count && f[e + 1] - stepWidth / 2 < high { e += 1 }
            var median = 0.0, floor = 0.0, maximum: Float = -.infinity, above = 0.0, n = 0.0
            for i in s ... e where result.median[i].isFinite {
                median += Double(result.median[i])
                floor += Double(result.floor[i])
                maximum = max(maximum, result.maximum[i])
                above += Double(result.aboveCounts[i])
                n += 1
            }
            guard n > 0 else { continue }
            let level = Float(median / n)
            histogram[c * 256 + Int(DisplayHistory.byte(level: level))] += 1
            maxHold[c] = maxHold[c].isFinite ? max(maxHold[c], maximum) : maximum
            latest[c] = level
            currentPass[c] = level
            floorSum[c] += floor / n
            floorCount[c] += 1
            aboveLines[c] += above / n
            totalLines[c] += Double(result.lines)
            visits[c] += 1
        }
    }

    /// Ends a pass: its row joins the stitched waterfall.
    public mutating func closePass(time: Double) {
        passRows.append(currentPass.map { $0.isFinite ? DisplayHistory.byte(level: $0) : 0 })
        passTimes.append(time)
        if passRows.count > Self.passLimit {
            passRows.removeFirst(passRows.count - Self.passLimit)
            passTimes.removeFirst(passTimes.count - Self.passLimit)
        }
        currentPass = [Float](repeating: .nan, count: columnCount)
    }

    /// Level at a percentile of the visits in each column (NaN where never visited).
    public func percentile(_ p: Double) -> [Float] {
        var out = [Float](repeating: .nan, count: columnCount)
        for c in 0 ..< columnCount {
            let total = visits[c]
            guard total > 0 else { continue }
            let target = UInt32((p * Double(total)).rounded(.down))
            var cumulative: UInt32 = 0
            for b in 0 ..< 256 {
                cumulative += histogram[c * 256 + b]
                if cumulative > target { out[c] = DisplayHistory.level(byte: UInt8(b)); break }
            }
        }
        return out
    }

    /// Mean noise floor per column over visits, dB.
    public var floor: [Float] {
        (0 ..< columnCount).map { floorCount[$0] > 0 ? Float(floorSum[$0] / Double(floorCount[$0])) : .nan }
    }

    /// Share of the observed time each column was above its floor plus the
    /// occupancy threshold, 0...1 (NaN where never visited).
    public var occupancy: [Float] {
        (0 ..< columnCount).map { totalLines[$0] > 0 ? Float(aboveLines[$0] / totalLines[$0]) : .nan }
    }

    /// Lines observed per column (time on that frequency, in spectrum lines).
    public func observedLines(column c: Int) -> Double { totalLines[c] }
}

/// A carrier seen by the scan, merged over visits.
public struct ScanHit: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var centerHz: Double
    public var bandwidthHz: Double
    public var peakLevelDB: Double
    public var snrDB: Double
    public var firstSeen: Double
    public var lastSeen: Double
    /// Visits to its frequency since it was first seen, and how many found it.
    public var visitsChecked: Int
    public var visitsSeen: Int
    /// Best per-visit precision: standard uncertainty of center and level.
    public var frequencyUncertaintyHz: Double?
    public var levelUncertaintyDB: Double?
    public var characterized: Bool
    public var converged: Bool
    public var intermittent: Bool
    public var stepIndex: Int

    /// Share of visits that found it: 1 is always on when looked at.
    public var visitDutyCycle: Double { visitsChecked > 0 ? Double(visitsSeen) / Double(visitsChecked) : 0 }
}

/// Noise and occupancy of one band of the scan.
public struct ScanBandSummary: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var lowerHz: Double
    public var upperHz: Double
    /// Median of the columns' noise floors, dB (dBFS, or dBm when calibrated).
    public var floorDB: Double
    /// Spread of the floor across the band: 90th minus 10th percentile of columns, dB.
    public var floorSpreadDB: Double
    /// Mean share of time above the occupancy threshold, 0...1.
    public var occupancy: Double
    /// Share of columns occupied more than half the time, 0...1.
    public var busyFraction: Double
    public var hits: Int
    /// "dBFS" or "dBm".
    public var unit: String
    /// Floor as a density, dBm/Hz, when calibrated.
    public var densityDBmPerHz: Double?
    public var noise: ScanNoiseComparison?
    public var id: String { "\(name)/\(lowerHz)" }
}

/// Everything one scan found.
public struct ScanSurvey: Sendable {
    public var id = UUID()
    public var name: String
    public let plan: ScanPlan
    public let steps: [ScanStep]
    public let started: Double
    public private(set) var grid: ScanSurveyGrid
    public private(set) var hits: [ScanHit] = []
    public private(set) var passesCompleted = 0
    public private(set) var visits = 0
    public private(set) var revisits = 0
    public private(set) var extendedDwells = 0
    public private(set) var lastUpdate: Double
    /// Median floor of the newest visit of each step, dB.
    public private(set) var stepFloors: [Int: Float] = [:]
    private var nextHitID = 1

    public init(name: String, plan: ScanPlan, steps: [ScanStep], started: Double, resolutionHz: Double) {
        self.name = name
        self.plan = plan
        self.steps = steps
        self.started = started
        lastUpdate = started
        let low = steps.map(\.usableLowHz).min() ?? 0
        let high = steps.map(\.usableHighHz).max() ?? 1
        grid = ScanSurveyGrid(span: low ... max(high, low + 1), resolutionHz: resolutionHz)
    }

    public mutating func add(_ result: ScanStepResult) {
        grid.add(result)
        visits += 1
        if result.revisit { revisits += 1 }
        if result.endReason == .converged || result.endReason == .maximum { extendedDwells += 1 }
        stepFloors[result.step.index] = result.floorDB
        lastUpdate = max(lastUpdate, result.end)
        mergeHits(result)
    }

    public mutating func passFinished(time: Double) {
        passesCompleted += 1
        grid.closePass(time: time)
    }

    private mutating func mergeHits(_ result: ScanStepResult) {
        let usable = result.step.usable
        for candidate in result.candidates where candidate.observations >= 2 || candidate.snrDB >= plan.detectionThresholdDB + 6 {
            let effective = Double(candidate.observations)
            let fu = candidate.frequency.standardError(effective: effective)
            let lu = candidate.level.standardError(effective: effective)
            let tolerance = max(candidate.bandwidthHz / 2, grid.columnWidth)
            if let i = hits.indices.first(where: { abs(hits[$0].centerHz - candidate.centerHz) <= max(tolerance, hits[$0].bandwidthHz / 2) }) {
                var h = hits[i]
                h.visitsSeen += 1
                h.lastSeen = candidate.lastSeen
                h.peakLevelDB = max(h.peakLevelDB, candidate.level.mean)
                h.snrDB = max(h.snrDB, candidate.snrDB)
                // Keep the best-measured visit's center and width.
                if fu.isFinite, fu < (h.frequencyUncertaintyHz ?? .infinity) {
                    h.centerHz = candidate.centerHz
                    h.bandwidthHz = candidate.bandwidthHz
                    h.frequencyUncertaintyHz = fu
                }
                if lu.isFinite, lu < (h.levelUncertaintyDB ?? .infinity) { h.levelUncertaintyDB = lu }
                h.characterized = h.characterized || candidate.characterized
                h.converged = h.converged || candidate.converged
                h.intermittent = h.intermittent || candidate.intermittent
                hits[i] = h
            } else {
                let h = ScanHit(id: nextHitID, centerHz: candidate.centerHz, bandwidthHz: candidate.bandwidthHz,
                                peakLevelDB: candidate.level.mean, snrDB: candidate.snrDB, firstSeen: candidate.firstSeen,
                                lastSeen: candidate.lastSeen, visitsChecked: 0, visitsSeen: 1,
                                frequencyUncertaintyHz: fu.isFinite ? fu : nil, levelUncertaintyDB: lu.isFinite ? lu : nil,
                                characterized: candidate.characterized, converged: candidate.converged,
                                intermittent: candidate.intermittent, stepIndex: result.step.index)
                nextHitID += 1
                hits.append(h)
            }
        }
        // Every hit in this step's range was looked for.
        for i in hits.indices where usable.contains(hits[i].centerHz) {
            hits[i].visitsChecked += 1
        }
    }

    /// Hits inside a range.
    public func hits(in range: ClosedRange<Double>) -> [ScanHit] { hits.filter { range.contains($0.centerHz) } }

    /// Noise floor, occupancy and the P.372 comparison per band.
    ///
    /// - Parameters:
    ///   - bands: named ranges (the plan's ranges when empty).
    ///   - calibrationOffset: dBFS to dBm at a frequency, nil when uncalibrated.
    ///   - receiverNoiseFigure: the receiver's (and chain's) noise figure at
    ///     a frequency, dB, if known.
    public func bandSummaries(bands: [ScanRange] = [], calibrationOffset: (Double) -> Double? = { _ in nil },
                              receiverNoiseFigure: (Double) -> Double? = { _ in nil }) -> [ScanBandSummary] {
        let list = bands.isEmpty ? plan.ranges.filter(\.enabled) : bands
        let floor = grid.floor
        let occupancy = grid.occupancy
        var out: [ScanBandSummary] = []
        for band in list {
            let low = max(band.lowerHz, grid.span.lowerBound), high = min(band.upperHz, grid.span.upperBound)
            guard high > low else { continue }
            var floors: [Float] = [], occ: [Float] = []
            for c in grid.column(of: low) ... grid.column(of: high) {
                let f = grid.frequency(ofColumn: c)
                guard f >= low, f <= high else { continue }
                if floor[c].isFinite { floors.append(floor[c]) }
                if occupancy[c].isFinite { occ.append(occupancy[c]) }
            }
            guard !floors.isEmpty else { continue }
            floors.sort()
            let median = Double(floors[floors.count / 2])
            let spread = Double(floors[min(Int(0.9 * Double(floors.count)), floors.count - 1)] - floors[Int(0.1 * Double(floors.count))])
            let meanOcc = occ.isEmpty ? 0 : Double(occ.reduce(0, +)) / Double(occ.count)
            let busy = occ.isEmpty ? 0 : Double(occ.filter { $0 > 0.5 }.count) / Double(occ.count)
            let center = (low + high) / 2
            let offset = calibrationOffset(center)
            var density: Double?
            var noise: ScanNoiseComparison?
            if let offset, grid.noiseBandwidthHz > 0 {
                let d = median + offset - 10 * log10(grid.noiseBandwidthHz)
                density = d
                noise = ScanNoiseComparison(frequencyHz: center, measuredDBmPerHz: d, receiverNoiseFigureDB: receiverNoiseFigure(center))
            }
            out.append(ScanBandSummary(name: band.name, lowerHz: low, upperHz: high, floorDB: median + (offset ?? 0),
                                       floorSpreadDB: spread, occupancy: meanOcc, busyFraction: busy,
                                       hits: hits(in: low ... high).count, unit: offset == nil ? "dBFS" : "dBm",
                                       densityDBmPerHz: density, noise: noise))
        }
        return out
    }
}

/// A scan's results as saved to disk: the stitched statistics thinned to
/// at most `maximumColumns`, the band summaries and the hits. Holds the
/// receiver and antenna profile names but no serial number or location.
public struct ScanSurveyRecord: Codable, Sendable, Equatable, Identifiable {
    public static let maximumColumns = 2_048

    public var id: UUID
    public var name: String
    public var started: Date
    public var ended: Date
    public var plan: ScanPlan
    public var stepCount: Int
    public var passes: Int
    public var visits: Int
    public var revisits: Int
    public var frequencies: [Double]
    public var percentile10: [Float]
    public var median: [Float]
    public var percentile90: [Float]
    public var maximum: [Float]
    public var floor: [Float]
    public var occupancy: [Float]
    /// Added to the stored dBFS levels to get `unit`.
    public var unitOffsetDB: Double
    public var unit: String
    public var bands: [ScanBandSummary]
    public var hits: [ScanHit]
    public var receiverModel: String?
    public var antennaName: String?
    public var gain: String?

    public init(survey: ScanSurvey, ended: Date, bands: [ScanBandSummary], unit: String = "dBFS", unitOffsetDB: Double = 0,
                receiverModel: String? = nil, antennaName: String? = nil, gain: String? = nil) {
        id = survey.id
        name = survey.name
        started = Date(timeIntervalSinceReferenceDate: survey.started)
        self.ended = ended
        plan = survey.plan
        stepCount = survey.steps.count
        passes = survey.passesCompleted
        visits = survey.visits
        revisits = survey.revisits
        let grid = survey.grid
        let step = max(1, Int((Double(grid.columnCount) / Double(Self.maximumColumns)).rounded(.up)))
        let picks = Array(stride(from: 0, to: grid.columnCount, by: step))
        let offset = Float(unitOffsetDB)
        func thin(_ v: [Float], shift: Bool = true) -> [Float] { picks.map { shift ? v[$0] + offset : v[$0] } }
        frequencies = picks.map(grid.frequency(ofColumn:))
        percentile10 = thin(grid.percentile(0.1))
        median = thin(grid.percentile(0.5))
        percentile90 = thin(grid.percentile(0.9))
        maximum = thin(grid.maxHold)
        floor = thin(grid.floor)
        occupancy = thin(grid.occupancy, shift: false)
        self.unitOffsetDB = unitOffsetDB
        self.unit = unit
        self.bands = bands
        hits = survey.hits
        self.receiverModel = receiverModel
        self.antennaName = antennaName
        self.gain = gain
    }
}
