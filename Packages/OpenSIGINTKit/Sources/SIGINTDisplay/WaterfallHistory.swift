// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// One spectrum line of the waterfall and what it was captured under.
public struct WaterfallRow: Sendable, Equatable {
    /// Power in dBFS, lowest frequency first.
    public var powerDB: [Float]
    public var centerFrequency: Double?
    public var sampleRate: Double
    /// Index of the last sample that went into this row.
    public var sampleIndex: Int
    /// The zoomed-in part at finer resolution, while the display is zoomed.
    public var detail: WaterfallDetail?

    public init(powerDB: [Float], centerFrequency: Double?, sampleRate: Double, sampleIndex: Int, detail: WaterfallDetail? = nil) {
        self.detail = detail
        self.powerDB = powerDB
        self.centerFrequency = centerFrequency
        self.sampleRate = sampleRate
        self.sampleIndex = sampleIndex
    }

    /// Whether two rows can be drawn on the same frequency axis.
    public func sharesAxis(with other: WaterfallRow) -> Bool {
        powerDB.count == other.powerDB.count && centerFrequency == other.centerFrequency && sampleRate == other.sampleRate
    }
}

/// The waterfall's history: the newest `capacity` rows at full FFT
/// resolution, in a ring.
///
/// Rows are kept at full resolution so zooming in on the past shows real
/// detail; `WaterfallHistory.decimate` reduces them to screen width when
/// they are drawn.
public struct WaterfallHistory: Sendable {
    public let capacity: Int
    private var storage: [WaterfallRow] = []
    /// Index in `storage` of the oldest row once the ring is full.
    private var head = 0
    /// Rows ever appended; the renderer uses it to upload only new rows.
    public private(set) var appendedCount = 0

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
        storage.reserveCapacity(self.capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public mutating func append(_ row: WaterfallRow) {
        if storage.count < capacity {
            storage.append(row)
        } else {
            storage[head] = row
            head = (head + 1) % capacity
        }
        appendedCount += 1
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Row `age` steps back from the newest (0 is the newest).
    public func row(age: Int) -> WaterfallRow? {
        guard age >= 0, age < storage.count else { return nil }
        let newest = storage.count < capacity ? storage.count - 1 : (head + capacity - 1) % capacity
        return storage[(newest - age + capacity) % capacity]
    }

    public var newest: WaterfallRow? { row(age: 0) }

    /// Rows newest first.
    public var newestFirst: [WaterfallRow] {
        (0 ..< storage.count).compactMap { row(age: $0) }
    }

    /// Reduces the bins in `binRange` (fractional positions, as from
    /// `FrequencyViewport.binRange`) to `columns` values.
    ///
    /// When there are more bins than columns each column keeps the
    /// strongest bin it covers, so a narrow carrier stays visible however far
    /// out the view is zoomed; when there are fewer, bins are repeated.
    public static func decimate(_ powerDB: [Float], binRange: ClosedRange<Double>, columns: Int) -> [Float] {
        guard columns > 0, !powerDB.isEmpty else { return [] }
        var out = [Float](repeating: -300, count: columns)
        let width = binRange.upperBound - binRange.lowerBound
        let last = powerDB.count - 1
        powerDB.withUnsafeBufferPointer { bins in
            for column in 0 ..< columns {
                let start = binRange.lowerBound + width * Double(column) / Double(columns)
                let end = binRange.lowerBound + width * Double(column + 1) / Double(columns)
                let first = min(max(Int(start.rounded(.down)), 0), last)
                let stop = min(max(Int(end.rounded(.up)) - 1, first), last)
                var peak = -Float.infinity
                for i in first ... stop where bins[i] > peak { peak = bins[i] }
                out[column] = peak
            }
        }
        return out
    }
}

/// Holds the highest level each bin has reached, decaying slowly, for a
/// peak-hold trace over the live spectrum.
public struct PeakHold: Sendable {
    public private(set) var levels: [Float] = []
    /// How far a held peak falls per update, in dB. 0 holds forever.
    public var decayDB: Float

    public init(decayDB: Float = 0.5) {
        self.decayDB = decayDB
    }

    public mutating func update(with spectrum: [Float]) {
        if levels.count != spectrum.count {
            levels = spectrum
            return
        }
        for i in levels.indices {
            levels[i] = max(levels[i] - decayDB, spectrum[i])
        }
    }

    public mutating func reset() { levels = [] }
}
