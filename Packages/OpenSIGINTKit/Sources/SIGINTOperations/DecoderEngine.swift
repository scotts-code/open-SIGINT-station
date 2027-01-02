// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTDecode
import SIGINTStation

/// The live decoding state, off the main actor. Every job of the plan has
/// its own lane: a pipeline with that one job, and its own place in the raw
/// IQ buffer. Lanes run side by side, so a slow decoder holds up no other.
package actor DecoderEngine {
    package struct StepResult {
        var events: [DecoderPipelineEvent] = []
        var newPlan: DecoderPlan?
        /// Jobs of the new plan that go on with the text of an earlier one, by its ID.
        var goingOn: [String: String] = [:]
    }
    /// Takes what a lane found, as soon as it is found.
    package typealias Delivery = @Sendable ([DecoderPipelineEvent]) async -> Void

    /// Used by one task at a time: its own while `task` is set, else the engine.
    private final class Lane: @unchecked Sendable {
        let job: DecodeJob
        let pipeline: DecoderPipeline
        let follower: RingFollower
        init(job: DecodeJob, pipeline: DecoderPipeline, follower: RingFollower) {
            (self.job, self.pipeline, self.follower) = (job, pipeline, follower)
        }
    }

    /// What the engine knows of a lane without looking inside it.
    private struct LaneState {
        var lane: Lane
        var task: Task<Void, Never>?
        /// The turn it last ran in: the one that waited longest goes first.
        var turn = 0
        var isReceivingPicture = false
        /// Retuned under it, or it fell out of the buffer: it starts again.
        var hasFailed = false
    }

    private var lanes: [LaneState] = []
    /// Replaced lanes still at work. They count as busy.
    private var leaving = 0
    private var turn = 0
    /// What was found since the last step that gives its events back.
    private var found: [(job: Int, events: [DecoderPipelineEvent])] = []
    private var timeBase: DecoderTimeBase?
    /// The center and sample rate the plan was made for; nil without a plan.
    private var tuning: (hz: Double, rate: Double)?
    /// The Listen frequency the plan was made for.
    private var planListenHz: Double?
    /// The Listen filter it was made for.
    private var planFilter: ClosedRange<Double>?
    /// The analysis band it was made for.
    private var planBand: ClosedRange<Double>?

    /// The settings changed: make a new plan at the next step.
    private var isStale = false
    /// A picture is received on the band of an earlier Listen frequency,
    /// which is kept until the picture ends.
    private var heldJob: String?
    /// Changes when everything starts over.
    private var generation = 0

    /// At most this many lanes work at once, so that half of the Mac stays
    /// free for the display, the sound and other programs.
    private let maximumBusy: Int

    package init(maximumBusy: Int = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) { self.maximumBusy = maximumBusy }

    package func planAgain() { isStale = true }

    package func reset() {
        generation += 1
        leaving += lanes.filter { $0.task != nil }.count
        lanes = []
        found = []
        tuning = nil
        timeBase = nil
        heldJob = nil
        planListenHz = nil
    }

    /// Most samples read from the buffer per step before starting over
    /// (decoding fell far behind).
    package static let maximumBacklogSeconds = 30.0

    /// Plans again if something changed, and sets every lane that has nothing
    /// to do on the new samples.
    /// - Parameter deliver: takes the events of each lane when it has them,
    ///   and the step waits for none. A step with a new plan does not start
    ///   the new lanes then, so that the caller knows the plan before their
    ///   first events: call again. Without it the step waits for all lanes and returns their events.
    package func step(capture: SourceEngine, channel: Int, settings: DecoderSettings, registry: DecoderRegistry,
              usableHalfWidth: Double?, analysisBand: ClosedRange<Double>? = nil, listenHz: Double? = nil,
              listenFilter: ClosedRange<Double> = -300 ... 300, now: Double, isRecording: Bool = false,
              notches: [NotchBand] = [], deliver: Delivery? = nil) async -> StepResult {
        var result = StepResult()
        guard let range = capture.sampleRange(channel: channel), !range.isEmpty,
              let probe = capture.slice(channel: channel, range: (range.upperBound - 1) ..< range.upperBound),
              let fc = probe.centerFrequency, probe.sampleRate > 0 else { return result }
        let rate = probe.sampleRate
        // A recording that jumped counts its samples anew, and no wall clock
        // puts its times right: everything starts over, the clock too.
        if isRecording, lanes.contains(where: \.hasFailed) || timeBase.map({ range.upperBound < $0.referenceIndex }) ?? false { reset() }
        let heldEnded = heldJob.map { id in !lanes.contains { $0.lane.job.id == id && $0.isReceivingPicture } } ?? false
        let isSameTuning = tuning.map { $0.hz == fc && $0.rate == rate } ?? false
        if !isSameTuning || isStale || heldEnded || lanes.contains(where: \.hasFailed) || planListenHz != listenHz || planBand != analysisBand
            || (settings.inListenFilter && planFilter != listenFilter) {
            var plan = DecoderPlan.make(settings: settings, centerHz: fc, sampleRate: rate, usableHalfWidth: usableHalfWidth,
                                        listenHz: listenHz, listenFilter: listenFilter, analysisBand: analysisBand, registry: registry)
            planListenHz = listenHz
            planBand = analysisBand
            planFilter = listenFilter
            // What a move of the Listen frequency does not touch goes on as it
            // was. Tuning a little should not break up a text either: then the
            // new lane goes on after its last character. Both keep the old clock.
            let old = isSameTuning ? lanes : []
            isStale = false
            heldJob = nil
            // Tuning a little must not cut off a picture either: its band stays until it ends.
            if let job = old.first(where: { $0.isReceivingPicture && !DecoderFrequencies.isStandardSSTV($0.lane.job.id) })?.lane.job,
               let i = plan.jobs.firstIndex(where: { $0.decoderID == SSTVDecoder.liveID && !DecoderFrequencies.isStandardSSTV($0.id) }),
               plan.jobs[i] != job, plan.jobs[i].lowerHz < job.upperHz, job.lowerHz < plan.jobs[i].upperHz {
                plan.jobs[i] = job
                heldJob = job.id
            }
            // Text goes on from where its lane stops, so that one must be done.
            let replaced = old.filter { state in !plan.jobs.contains(state.lane.job) && DecoderPipeline.byCharacter.contains(state.lane.job.decoderID) }
            let before = generation
            for state in replaced { await state.task?.value }
            guard generation == before else { return result }

            let base = (isSameTuning ? timeBase : nil) ?? DecoderTimeBase(referenceIndex: range.upperBound, referenceTime: now, sampleRate: rate)
            // Not from before the receiver was tuned here: that is another signal.
            let tuned = capture.ring(channel: channel)?.segment(at: range.upperBound - 1)?.startIndex ?? range.lowerBound
            var next: [LaneState] = []
            for job in plan.jobs {
                // As it is now, not as it was before the wait.
                if isSameTuning, let same = lanes.first(where: { $0.lane.job == job && !$0.hasFailed }) {
                    next.append(same)
                    result.goingOn[job.id] = job.id
                    continue
                }
                var one = plan
                one.jobs = [job]
                let pipeline = DecoderPipeline(plan: one, registry: registry, centerHz: fc, sampleRate: rate, timeBase: base)
                let from = replaced.first { $0.lane.job.decoderID == job.decoderID }
                let goingOn = from.map { pipeline.goOn(from: $0.lane.pipeline) } ?? [:]
                result.goingOn.merge(goingOn) { a, _ in a }
                // Far enough back to decode the slot under way, if the buffer
                // still holds it. The one before may have been a few seconds behind.
                let back: Double
                switch job.timing {
                case let .slotted(period, preroll, length): back = min(period, length) + preroll + 1
                case let .continuous(longest, preamble): back = longest + preamble + 1 + (goingOn.isEmpty ? 0 : 3)
                }
                let start = range.upperBound - Int(min(back, Self.maximumBacklogSeconds) * rate)
                // Starting may reach back the whole backlog, so there is room
                // beyond it. Lost samples read as silence, so slots keep their time.
                let follower = RingFollower(engine: capture, tuner: channel, maximumLag: Self.maximumBacklogSeconds + 10,
                                            from: max(range.lowerBound, tuned, start), gaps: .silence)
                next.append(LaneState(lane: Lane(job: job, pipeline: pipeline, follower: follower)))
            }
            leaving += lanes.filter { state in state.task != nil && !next.contains { $0.lane === state.lane } }.count
            lanes = next
            tuning = (fc, rate)
            timeBase = base
            result.newPlan = plan
        }
        // Keep slot timing on the wall clock if the sample clock wanders.
        // A recording can pause, so its count of samples is the only clock.
        if !isRecording, let base = timeBase, abs(base.time(ofSample: range.upperBound) - now) > 0.5 {
            timeBase = DecoderTimeBase(referenceIndex: range.upperBound, referenceTime: now, sampleRate: rate)
        }
        guard let tuning, let timeBase else { return result }
        turn += 1
        let pass = Pass(capture: capture, end: range.upperBound, tuning: tuning, timeBase: timeBase, isRecording: isRecording,
                        notches: notches)
        if let deliver {
            // Listen may move at every step: what does not follow it goes on meanwhile.
            start(pass, newToo: result.newPlan == nil, deliver: deliver)
            return result
        }
        // All of them, a few at a time.
        while true {
            start(pass, newToo: true, deliver: nil)
            guard let busy = lanes.first(where: { $0.task != nil })?.task else { break }
            await busy.value
        }
        result.events += found.sorted { $0.job < $1.job }.flatMap(\.events)
        found = []
        return result
    }

    /// What the lanes of one step have in common.
    private struct Pass: Sendable {
        var capture: SourceEngine
        /// Index past the last sample to read.
        var end: Int
        var tuning: (hz: Double, rate: Double)
        var timeBase: DecoderTimeBase
        var isRecording: Bool
        /// What the decoders leave out, radio frequencies.
        var notches: [NotchBand]
    }

    /// Starts the lanes that have not run in this turn, as many as may work at once.
    /// - Parameter newToo: also the ones that have never run.
    private func start(_ pass: Pass, newToo: Bool, deliver: Delivery?) {
        var free = maximumBusy - leaving - lanes.filter { $0.task != nil }.count
        let waiting = lanes.indices.filter { i in
            let state = lanes[i]
            return state.task == nil && !state.hasFailed && state.turn < turn && (newToo || state.turn > 0)
        }.sorted { lanes[$0].turn < lanes[$1].turn }
        for i in waiting {
            guard free > 0 else { return }
            free -= 1
            lanes[i].turn = turn
            let lane = lanes[i].lane
            lanes[i].task = Task.detached(priority: .medium) { [weak self] in
                let (events, isWhole) = Self.advance(lane, pass)
                let isReceiving = lane.pipeline.isReceivingPicture(lane.job.id)
                // Told before the lane counts as done: whoever waits for it knows all it found.
                if let deliver, !events.isEmpty { await deliver(events) }
                await self?.finished(lane, isReceivingPicture: isReceiving, hasFailed: !isWhole, keep: deliver == nil ? events : [])
            }
        }
    }

    private func finished(_ lane: Lane, isReceivingPicture: Bool, hasFailed: Bool, keep events: [DecoderPipelineEvent]) {
        guard let i = lanes.firstIndex(where: { $0.lane === lane }) else {
            leaving = max(0, leaving - 1)
            return
        }
        lanes[i].task = nil
        lanes[i].isReceivingPicture = isReceivingPicture
        lanes[i].hasFailed = hasFailed
        if !events.isEmpty { found.append((i, events)) }
    }

    /// Reads a lane's new samples. False when it can't go on: retuned
    /// meanwhile, fell out of the buffer, or a stream that started over.
    /// The next step starts it again on the newest samples.
    private static func advance(_ lane: Lane, _ pass: Pass) -> ([DecoderPipelineEvent], Bool) {
        lane.pipeline.retime(pass.timeBase)
        lane.pipeline.setNotches(pass.notches)
        let piece = DecoderPlan.pieceLength(sampleRate: pass.tuning.rate, atMost: 1 << 21)
        var events: [DecoderPipelineEvent] = []
        var position = lane.follower.nextIndex ?? pass.end
        while position < pass.end, let block = lane.follower.next(limit: min(piece, pass.end - position)) {
            guard block.centerFrequency == pass.tuning.hz, block.sampleRate == pass.tuning.rate,
                  let more = lane.pipeline.ingest(block.samples, startIndex: block.startIndex) else { return (events, false) }
            events += pass.isRecording ? more.map { atRecordedTime($0, pass.timeBase, pass.capture, lane.follower.tuner) } : more
            position = block.startIndex + block.count
        }
        return (events, true)
    }

    /// Puts an event at the time it was recorded, if the recording says when.
    private static func atRecordedTime(_ event: DecoderPipelineEvent, _ base: DecoderTimeBase, _ capture: SourceEngine, _ channel: Int) -> DecoderPipelineEvent {
        func recorded(_ date: Date) -> Date {
            let index = base.referenceIndex + Int(((date.timeIntervalSince1970 - base.referenceTime) * base.sampleRate).rounded())
            guard let anchor = capture.timeAnchor(channel: channel, near: index) else { return date }
            return Date(timeIntervalSince1970: anchor.time(ofSample: index))
        }
        switch event {
        case let .decoded(jobID, list):
            return .decoded(jobID: jobID, list.map { entry in
                var entry = entry
                entry.time = recorded(entry.time)
                return entry
            })
        case let .window(jobID, end, count, heard):
            return .window(jobID: jobID, end: recorded(end), count: count, heard: heard)
        case .failed:
            return event
        }
    }
}
