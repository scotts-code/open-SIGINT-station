// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What the scheduler wants done.
public enum ScanAction: Sendable, Equatable {
    /// Retune the receiver to this step.
    case tune(ScanStep, revisit: Bool)
    /// A visit ended.
    case stepFinished(ScanStepResult)
    /// A pass over every step ended (its number, from 1).
    case passFinished(Int)
    /// The planned passes are done.
    case finished
}

/// What the scan is doing.
public enum ScanPhase: String, Sendable, Equatable, Codable {
    case idle, settling, dwelling, paused, finished
}

/// What the scheduler remembers about each step between visits.
public struct ScanStepHistory: Sendable, Equatable, Codable {
    public var visits = 0
    public var lastVisit: Double?
    /// Candidates were found on any visit (the step is watched for revisits).
    public var hadSignals = false
    /// A candidate came and went during a dwell.
    public var intermittent = false
    public var lastSignal: Double?
}

/// Steps the receiver through a plan: tune, wait for the tuner to settle,
/// dwell (longer where there is something to measure), move on, and come
/// back to steps that had signals so intermittent ones are caught.
///
/// Pure and time-driven: the caller passes in each spectrum line with its
/// time and carries out the returned actions, so it runs the same against a
/// receiver, a recording or a test.
public struct ScanScheduler: Sendable {
    public let plan: ScanPlan
    public let steps: [ScanStep]
    public var context: ScanMeasurementContext
    /// Wait for the inventory's modulation measurement (set by the caller
    /// when the inventory is on and the plan asks for it).
    public var requireCharacterization = false

    public private(set) var phase: ScanPhase = .idle
    public private(set) var currentIndex: Int?
    public private(set) var currentIsRevisit = false
    /// The pass in progress, from 1.
    public private(set) var pass = 1
    public private(set) var history: [ScanStepHistory]
    public private(set) var totalVisits = 0
    public private(set) var revisitVisits = 0
    public private(set) var accumulator: ScanStepAccumulator?
    public private(set) var settleStart: Double = 0
    public private(set) var startTime: Double?
    /// Index of the next step in sweep order.
    private var cursor = 0

    public init(plan: ScanPlan, steps: [ScanStep], context: ScanMeasurementContext = ScanMeasurementContext()) {
        self.plan = plan
        self.steps = steps
        self.context = context
        history = Array(repeating: ScanStepHistory(), count: steps.count)
    }

    public var currentStep: ScanStep? { currentIndex.map { steps[$0] } }
    public var isActive: Bool { phase == .settling || phase == .dwelling }

    /// Starts at the first step.
    public mutating func start(at time: Double) -> [ScanAction] {
        guard !steps.isEmpty else {
            phase = .finished
            return [.finished]
        }
        startTime = time
        pass = 1
        cursor = 0
        return [go(to: 0, revisit: false, time: time)]
    }

    /// Takes one spectrum line.
    public mutating func line(powerDB: [Float], centerHz: Double?, sampleRate: Double, time: Double) -> [ScanAction] {
        guard let index = currentIndex, let center = centerHz else { return [] }
        let step = steps[index]
        // Lines from before the retune reached the receiver are on the old axis.
        guard abs(center - step.centerHz) <= max(1, 1e-9 * step.centerHz) else { return [] }
        switch phase {
        case .settling:
            guard time - settleStart >= plan.settleSeconds else { return [] }
            phase = .dwelling
            var accumulator = ScanStepAccumulator(step: step, plan: plan, context: context, pass: pass,
                                                  revisit: currentIsRevisit, start: time)
            accumulator.requireCharacterization = requireCharacterization
            accumulator.add(powerDB: powerDB, centerHz: center, sampleRate: sampleRate, time: time)
            self.accumulator = accumulator
            return []
        case .dwelling:
            guard var accumulator else { return [] }
            accumulator.requireCharacterization = requireCharacterization
            accumulator.add(powerDB: powerDB, centerHz: center, sampleRate: sampleRate, time: time)
            self.accumulator = accumulator
            guard let reason = accumulator.decision(at: time) else { return [] }
            return finishStep(reason, time: time)
        default:
            return []
        }
    }

    /// Hands the accumulator the frequency ranges the inventory has characterized.
    public mutating func markCharacterized(_ ranges: [ClosedRange<Double>]) {
        accumulator?.markCharacterized(ranges)
    }

    /// Holds the scan on the current step; nothing is collected until resumed.
    public mutating func pause() {
        guard isActive else { return }
        accumulator = nil
        phase = .paused
    }

    /// Resumes on the step it paused at (retuning, in case the receiver moved).
    public mutating func resume(at time: Double) -> [ScanAction] {
        guard phase == .paused, let index = currentIndex else { return [] }
        return [go(to: index, revisit: currentIsRevisit, time: time, counting: false)]
    }

    /// Ends the scan; returns the partial visit, if any lines were collected.
    public mutating func stop() -> ScanStepResult? {
        defer {
            accumulator = nil
            phase = .finished
        }
        guard let accumulator, accumulator.lineCount > 0 else { return nil }
        return accumulator.result(end: .interrupted)
    }

    // MARK: Moving

    private mutating func go(to index: Int, revisit: Bool, time: Double, counting: Bool = true) -> ScanAction {
        currentIndex = index
        currentIsRevisit = revisit
        phase = .settling
        settleStart = time
        accumulator = nil
        if counting {
            totalVisits += 1
            if revisit { revisitVisits += 1 }
        }
        return .tune(steps[index], revisit: revisit)
    }

    private mutating func finishStep(_ reason: DwellEnd, time: Double) -> [ScanAction] {
        guard let index = currentIndex, let accumulator else { return [] }
        let result = accumulator.result(end: reason)
        self.accumulator = nil
        var h = history[index]
        h.visits += 1
        h.lastVisit = time
        if !result.candidates.isEmpty {
            h.hadSignals = true
            h.lastSignal = time
        }
        if result.candidates.contains(where: \.intermittent) { h.intermittent = true }
        history[index] = h

        var actions: [ScanAction] = [.stepFinished(result)]
        // A revisit does not move the sweep along.
        if !currentIsRevisit { cursor += 1 }
        if cursor >= steps.count {
            actions.append(.passFinished(pass))
            if plan.passes > 0 && pass >= plan.passes {
                phase = .finished
                actions.append(.finished)
                return actions
            }
            pass += 1
            cursor = 0
        }
        if let revisit = dueRevisit(at: time, excluding: index) {
            actions.append(go(to: revisit, revisit: true, time: time))
        } else {
            actions.append(go(to: cursor, revisit: false, time: time))
        }
        return actions
    }

    /// The most overdue watched step, if revisits are on, one is due and the
    /// revisit share allows another.
    public func dueRevisit(at time: Double, excluding current: Int) -> Int? {
        guard plan.revisitSeconds > 0, plan.revisitShare > 0, steps.count > 1 else { return nil }
        let share = min(plan.revisitShare, 0.5)
        guard Double(revisitVisits + 1) / Double(totalVisits + 1) <= share else { return nil }
        var best: (index: Int, overdue: Double)?
        for (i, h) in history.enumerated() where h.hadSignals && i != current && i != cursor {
            guard let last = h.lastVisit else { continue }
            let overdue = time - last - plan.revisitSeconds
            guard overdue >= 0 else { continue }
            if best == nil || overdue > best!.overdue { best = (i, overdue) }
        }
        return best?.index
    }

    /// Longest time since a watched step was last visited, seconds.
    public func longestRevisitGap(at time: Double) -> Double? {
        history.filter(\.hadSignals).compactMap { $0.lastVisit.map { time - $0 } }.max()
    }
}
