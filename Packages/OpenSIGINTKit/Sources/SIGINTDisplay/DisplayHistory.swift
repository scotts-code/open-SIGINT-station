// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A moment in a played-back recording.
public struct RecordedTime: Sendable, Equatable {
    public var seconds: Double
    /// True when `seconds` counts from 2001-01-01; false when the recording
    /// does not say when it was made, and they count from its first sample.
    public var isClock: Bool

    public init(seconds: Double, isClock: Bool) {
        self.seconds = seconds
        self.isClock = isClock
    }
}

/// One stored waterfall line in the long display history.
///
/// Levels are kept at screen resolution (at most `DisplayHistory.maximumColumns`
/// columns across the whole captured span, each the strongest bin it covers)
/// and quantized to one byte, so an hour at 30 lines a second fits in about
/// 440 MB. The raw signal is not here: it is in the IQ buffer, for as long
/// as that reaches back.
public struct HistoryLine: Sendable, Equatable {
    /// Wall-clock time of the line, seconds since 2001-01-01 (as
    /// `Date.timeIntervalSinceReferenceDate`). It only ever goes up.
    public var time: Double
    /// For a line of a played-back recording, when its signal was received:
    /// what to show. It goes back where the recording starts over or is
    /// moved, so order lines by `time` or their numbers. Nil for a receiver.
    public var recorded: RecordedTime?
    /// Index (in the source's sample count) of the last sample in the line.
    public var sampleIndex: Int
    /// Samples the line's FFT covered, so the line spans
    /// `sampleIndex - samplesPerLine ..< sampleIndex`.
    public var samplesPerLine: Int
    public var channel: Int
    /// Which run of the source the line came from: sample indices restart
    /// when a source restarts, so they only compare within one session.
    public var session: Int
    public var centerFrequency: Double?
    public var sampleRate: Double
    /// Quantized levels, lowest frequency first: see `DisplayHistory.level(byte:)`.
    public var levels: [UInt8]
    /// The dB scale the line was shown with when it arrived (floor, ceiling).
    public var floorDB: Float
    public var ceilingDB: Float
    /// Run of lines made with the same settings (FFT size, window,
    /// averaging, rate, tuning, gain): levels only compare within one.
    public var segment: Int
    /// The part that was zoomed in on when the line arrived, at finer
    /// resolution. For display only: measurements use `levels`.
    public var detail: HistoryDetail?

    public init(time: Double, sampleIndex: Int, samplesPerLine: Int, channel: Int = 0, session: Int = 0,
                centerFrequency: Double?, sampleRate: Double, levels: [UInt8], floorDB: Float, ceilingDB: Float,
                segment: Int = 0, recorded: RecordedTime? = nil) {
        self.segment = segment
        self.time = time
        self.recorded = recorded
        self.sampleIndex = sampleIndex
        self.samplesPerLine = samplesPerLine
        self.channel = channel
        self.session = session
        self.centerFrequency = centerFrequency
        self.sampleRate = sampleRate
        self.levels = levels
        self.floorDB = floorDB
        self.ceilingDB = ceilingDB
    }

    /// The captured span, hertz (relative to the center when that is unknown).
    public var span: ClosedRange<Double> {
        let center = centerFrequency ?? 0
        return (center - sampleRate / 2) ... (center + sampleRate / 2)
    }

    /// Level in dBFS at `frequency` as drawn in a view of `visible`: from
    /// the fine part where that is shown, else the line's own levels.
    public func level(at frequency: Double, visible: ClosedRange<Double>) -> Float? {
        guard let detail, detail.shows(in: visible), detail.span.contains(frequency) else { return level(at: frequency) }
        let width = detail.span.upperBound - detail.span.lowerBound
        let index = min(Int((frequency - detail.span.lowerBound) / width * Double(detail.levels.count)), detail.levels.count - 1)
        return DisplayHistory.level(byte: detail.levels[index])
    }

    /// Level in dBFS at `frequency`, or nil outside the line's span.
    public func level(at frequency: Double) -> Float? {
        let span = self.span
        guard !levels.isEmpty, span.contains(frequency) else { return nil }
        let fraction = (frequency - span.lowerBound) / (span.upperBound - span.lowerBound)
        let column = min(Int(fraction * Double(levels.count)), levels.count - 1)
        return DisplayHistory.level(byte: levels[column])
    }

    /// The line as the classic waterfall shows it: drawn where it was on
    /// screen, so after a retune it keeps its place instead of following
    /// its frequencies. Moves the line's span to center on `center`; a line
    /// with no known center, or no `center` given, is returned as is.
    public func placed(followingTuning: Bool, currentCenter center: Double?) -> HistoryLine {
        guard !followingTuning, let center, let old = centerFrequency, old != center else { return self }
        var copy = self
        if let span = detail?.span {
            copy.detail?.span = (span.lowerBound + center - old) ... (span.upperBound + center - old)
        }
        copy.centerFrequency = center
        return copy
    }
}

/// The scrollable waterfall's memory: up to `capacity` lines in a ring,
/// each addressed by an absolute line number that never changes (the first
/// line ever appended is 0), so a paused view stays put as new lines arrive.
public struct DisplayHistory: Sendable {
    /// Widest stored line; wider spectra are reduced keeping peaks.
    public static let maximumColumns = 4_096
    /// Quantization: byte 0 is `floorDB`, each step is `stepDB`, so 255 is
    /// about 0 dBFS.
    public static let floorDB: Float = -170
    public static let stepDB: Float = 170.0 / 255.0
    /// Lines that keep their fine part (`HistoryLine.detail`): 15 minutes at
    /// 30 lines a second, about 50 MB. Older lines keep their own levels.
    public static let detailLines = 27_000

    public private(set) var capacity: Int
    private var storage: [HistoryLine] = []
    private var head = 0
    /// Lines ever appended; the newest line's number is `appendedCount - 1`.
    public private(set) var appendedCount = 0

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
    }

    /// A history of these lines only (oldest first), the newest of them with
    /// number `appendedCount - 1`.
    public init(lines: [HistoryLine], appendedCount: Int, capacity: Int) {
        self.capacity = max(capacity, 1)
        storage = Array(lines.suffix(self.capacity))
        self.appendedCount = max(appendedCount, storage.count)
    }

    /// Lines held for `seconds` of history at `linesPerSecond`.
    public static func capacity(seconds: Double, linesPerSecond: Double) -> Int {
        max(Int((seconds * max(linesPerSecond, 0.1)).rounded(.up)), 1)
    }

    /// Approximate memory for `seconds` of history: levels plus the line's
    /// fixed fields.
    public static func estimatedBytes(seconds: Double, linesPerSecond: Double, columns: Int = maximumColumns) -> Int {
        capacity(seconds: seconds, linesPerSecond: linesPerSecond) * (columns + 96)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    /// Number of the oldest line still held, or nil when empty.
    public var oldestNumber: Int? { storage.isEmpty ? nil : appendedCount - storage.count }
    public var newestNumber: Int? { storage.isEmpty ? nil : appendedCount - 1 }
    public var newest: HistoryLine? { newestNumber.flatMap { line(number: $0) } }

    public mutating func append(_ line: HistoryLine) {
        if storage.count < capacity {
            storage.append(line)
        } else {
            storage[head] = line
            head = (head + 1) % capacity
        }
        appendedCount += 1
        let expired = appendedCount - 1 - Self.detailLines
        if let oldest = oldestNumber, expired >= oldest {
            let start = storage.count < capacity ? 0 : head
            storage[(start + expired - oldest) % storage.count].detail = nil
        }
    }

    /// Changes how many lines are kept, keeping the newest.
    public mutating func resize(capacity newCapacity: Int) {
        let newCapacity = max(newCapacity, 1)
        guard newCapacity != capacity else { return }
        var kept = newestFirst(limit: newCapacity)
        kept.reverse()
        storage = kept
        head = 0
        capacity = newCapacity
    }

    /// Puts another line in the place of one still held.
    public mutating func replace(number: Int, with line: HistoryLine) {
        guard let oldest = oldestNumber, number >= oldest, number < appendedCount else { return }
        let start = storage.count < capacity ? 0 : head
        storage[(start + number - oldest) % storage.count] = line
    }

    public mutating func removeAll() {
        storage.removeAll()
        head = 0
    }

    /// The line with absolute number `number`, if still held.
    public func line(number: Int) -> HistoryLine? {
        guard let oldest = oldestNumber, number >= oldest, number < appendedCount else { return nil }
        let offset = number - oldest
        let start = storage.count < capacity ? 0 : head
        return storage[(start + offset) % storage.count]
    }

    /// Up to `limit` lines, newest first.
    public func newestFirst(limit: Int) -> [HistoryLine] {
        guard let newest = newestNumber, let oldest = oldestNumber else { return [] }
        var out: [HistoryLine] = []
        out.reserveCapacity(min(limit, storage.count))
        var number = newest
        while number >= oldest && out.count < limit {
            if let line = line(number: number) { out.append(line) }
            number -= 1
        }
        return out
    }

    /// Up to `count` lines going back from line `top` (newest first).
    public func lines(from top: Int, count: Int) -> [HistoryLine] {
        guard let oldest = oldestNumber, count > 0 else { return [] }
        var out: [HistoryLine] = []
        out.reserveCapacity(count)
        var number = min(top, appendedCount - 1)
        while number >= oldest && out.count < count {
            if let line = line(number: number) { out.append(line) }
            number -= 1
        }
        return out
    }

    /// Number of the newest line at or before `time`, if any is held.
    public func number(atOrBefore time: Double) -> Int? {
        guard var low = oldestNumber, var high = newestNumber else { return nil }
        guard let first = line(number: low), first.time <= time else { return nil }
        while low < high {
            let mid = (low + high + 1) / 2
            if let line = line(number: mid), line.time <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // MARK: Quantization

    public static func byte(level db: Float) -> UInt8 {
        guard db.isFinite else { return 0 }
        let step = ((db - floorDB) / stepDB).rounded()
        return UInt8(min(max(step, 0), 255))
    }

    public static func level(byte: UInt8) -> Float {
        floorDB + Float(byte) * stepDB
    }

    /// Reduces a spectrum to at most `maximumColumns` bytes, keeping the
    /// strongest bin in each column.
    public static func quantize(_ powerDB: [Float], columns: Int = maximumColumns) -> [UInt8] {
        let width = min(powerDB.count, columns)
        guard width > 0 else { return [] }
        let reduced = width == powerDB.count
            ? powerDB
            : WaterfallHistory.decimate(powerDB, binRange: 0 ... Double(powerDB.count), columns: width)
        var out = [UInt8](repeating: 0, count: width)
        for i in 0 ..< width { out[i] = byte(level: reduced[i]) }
        return out
    }

    /// Levels of `line` resampled to `columns` across `visible` (hertz):
    /// each column keeps the strongest stored column it covers; columns
    /// outside the line's span are -300 dB, below any floor. Lines from an
    /// earlier tuning are drawn where they were.
    public static func resample(_ line: HistoryLine, visible: ClosedRange<Double>, columns: Int) -> [Float] {
        var out = [Float](repeating: -300, count: max(columns, 0))
        let span = line.span
        let spanWidth = span.upperBound - span.lowerBound
        let visibleWidth = visible.upperBound - visible.lowerBound
        let stored = line.levels.count
        guard columns > 0, stored > 0, spanWidth > 0, visibleWidth > 0 else { return out }
        let perStored = spanWidth / Double(stored)
        for column in 0 ..< columns {
            let f0 = visible.lowerBound + visibleWidth * Double(column) / Double(columns)
            let f1 = visible.lowerBound + visibleWidth * Double(column + 1) / Double(columns)
            if f1 <= span.lowerBound || f0 >= span.upperBound { continue }
            let first = max(Int(((f0 - span.lowerBound) / perStored).rounded(.down)), 0)
            let last = min(max(Int(((f1 - span.lowerBound) / perStored).rounded(.up)) - 1, first), stored - 1)
            guard first <= last else { continue }
            var peak: UInt8 = 0
            for i in first ... last where line.levels[i] > peak { peak = line.levels[i] }
            out[column] = level(byte: peak)
        }
        return out
    }
}

/// Choices offered for the waterfall's scrollable depth.
public enum HistoryDepth: Int, CaseIterable, Identifiable, Sendable, Codable {
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case oneHour = 3_600
    case fourHours = 14_400

    public var id: Int { rawValue }
    public var seconds: Double { Double(rawValue) }

    public var name: String {
        switch self {
        case .fiveMinutes: return "5 min"
        case .fifteenMinutes: return "15 min"
        case .oneHour: return "1 hour"
        case .fourHours: return "4 hours"
        }
    }
}

/// Memory sizes as people read them: "440 MB", "1.8 GB".
public func formattedBytes(_ bytes: Int) -> String {
    let value = Double(bytes)
    if value >= 1e9 { return String(format: "%.1f GB", value / 1e9) }
    if value >= 1e6 { return String(format: "%.0f MB", value / 1e6) }
    return String(format: "%.0f kB", value / 1e3)
}
