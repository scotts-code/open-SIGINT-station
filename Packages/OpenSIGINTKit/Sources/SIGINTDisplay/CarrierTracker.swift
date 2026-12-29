// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How carriers are found and remembered.
public struct CarrierSettings: Equatable, Sendable, Codable {
    /// A carrier stands this far above the local noise floor.
    public var thresholdDB: Float = 8
    /// It must stay up this long before it is listed.
    public var minimumOnSeconds: Double = 1
    /// It counts as gone after being down this long (shorter gaps are part
    /// of the same transmission).
    public var offSeconds: Double = 3
    /// A slot unused for this long is forgotten, so a carrier there again is
    /// new (0 never forgets).
    public var forgetAfterSeconds: Double = 3_600
    /// Narrower carriers are ignored (0 lists any width).
    public var minimumBandwidthHz: Double = 0

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case thresholdDB, minimumOnSeconds, offSeconds, forgetAfterSeconds, minimumBandwidthHz
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CarrierSettings()
        thresholdDB = (try? c.decodeIfPresent(Float.self, forKey: .thresholdDB)) ?? d.thresholdDB
        minimumOnSeconds = (try? c.decodeIfPresent(Double.self, forKey: .minimumOnSeconds)) ?? d.minimumOnSeconds
        offSeconds = (try? c.decodeIfPresent(Double.self, forKey: .offSeconds)) ?? d.offSeconds
        forgetAfterSeconds = (try? c.decodeIfPresent(Double.self, forKey: .forgetAfterSeconds)) ?? d.forgetAfterSeconds
        minimumBandwidthHz = (try? c.decodeIfPresent(Double.self, forKey: .minimumBandwidthHz)) ?? d.minimumBandwidthHz
    }
}

/// Whether a carrier that came on has been seen in its slot before.
public enum CarrierStatus: String, Sendable, Codable, CaseIterable {
    /// Nothing seen in this slot (or not within the forget time).
    case new
    /// Back in a slot it used before.
    case returning
    /// Same frequency as before, but a clearly different width.
    case changed

    public var name: String {
        switch self {
        case .new: return "New"
        case .returning: return "Returning"
        case .changed: return "Changed"
        }
    }
}

/// A carrier on the band now (or that just went off).
public struct TrackedCarrier: Identifiable, Equatable, Sendable {
    public var id: Int
    public var slotID: Int
    /// Absolute frequencies, hertz.
    public var frequency: ClosedRange<Double>
    public var firstSeen: Double
    public var lastSeen: Double
    /// Strongest level (dB of the display) and height above the local floor.
    public var peakLevelDB: Float
    public var snrDB: Float
    public var status: CarrierStatus
    public var isOn: Bool

    public var centerFrequency: Double { (frequency.lowerBound + frequency.upperBound) / 2 }
    public var bandwidth: Double { frequency.upperBound - frequency.lowerBound }
    public var duration: Double { max(lastSeen - firstSeen, 0) }
}

/// A place in the spectrum where carriers have been seen, remembered across
/// gaps so bursts and beacons are recognized when they come back.
public struct CarrierSlot: Identifiable, Equatable, Sendable, Codable {
    public var id: Int
    public var centerFrequency: Double
    public var bandwidth: Double
    public var firstSeen: Double
    public var lastSeen: Double
    /// Times it came on, newest last (at most 64 kept).
    public var starts: [Double]
    public var appearances: Int

    /// Typical gap between appearances (median), from at least three.
    public var period: Double? {
        guard starts.count >= 3 else { return nil }
        let gaps = zip(starts.dropFirst(), starts).map { $0 - $1 }.sorted()
        return gaps[gaps.count / 2]
    }

    /// Spread of the gaps relative to the period (0 is perfectly regular).
    public var irregularity: Double? {
        guard let period, period > 0 else { return nil }
        let gaps = zip(starts.dropFirst(), starts).map { abs($0 - $1 - period) }.sorted()
        return gaps[gaps.count / 2] / period
    }

    /// Regular (irregularity under 0.2) and overdue by more than half a period.
    public func isOverdue(at time: Double) -> Bool {
        guard let period, let irregularity, irregularity < 0.2, let last = starts.last else { return false }
        return time - last > 1.5 * period
    }
}

/// What changed with one line.
public enum CarrierChange: Equatable, Sendable {
    case appeared(TrackedCarrier)
    case ended(TrackedCarrier)

    public var carrier: TrackedCarrier {
        switch self {
        case .appeared(let c), .ended(let c): return c
        }
    }
}

/// Finds every carrier on the band (not only new ones) from display lines:
/// a column is up when its smoothed level stands `thresholdDB` above the
/// local noise floor (a low percentile over neighboring columns). Runs of up
/// columns are carriers; they are listed after `minimumOnSeconds` and end
/// after `offSeconds` down. Each carrier is matched to a slot remembered
/// across gaps, which says whether it is new, returning or changed and how
/// regularly it comes back.
public struct CarrierTracker: Sendable {
    public var settings = CarrierSettings()
    /// Columns the tracker works on.
    public var columns = 1_024
    /// Share of the span inside the receiver's filters; the edges are ignored.
    public var usableFraction: Double = 0.9
    /// The receiver's center spike (`ReceiverCenter`), absolute hertz: read
    /// as noise, so it never becomes a carrier. Nil for receivers without one.
    public var centerExclusion: ClosedRange<Double>?

    public private(set) var current: [TrackedCarrier] = []
    public private(set) var slots: [Int: CarrierSlot] = [:]

    private struct Pending {
        var low: Int
        var high: Int
        var since: Double
        var lastSeen: Double
        var peak: Float
        var excess: Float
    }

    private var axis: (Double?, Double) = (nil, 0)
    private var smoothed: [Float] = []
    private var pending: [Pending] = []
    private var columnsOf: [Int: ClosedRange<Int>] = [:]
    private var nextID = 1
    private var nextSlot = 1

    public init() {}

    /// Forgets the carriers on now (slots are kept).
    public mutating func reset() {
        smoothed = []
        pending = []
        current = []
        columnsOf = [:]
    }

    /// The id the next new slot gets (saved with the slots so ids are never
    /// reused, even for slots that were forgotten).
    public var nextSlotID: Int { nextSlot }

    /// Restores remembered slots (from an earlier run). Slots unused for
    /// longer than the forget time at `time` are dropped.
    public mutating func restore(slots saved: [CarrierSlot], nextSlotID: Int? = nil, time: Double? = nil) {
        var unique: [Int: CarrierSlot] = [:]
        for slot in saved { unique[slot.id] = slot }
        slots = unique
        nextSlot = max((saved.map(\.id).max() ?? 0) + 1, nextSlotID ?? 1)
        if let time { forgetOldSlots(time: time) }
    }

    /// Forgets every remembered slot (carriers on now keep theirs).
    public mutating func forgetSlots() {
        let onSlots = Set(current.map(\.slotID))
        slots = slots.filter { onSlots.contains($0.key) }
    }

    /// The remembered slots as they should be saved: a slot in use now was
    /// last seen at its carrier's last line.
    public func slotsForSaving() -> [CarrierSlot] {
        var out = slots
        for carrier in current {
            if var slot = out[carrier.slotID], carrier.lastSeen > slot.lastSeen {
                slot.lastSeen = carrier.lastSeen
                out[carrier.slotID] = slot
            }
        }
        return out.values.sorted { $0.id < $1.id }
    }

    /// Ends every carrier, as when the stream stops or is retuned.
    public mutating func endAll(time: Double) -> [CarrierChange] {
        let ended = current.map { carrier -> CarrierChange in
            var c = carrier
            c.isOn = false
            return .ended(c)
        }
        for carrier in current {
            if var slot = slots[carrier.slotID], carrier.lastSeen > slot.lastSeen {
                slot.lastSeen = carrier.lastSeen
                slots[carrier.slotID] = slot
            }
        }
        reset()
        return ended
    }

    /// Takes one spectrum line (dB, lowest frequency first).
    public mutating func process(_ powerDB: [Float], time: Double, centerFrequency: Double?, sampleRate: Double) -> [CarrierChange] {
        guard !powerDB.isEmpty, sampleRate > 0 else { return [] }
        let powerDB = centerExclusion.map {
            ReceiverCenter.masked(powerDB, span: ReceiverCenter.span(center: centerFrequency, sampleRate: sampleRate), zone: $0)
        } ?? powerDB
        var changes: [CarrierChange] = []
        if axis.0 != centerFrequency || axis.1 != sampleRate {
            changes += endAll(time: time)
            axis = (centerFrequency, sampleRate)
        }
        forgetOldSlots(time: time)
        let width = min(columns, powerDB.count)
        let levels = Self.average(powerDB, columns: width)
        if smoothed.count != width { smoothed = levels }
        for c in 0 ..< width { smoothed[c] += 0.4 * (levels[c] - smoothed[c]) }
        let floor = Self.localFloor(smoothed)
        let edge = Int(Double(width) * min(max((1 - usableFraction) / 2, 0.02), 0.4))
        let perColumn = sampleRate / Double(width)
        let low = (centerFrequency ?? 0) - sampleRate / 2
        func range(_ cols: ClosedRange<Int>) -> ClosedRange<Double> {
            (low + Double(cols.lowerBound) * perColumn) ... (low + Double(cols.upperBound + 1) * perColumn)
        }

        // Runs of up columns (a one-column dip does not split a carrier).
        var runs: [(ClosedRange<Int>, Float, Float)] = []
        var c = edge
        while c < width - edge {
            guard smoothed[c] - floor[c] >= settings.thresholdDB else { c += 1; continue }
            var end = c
            var peak = smoothed[c], excess = smoothed[c] - floor[c]
            while end + 1 < width - edge {
                let next = end + 1
                let up = smoothed[next] - floor[next] >= settings.thresholdDB
                let bridged = next + 1 < width - edge && smoothed[next + 1] - floor[next + 1] >= settings.thresholdDB
                guard up || bridged else { break }
                end = next
                peak = max(peak, smoothed[next])
                excess = max(excess, smoothed[next] - floor[next])
            }
            if Double(end - c + 1) * perColumn >= settings.minimumBandwidthHz { runs.append((c ... end, peak, excess)) }
            c = end + 1
        }

        // Carriers already listed: still there?
        var used = Set<Int>()
        for index in current.indices {
            guard let cols = columnsOf[current[index].id] else { continue }
            if let r = runs.indices.first(where: { !used.contains($0) && runs[$0].0.overlaps(cols) }) {
                used.insert(r)
                let (run, peak, excess) = runs[r]
                let merged = min(run.lowerBound, cols.lowerBound) ... max(run.upperBound, cols.upperBound)
                // Follow a carrier that drifts, but do not let it grow without bound.
                columnsOf[current[index].id] = merged.count <= 2 * max(cols.count, 1) + 2 ? merged : run
                current[index].frequency = range(columnsOf[current[index].id] ?? run)
                current[index].lastSeen = time
                current[index].peakLevelDB = max(current[index].peakLevelDB, peak)
                current[index].snrDB = max(current[index].snrDB, excess)
            }
        }
        var ended: [Int] = []
        for (index, carrier) in current.enumerated() where time - carrier.lastSeen >= settings.offSeconds {
            ended.append(index)
            var c = carrier
            c.isOn = false
            changes.append(.ended(c))
            columnsOf[carrier.id] = nil
            if var slot = slots[carrier.slotID] {
                slot.lastSeen = carrier.lastSeen
                slots[carrier.slotID] = slot
            }
        }
        for index in ended.reversed() { current.remove(at: index) }

        // Candidates not yet listed.
        var stillPending: [Pending] = []
        for var p in pending {
            if let r = runs.indices.first(where: { !used.contains($0) && runs[$0].0.overlaps(p.low ... p.high) }) {
                used.insert(r)
                p.low = runs[r].0.lowerBound
                p.high = runs[r].0.upperBound
                p.lastSeen = time
                p.peak = max(p.peak, runs[r].1)
                p.excess = max(p.excess, runs[r].2)
            }
            if time - p.lastSeen >= min(settings.offSeconds, max(settings.minimumOnSeconds, 0.2)) { continue }
            if p.lastSeen - p.since >= settings.minimumOnSeconds {
                let carrier = confirm(p, frequency: range(p.low ... p.high), perColumn: perColumn)
                columnsOf[carrier.id] = p.low ... p.high
                current.append(carrier)
                changes.append(.appeared(carrier))
            } else {
                stillPending.append(p)
            }
        }
        for (r, run) in runs.enumerated() where !used.contains(r) {
            stillPending.append(Pending(low: run.0.lowerBound, high: run.0.upperBound, since: time, lastSeen: time,
                                        peak: run.1, excess: run.2))
        }
        pending = stillPending
        return changes
    }

    /// Lists a candidate: finds or makes its slot.
    private mutating func confirm(_ p: Pending, frequency: ClosedRange<Double>, perColumn: Double) -> TrackedCarrier {
        let center = (frequency.lowerBound + frequency.upperBound) / 2
        let width = frequency.upperBound - frequency.lowerBound
        let tolerance = max(width / 2, 1.5 * perColumn)
        let candidate = slots.values
            .filter { abs($0.centerFrequency - center) <= max(tolerance, $0.bandwidth / 2) }
            .min { abs($0.centerFrequency - center) < abs($1.centerFrequency - center) }
        let status: CarrierStatus
        var slot: CarrierSlot
        if let existing = candidate {
            slot = existing
            let ratio = width / max(existing.bandwidth, perColumn)
            status = ratio > 2 || ratio < 0.5 ? .changed : .returning
        } else {
            slot = CarrierSlot(id: nextSlot, centerFrequency: center, bandwidth: width, firstSeen: p.since, lastSeen: p.lastSeen,
                               starts: [], appearances: 0)
            nextSlot += 1
            status = .new
        }
        slot.appearances += 1
        slot.starts.append(p.since)
        if slot.starts.count > 64 { slot.starts.removeFirst(slot.starts.count - 64) }
        slot.lastSeen = p.lastSeen
        // Keep the slot's center and width as a running average.
        let n = Double(min(slot.appearances, 10))
        slot.centerFrequency += (center - slot.centerFrequency) / n
        if status != .changed { slot.bandwidth += (width - slot.bandwidth) / n }
        slots[slot.id] = slot
        defer { nextID += 1 }
        return TrackedCarrier(id: nextID, slotID: slot.id, frequency: frequency, firstSeen: p.since, lastSeen: p.lastSeen,
                              peakLevelDB: p.peak, snrDB: p.excess, status: status, isOn: true)
    }

    private mutating func forgetOldSlots(time: Double) {
        let forget = settings.forgetAfterSeconds
        guard forget > 0 else { return }
        let onSlots = Set(current.map(\.slotID))
        slots = slots.filter { onSlots.contains($0.key) || time - $0.value.lastSeen < forget }
    }

    // MARK: Helpers

    /// Mean of the bins in each column.
    static func average(_ values: [Float], columns: Int) -> [Float] {
        guard values.count != columns else { return values }
        var out = [Float](repeating: 0, count: columns)
        let per = Double(values.count) / Double(columns)
        for c in 0 ..< columns {
            let a = Int(Double(c) * per), b = max(Int(Double(c + 1) * per), a + 1)
            var s: Float = 0
            for i in a ..< min(b, values.count) { s += values[i] }
            out[c] = s / Float(min(b, values.count) - a)
        }
        return out
    }

    /// The local noise floor: the 25th percentile of blocks of 32 columns,
    /// interpolated between block centers.
    static func localFloor(_ values: [Float]) -> [Float] {
        let n = values.count
        let block = 32
        let blocks = max((n + block - 1) / block, 1)
        var levels = [Float](repeating: 0, count: blocks)
        var centers = [Double](repeating: 0, count: blocks)
        for b in 0 ..< blocks {
            let a = b * block, e = min(a + block, n)
            let part = values[a ..< e].sorted()
            levels[b] = part[part.count / 4]
            centers[b] = Double(a + e - 1) / 2
        }
        // A block full of a wide carrier reads high: never let a block sit
        // more than 6 dB above the lower of its neighbors' smaller value.
        if blocks > 2 {
            var clipped = levels
            for b in 0 ..< blocks {
                let left = b > 0 ? levels[b - 1] : levels[b + 1]
                let right = b < blocks - 1 ? levels[b + 1] : levels[b - 1]
                clipped[b] = min(levels[b], min(left, right) + 6)
            }
            levels = clipped
        }
        var out = [Float](repeating: levels[0], count: n)
        for i in 0 ..< n {
            let x = Double(i)
            if x <= centers[0] { out[i] = levels[0]; continue }
            if x >= centers[blocks - 1] { out[i] = levels[blocks - 1]; continue }
            let b = min(Int((x - centers[0]) / Double(block)), blocks - 2)
            let t = Float((x - centers[b]) / max(centers[b + 1] - centers[b], 1))
            out[i] = levels[b] + t * (levels[b + 1] - levels[b])
        }
        return out
    }
}
