// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Evens out lines that arrive in groups.
///
/// An RSPduo on a Mac was seen to deliver its samples about 20 times a
/// second, so waterfall lines came two or three at a time and were drawn
/// together, in jumps. Each line has a time of its own, from its samples.
/// Here it waits until that time plus a delay just long enough for the
/// latest lines of the last few seconds to have arrived, so lines leave as
/// evenly as they were received. Lines that come evenly hardly wait.
///
/// Times are in seconds, on any clock that only goes forward.
public struct LinePacer<Line> {
    /// Most a line is held back. Lines later than this are let through at
    /// once rather than hold up all the others.
    public static var longestDelay: Double { 0.15 }
    /// How long a late line counts, at least.
    static var memory: Double { 2 }
    /// How much of a second the delay shrinks each second when it is longer
    /// than needed: too little to see in the scrolling.
    static var shrink: Double { 0.03 }

    private struct Lateness {
        var least: Double
        var most: Double
    }

    private var waiting: [(line: Line, time: Double)] = []
    /// How late lines came, in the current stretch of `memory` and the last.
    private var current: Lateness?
    private var previous: Lateness?
    private var stretchStart = 0.0
    private var lastAdded = 0.0
    private var lastTime = 0.0
    /// From a line's own time to when it leaves.
    private var offset = 0.0

    public init() {}

    public var isEmpty: Bool { waiting.isEmpty }

    /// Takes a line whose samples ended at `time`, by the count of samples,
    /// and that arrived at `now`.
    public mutating func add(_ line: Line, time: Double, now: Double) {
        let lateness = now - time
        // The count started over or jumped: the old delay means nothing.
        if let known = current, time < lastTime || abs(lateness - known.most) > 1 {
            current = nil
            previous = nil
            // So do the times of lines still waiting: by the new count their
            // turn could be minutes away, with every later line behind them.
            for index in waiting.indices { waiting[index].time = -.infinity }
        }
        if let known = current {
            if now - stretchStart > Self.memory {
                previous = known
                current = Lateness(least: lateness, most: lateness)
                stretchStart = now
            } else {
                current = Lateness(least: min(known.least, lateness), most: max(known.most, lateness))
            }
        } else {
            current = Lateness(least: lateness, most: lateness)
            stretchStart = now
            offset = lateness
        }
        let least = min(current?.least ?? lateness, previous?.least ?? lateness)
        let most = max(current?.most ?? lateness, previous?.most ?? lateness)
        let wanted = min(most, least + Self.longestDelay)
        offset = max(wanted, offset - Self.shrink * max(now - lastAdded, 0))
        lastAdded = now
        lastTime = time
        waiting.append((line, time))
    }

    /// When the next line should leave; nil with none waiting.
    public var nextDue: Double? { waiting.first.map { $0.time + offset } }

    /// The lines whose time has come, oldest first.
    public mutating func take(now: Double) -> [Line] {
        // Half a millisecond early is on time: a timer is no more exact.
        let count = waiting.prefix { $0.time + offset <= now + 0.0005 }.count
        defer { waiting.removeFirst(count) }
        return waiting.prefix(count).map(\.line)
    }

    /// Every line, due or not.
    public mutating func takeAll() -> [Line] {
        defer { waiting.removeAll(keepingCapacity: true) }
        return waiting.map(\.line)
    }

    /// Forgets the lines and how late they came (another stream).
    public mutating func reset() { self = LinePacer() }
}
