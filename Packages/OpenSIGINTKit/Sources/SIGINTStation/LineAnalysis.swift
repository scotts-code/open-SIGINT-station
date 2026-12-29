// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// Event detection and the carrier inventory for one tuner's waterfall
/// lines, run on a queue of their own instead of the main thread.
///
/// Lines go in with `submit` and are worked through in order; what each one
/// found (events, carriers) waits in an outbox until the screen side takes it
/// with `takeResults`. Everything else (settings, resets, closing events,
/// memory) goes through `withState`, which waits for the lines already
/// submitted, so the caller sees the state after them. After `withState`,
/// take the results first, then use what `withState` returned: the results
/// came from lines before it.
public final class LineAnalysis: @unchecked Sendable {
    /// One line to analyse, with what it needs from the screen side.
    public struct Line: Sendable {
        public var powerDB: [Float]
        /// The line's number in the waterfall history.
        public var number: Int
        public var time: Double
        public var sampleIndex: Int
        public var channel: Int
        public var centerFrequency: Double?
        public var sampleRate: Double
        public var linesPerSecond: Double
        /// Clean fraction of the capture (receiver profile), if known.
        public var usableFraction: Double?
        /// The receiver's center spike (`ReceiverCenter`), absolute hertz,
        /// read as noise by the detector and tracker; nil for none.
        public var centerExclusion: ClosedRange<Double>?
        public var detect: Bool
        public var inventory: Bool

        public init(powerDB: [Float], number: Int, time: Double, sampleIndex: Int, channel: Int, centerFrequency: Double?,
                    sampleRate: Double, linesPerSecond: Double, usableFraction: Double?, detect: Bool, inventory: Bool,
                    centerExclusion: ClosedRange<Double>? = nil) {
            self.powerDB = powerDB
            self.number = number
            self.time = time
            self.sampleIndex = sampleIndex
            self.channel = channel
            self.centerFrequency = centerFrequency
            self.sampleRate = sampleRate
            self.linesPerSecond = linesPerSecond
            self.usableFraction = usableFraction
            self.centerExclusion = centerExclusion
            self.detect = detect
            self.inventory = inventory
        }
    }

    /// What one line found.
    public struct Result: Sendable {
        public var number: Int
        public var time: Double
        public var inventory: Bool
        public var detect: Bool
        public var events: [SpectrumEvent]
        public var carrierChanges: [CarrierChange]
        /// The carriers on now and the slots, sent when carriers changed and
        /// every few lines otherwise (levels and ends move every line), so
        /// the screen side keeps its copies current without asking.
        public var carriers: [TrackedCarrier]?
        public var slots: [Int: CarrierSlot]?
    }

    /// Lines between copies of the carriers and slots when nothing changed.
    public static let refreshInterval = 6

    private let queue = DispatchQueue(label: "open-sigint-station.line-analysis", qos: .userInitiated)
    private let outboxLock = NSLock()
    private var outbox: [Result] = []
    // Touched only under `stateLock` (taken on `queue`, and by `withState`).
    // The queue keeps lines in order; the lock is what guards the state, so
    // the guarantee does not rest on dispatch internals (and the thread
    // sanitizer, which can't see into them on Linux, agrees).
    private let stateLock = NSLock()
    private var detector = SpectrumEventDetector()
    private var tracker = CarrierTracker()
    private var inventoryTick = 0

    public init() {}

    /// Queues a line. `wake` runs (on the queue) when the outbox goes from
    /// empty to holding a result, to have the screen side take them.
    public func submit(_ line: Line, wake: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            let result = stateLock.withLock { analyse(line) }
            let first = outboxLock.withLock { () -> Bool in
                outbox.append(result)
                return outbox.count == 1
            }
            if first { wake() }
        }
    }

    /// The results waiting, oldest first.
    public func takeResults() -> [Result] {
        outboxLock.withLock {
            defer { outbox = [] }
            return outbox
        }
    }

    /// Runs `body` on the detector and tracker after the lines submitted so
    /// far, and returns what it returns.
    public func withState<R>(_ body: (inout SpectrumEventDetector, inout CarrierTracker) throws -> R) rethrows -> R {
        // Let the lines already queued go first, then take the state.
        queue.sync {}
        return try stateLock.withLock { try body(&detector, &tracker) }
    }

    // On `queue`, under `stateLock`.
    private func analyse(_ line: Line) -> Result {
        var result = Result(number: line.number, time: line.time, inventory: line.inventory, detect: line.detect,
                            events: [], carrierChanges: [], carriers: nil, slots: nil)
        if line.inventory {
            if let fraction = line.usableFraction { tracker.usableFraction = fraction }
            tracker.centerExclusion = line.centerExclusion
            result.carrierChanges = tracker.process(line.powerDB, time: line.time, centerFrequency: line.centerFrequency,
                                                    sampleRate: line.sampleRate)
            inventoryTick += 1
            if !result.carrierChanges.isEmpty || inventoryTick % Self.refreshInterval == 0 {
                result.carriers = tracker.current
                result.slots = tracker.slots
            }
        }
        if line.detect {
            if let fraction = line.usableFraction { detector.usableFraction = fraction }
            detector.centerExclusion = line.centerExclusion
            result.events = detector.process(line.powerDB, line: line.number, time: line.time, sampleIndex: line.sampleIndex,
                                             samplesPerLine: line.powerDB.count, channel: line.channel,
                                             centerFrequency: line.centerFrequency, sampleRate: line.sampleRate,
                                             linesPerSecond: line.linesPerSecond)
        }
        return result
    }
}
