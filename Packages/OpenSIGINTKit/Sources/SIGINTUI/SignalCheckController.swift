// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTStation

/// Check Signal: tells where the line at a marker is made, by moving the
/// receiver a little, watching how the line moves, and going back.
@MainActor
@Observable
public final class SignalCheckController {
    /// One sighting of the line.
    public struct Sighting: Sendable, Equatable {
        public var center: Double
        public var frequency: Double
    }

    public struct Finding: Sendable, Equatable {
        public var response: TuningResponse
        /// The line at each center, in the order measured.
        public var sightings: [Sighting]
        /// The multiple as measured over the widest move, before rounding.
        public var measuredMultiple: Double
        public var verdict: SignalVerdict
        /// What it says of the receiver's other lines.
        public var pattern: ClockPattern?
        /// For a comb: how many of the lines followed moved like this one.
        public var agreeing: (Int, of: Int)?

        public static func == (a: Finding, b: Finding) -> Bool {
            a.response == b.response && a.sightings == b.sightings && a.measuredMultiple == b.measuredMultiple && a.verdict == b.verdict
                && a.pattern == b.pattern && a.agreeing?.0 == b.agreeing?.0 && a.agreeing?.of == b.agreeing?.of
        }
    }

    public enum Outcome: Sendable, Equatable {
        case found(Finding)
        case unsure(String)
        case stopped(String)
    }

    public enum Obstacle: Sendable, Equatable {
        case noReceiver, recording, scanning, busy

        public var text: String {
            switch self {
            case .noReceiver: return "Start a receiver first. A recording can't be retuned."
            case .recording: return "Stop recording first: the check moves the receiver for a few seconds."
            case .scanning: return "Stop the scan first."
            case .busy: return "Wait until the other measurement is done."
            }
        }
    }

    public private(set) var isRunning = false
    /// The birdie hunt running now, or done last.
    public private(set) var hunt: BirdieHunt?
    public var isHunting: Bool { isRunning && hunt?.isRunning == true }
    /// How far a check has got, 0 to 1.
    public private(set) var progress = 0.0
    /// The marker checked last, or now.
    public private(set) var markerID: UUID?
    /// The comb checked last, or now, instead of a marker.
    public private(set) var combID: TrackedComb.ID?
    public private(set) var outcome: Outcome?
    /// The pattern just saved.
    public private(set) var saved: ClockPattern?

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Set while the check itself moves the receiver.
    @ObservationIgnored private var driving = false
    /// The center to go back to.
    @ObservationIgnored private var home: Double?
    @ObservationIgnored private var channel = 0
    /// Seconds averaged at each center, and thrown away after each move.
    @ObservationIgnored var seconds = 0.35
    @ObservationIgnored var settleSeconds = 0.15

    /// The moves to choose from, hertz, in order of preference. Small, so
    /// that a line that moves many times as far stays in view and listening
    /// is hardly disturbed.
    static let moves = [7_940.0, -7_940, 5_170, -5_170, 9_710, -9_710, 6_430, -6_430, 11_290, -11_290, 8_830, -8_830, 3_890, -3_890]

    init() {}

    public var obstacle: Obstacle? {
        guard let station, station.receiver != nil, station.isRunning, station.displayedSettings != nil else { return .noReceiver }
        if station.isRecording || station.isRecordingAudio { return .recording }
        if station.scanStatus.isRunning { return .scanning }
        if station.selfTest.isRunning || station.guidedRun != nil || station.interference.survey.measuring != nil { return .busy }
        return nil
    }

    /// Checks the line at a marker: one small move and back.
    public func check(marker id: UUID) {
        guard !isRunning, let station, let marker = station.marker(id: id) else { return }
        markerID = id
        combID = nil
        saved = nil
        outcome = nil
        begin { [weak self] center in await self?.run(marker, center: center) }
    }

    /// Checks a comb the same way, by its strongest lines.
    public func check(comb id: TrackedComb.ID) {
        guard !isRunning, let comb = station?.interference.combs.first(where: { $0.id == id })?.comb else { return }
        markerID = nil
        combID = id
        saved = nil
        outcome = nil
        begin { [weak self] center in await self?.run(comb, id, center: center) }
    }

    private func begin(_ work: @escaping @MainActor (Double) async -> Void) {
        progress = 0
        if let obstacle {
            outcome = .stopped(obstacle.text)
            return
        }
        guard let station, let center = station.displayedSettings?.centerFrequencyHz else { return }
        home = center
        channel = station.displayedChannel
        isRunning = true
        task = Task { await work(center) }
    }

    /// The pattern the last finding shows, if it can be saved: a multiple of
    /// the tuning against the receiver's own clock.
    public var pattern: ClockPattern? {
        guard case .found(let finding) = outcome else { return nil }
        return finding.pattern
    }

    /// Checks the last finding with a larger move, then saves its pattern.
    public func savePattern() {
        guard !isRunning, case .found(let finding) = outcome, let pattern = finding.pattern, obstacle == nil else { return }
        begin { [weak self] center in await self?.confirm(finding, pattern, center: center) }
    }

    /// Stops a check and puts the receiver back. Nothing happens when none runs.
    public func cancel() { stop("Check stopped.") }

    func finish() async { await task?.value }

    private func stop(_ text: String, putBack: Bool = true) {
        guard isRunning else { return }
        task?.cancel()
        end(.stopped(text), putBack: putBack)
    }

    private func end(_ outcome: Outcome, putBack: Bool = true) {
        guard isRunning else { return }
        if putBack, let home { move(to: home) }
        task = nil
        home = nil
        isRunning = false
        if hunt?.isRunning == true {
            hunt?.isRunning = false
            if case .stopped(let text) = outcome { hunt?.problem = text }
            if case .unsure(let text) = outcome { hunt?.problem = text }
        } else {
            self.outcome = outcome
        }
    }

    /// The receiver is about to be changed by hand, which ends a check. The
    /// change goes on from where the receiver was before the check.
    func receiverWillChange() {
        guard isRunning, !driving, let station else { return }
        if let home, let old = station.receiver?.channelSettings, old.indices.contains(channel), station.channelSettings.indices.contains(channel),
           station.channelSettings[channel].centerFrequencyHz == old[channel].centerFrequencyHz {
            station.channelSettings[channel].centerFrequencyHz = home
        }
        stop("Check stopped: the receiver was changed.", putBack: false)
    }

    func receiverWillClose() {
        // The next start should be where the user had it.
        guard isRunning, let station else { return }
        if let home, station.channelSettings.indices.contains(channel) { station.channelSettings[channel].centerFrequencyHz = home }
        stop("Check stopped: the receiver was closed.", putBack: false)
    }

    private func move(to center: Double) {
        guard let station else { return }
        let before = driving
        driving = true
        defer { driving = before }
        station.updateSettings(forChannel: channel) { $0.centerFrequencyHz = center }
    }

    // MARK: The check

    private struct Stop: Error { var text: String }

    private func run(_ marker: MeasureMarker, center: Double) async {
        do {
            let finding = try await measure(marker, center: center)
            guard !Task.isCancelled else { return }
            end(.found(finding))
            station?.log("Check Signal, marker \(marker.name): \(finding.verdict.title)")
        } catch let stop as Stop {
            guard !Task.isCancelled else { return }
            end(.unsure(stop.text))
            station?.log("Check Signal, marker \(marker.name): can't tell. \(stop.text)")
        } catch {}
    }

    private func run(_ comb: SpectralComb, _ id: TrackedComb.ID, center: Double) async {
        let name = InterferenceFormat.title(comb)
        do {
            let finding = try await measure(comb, center: center)
            guard !Task.isCancelled else { return }
            station?.interference.setOrigin(finding.verdict, of: id)
            end(.found(finding))
            station?.log("Check Signal, \(name): \(finding.verdict.title)")
        } catch let stop as Stop {
            guard !Task.isCancelled else { return }
            end(.unsure(stop.text))
            station?.log("Check Signal, \(name): can't tell. \(stop.text)")
        } catch {}
    }

    private func measure(_ comb: SpectralComb, center: Double) async throws -> Finding {
        let usable = usableWidth
        let scale = min(1, usable / 200_000)
        var before = try await observe(at: center, usable: usable, moving: false)
        progress = 0.3
        guard let strongest = TuningResponse.checkable(comb, in: before).first else { throw Stop(text: SignalVerdict.combTooWeak) }
        var candidates = Self.moves.map { ($0 * scale).rounded() }
        var problem = TuningResponse.Doubt.lost
        for _ in 0 ..< 2 {
            guard let move = TuningResponse.clearestMove(of: strongest.frequency, in: before, candidates: candidates) else { break }
            let moved = try await observe(at: center + move, usable: usable)
            progress = 0.6
            let after = try await observe(at: center, usable: usable)
            progress = 0.9
            switch TuningResponse.judge(comb: comb, before: before, moved: [moved], after: after) {
            case .success(let found):
                let response = found.response
                let there = response.found(in: moved, levelDB: response.levelDB)?.frequency ?? response.expectedFrequency(center: moved.center)
                let sightings = [Sighting(center: center, frequency: response.frequency), Sighting(center: moved.center, frequency: there)]
                var finding = finding(response, sightings, usable: usable)
                finding.agreeing = (found.agreeing, of: found.followed)
                return finding
            case .failure(let doubt): problem = doubt
            }
            candidates.removeAll { ($0 > 0) == (move > 0) }
            before = after
            progress = 0.5
        }
        throw Stop(text: problem == .noLine ? SignalVerdict.combTooWeak : SignalVerdict.text(problem))
    }

    private var usableWidth: Double {
        guard let station, let settings = station.displayedSettings else { return 0 }
        return min(station.usableWidth, 0.98 * settings.sampleRate)
    }

    private func measure(_ marker: MeasureMarker, center: Double) async throws -> Finding {
        guard let station else { throw CancellationError() }
        let usable = usableWidth
        // A narrow receiver gets smaller moves.
        let scale = min(1, usable / 200_000)
        let resolution = marker.tuning?.resolutionHz ?? 0
        let reach = max(400, 2 * resolution, station.viewport.visibleWidth * 0.004)
        let target = (marker.frequency - reach) ... (marker.frequency + reach)
        if let zone = station.receiverCenterZone(at: center), zone.contains(marker.frequency) {
            throw Stop(text: "This is the receiver's own center spike. It is always at the center, wherever you tune.")
        }
        guard abs(marker.frequency - center) < usable / 2 else {
            throw Stop(text: "The marker is outside what the receiver hears now. Tune so that the line is in view, and check again.")
        }

        var before = try await observe(at: center, usable: usable, moving: false)
        progress = 0.3
        guard let line = before.lines.filter({ target.contains($0.frequency) }).max(by: { $0.levelDB < $1.levelDB }) else {
            throw Stop(text: SignalVerdict.text(.noLine))
        }
        var candidates = Self.moves.map { ($0 * scale).rounded() }
        var problem = TuningResponse.Doubt.lost
        // One move nearly always settles it. A second, the other way, is for
        // a line that left the view or had others in its way.
        for _ in 0 ..< 2 {
            guard let move = TuningResponse.clearestMove(of: line.frequency, in: before, candidates: candidates) else { break }
            let moved = try await observe(at: center + move, usable: usable)
            progress = 0.6
            let after = try await observe(at: center, usable: usable)
            progress = 0.9
            switch TuningResponse.judge(target: target, before: before, moved: [moved], after: after) {
            case .success(let response):
                let there = response.found(in: moved, levelDB: response.levelDB)?.frequency ?? response.expectedFrequency(center: moved.center)
                let sightings = [Sighting(center: center, frequency: response.frequency), Sighting(center: moved.center, frequency: there)]
                return finding(response, sightings, usable: usable)
            case .failure(let doubt):
                problem = doubt
                guard doubt == .lost || doubt == .severalFit else { throw Stop(text: SignalVerdict.text(doubt)) }
            }
            candidates.removeAll { ($0 > 0) == (move > 0) }
            before = after
            progress = 0.5
        }
        throw Stop(text: SignalVerdict.text(problem))
    }

    private func finding(_ response: TuningResponse, _ sightings: [Sighting], usable: Double) -> Finding {
        let receiver = station?.checkReceiver ?? CheckedReceiver(name: "receiver", oscillatorAtCenter: false, mirrorsAtCenter: false)
        let first = sightings[0], widest = sightings.max { abs($0.center - first.center) < abs($1.center - first.center) }!
        return Finding(response: response, sightings: sightings,
                       measuredMultiple: (widest.frequency - first.frequency) / (widest.center - first.center) - 1,
                       verdict: SignalVerdict(response, receiver: receiver, usableWidth: usable), pattern: receiver.pattern(of: response))
    }

    /// A move of up to a tenth of the window, as far as the line stays in
    /// view: the multiple has to hold there too before it is saved.
    private func confirm(_ finding: Finding, _ pattern: ClockPattern, center: Double) async {
        let usable = usableWidth
        var response = finding.response
        do {
            guard abs(center - response.center) < 1 else {
                throw Stop(text: "The receiver was retuned since the check. Check the line again, then save its pattern.")
            }
            let smallest = finding.sightings.map { abs($0.center - center) }.max() ?? 0
            guard let step = response.confirmingMove(most: 0.1 * usable, halfWidth: 0.45 * usable, atLeast: 2 * smallest) else {
                throw Stop(text: "There is no room to check this with a larger move. Tune so that the line is nearer the middle, and check again.")
            }
            let far = try await observe(at: center + step.rounded(), usable: usable)
            progress = 0.7
            response.drift = 0
            guard let line = response.found(in: far, levelDB: response.levelDB) else {
                throw Stop(text: "The line wasn't where the pattern puts it after a larger move, so the pattern was not saved.")
            }
            guard !Task.isCancelled, let station else { return }
            let sightings = [finding.sightings[0]] + finding.sightings.dropFirst() + [Sighting(center: far.center, frequency: line.frequency)]
            station.interference.save(pattern)
            saved = pattern
            end(.found(self.finding(response, sightings, usable: usable)))
        } catch let stop as Stop {
            guard !Task.isCancelled else { return }
            end(.unsure(stop.text))
        } catch {}
    }

    /// Averages the spectrum with the receiver's center at `center`, from
    /// samples taken after the move.
    private func observe(at center: Double, usable: Double, moving: Bool = true) async throws -> TuningObservation {
        guard let station else { throw CancellationError() }
        try Task.checkCancellation()
        if moving { move(to: center) }
        try Task.checkCancellation()
        guard station.settings(forChannel: channel)?.centerFrequencyHz == center else {
            throw Stop(text: "The receiver can't be tuned a little to each side here.")
        }
        let zone = station.receiverCenterZone(at: center)
        let seen = await SignalCheckEngine.observe(capture: station.capture, channel: channel, center: center, usableWidth: usable,
                                                   hidden: zone.map { [$0] } ?? [], settle: settleSeconds, seconds: seconds)
        try Task.checkCancellation()
        guard let seen else { throw Stop(text: "No samples arrived. Check that the receiver is running.") }
        return seen
    }

    // MARK: Birdie hunt

    /// The frequencies the input in use covers.
    public var huntLimits: ClosedRange<Double>? {
        guard let station, station.receiver != nil, let settings = station.displayedSettings, let profile = station.activeProfile else { return nil }
        guard let input = profile.inputs.first(where: { $0.name == settings.inputName }) else { return nil }
        return input.range.lowerHz ... input.range.upperHz
    }

    /// Where a hunt tunes: across the range, and to the places where a line
    /// made from the receiver's clock would show.
    public func huntCenters(_ range: ClosedRange<Double>) -> [Double] {
        guard let station else { return [] }
        let steps = BirdieHunt.centers(range, limits: huntLimits, usableWidth: usableWidth)
        guard let first = steps.first, let last = steps.last else { return [] }
        let spots = BirdieHunt.clockSpots(first ... max(first, last), usableWidth: usableWidth) { station.checkReceiver(at: $0) }
        return (steps + spots).sorted()
    }

    /// Steps the receiver across `range` with nothing on its input, and
    /// sorts what it makes itself. Nothing is kept until `saveHunt`.
    public func startHunt(_ range: ClosedRange<Double>) {
        guard !isRunning else { return }
        var state = BirdieHunt(range: range)
        guard obstacle == nil else {
            state.problem = obstacle?.text
            hunt = state
            return
        }
        let centers = huntCenters(range)
        guard !centers.isEmpty else {
            state.problem = "This input doesn't cover that range."
            hunt = state
            return
        }
        state.steps = centers.count
        state.isRunning = true
        state.result.sampleRate = station?.displayedSettings?.sampleRate ?? 0
        hunt = state
        begin { [weak self] _ in await self?.runHunt(centers) }
        station?.log("Birdie hunt started, \(centers.count) steps")
    }

    public func saveHunt() {
        guard let hunt, !hunt.isRunning, !hunt.saved, !hunt.result.isEmpty else { return }
        station?.interference.save(hunt.result)
        self.hunt?.saved = true
    }

    private func runHunt(_ centers: [Double]) async {
        let usable = usableWidth
        let scale = min(1, usable / 200_000)
        do {
            for center in centers {
                let receiver = station?.checkReceiver(at: center)
                let before = try await observe(at: center, usable: usable)
                if before.lines.contains(where: { $0.heightDB >= TuningResponse.minimumHeightDB }) {
                    let move = (Self.moves[0] * scale).rounded()
                    let moved = try await observe(at: center + move, usable: usable)
                    for response in TuningResponse.sort(before: before, moved: moved) {
                        guard var pattern = receiver?.pattern(of: response) else {
                            hunt?.result.add(response, movedTo: moved.center)
                            continue
                        }
                        // Known already, or proved with a larger move first.
                        if hunt?.result.patterns.contains(where: { $0.id == pattern.id }) != true {
                            let step = response.confirmingMove(most: 0.1 * usable, halfWidth: 0.45 * usable, atLeast: 2 * abs(move))
                            guard let step else { continue }
                            let far = try await observe(at: center + step.rounded(), usable: usable)
                            guard response.found(in: far, levelDB: response.levelDB) != nil else { continue }
                            pattern.confirmedCenter = center
                            hunt?.result.patterns.append(pattern)
                        }
                        hunt?.result.patternLines += 1
                    }
                }
                try Task.checkCancellation()
                hunt?.done += 1
            }
            end(.stopped(""))
            hunt?.problem = nil
            hunt?.finished = true
        } catch let stop as Stop {
            guard !Task.isCancelled else { return }
            end(.unsure(stop.text))
        } catch {}
    }
}

/// A search for the lines a receiver makes with no antenna connected.
public struct BirdieHunt: Sendable, Equatable {
    public struct Tuned: Sendable, Equatable {
        public var center: Double
        public var lines: [SpectralLine]
    }

    public struct Result: Sendable, Equatable {
        public var sampleRate = 0.0
        /// Rules of the receiver's clock, each confirmed with a larger move.
        public var patterns: [ClockPattern] = []
        /// Lines the patterns account for.
        public var patternLines = 0
        /// Lines that keep their frequency, lowest first.
        public var steady: [SpectralLine] = []
        /// The same, with the two tunings each was seen from.
        public var steadyByTuning: [Tuned] = []
        /// Lines that keep their place on the display.
        public var fixed = 0
        /// Mirror images, and multiples the clock doesn't explain.
        public var other = 0

        public var isEmpty: Bool { patterns.isEmpty && steady.isEmpty }

        mutating func add(_ response: TuningResponse, movedTo center: Double) {
            switch response.kind {
            case .fixed: fixed += 1
            case .mirror, .oscillatorMultiple: other += 1
            case .real:
                // Neighboring steps overlap.
                guard !steady.contains(where: { abs($0.frequency - response.frequency) < 100 }) else { return }
                let line = SpectralLine(frequency: response.frequency, levelDB: response.levelDB, heightDB: 0)
                steady.append(line)
                steady.sort { $0.frequency < $1.frequency }
                for tuned in [response.center, center] {
                    if let i = steadyByTuning.firstIndex(where: { $0.center == tuned }) { steadyByTuning[i].lines.append(line) }
                    else { steadyByTuning.append(Tuned(center: tuned, lines: [line])) }
                }
            }
        }
    }

    public var range: ClosedRange<Double>
    public var steps = 0
    public var done = 0
    public var isRunning = false
    /// It got to the end of the range.
    public var finished = false
    public var saved = false
    public var problem: String?
    public var result = Result()

    public init(range: ClosedRange<Double>) { self.range = range }

    /// Seconds a step takes, about.
    public static let secondsPerStep = 1.5

    /// Places to look for patterns. A line that moves seven times as far as
    /// the center is in view over only a seventh of the display's width, so
    /// plain steps would pass most of them by. A pattern holds for a whole
    /// stretch of the oscillator, so three places for each multiple do.
    static func clockSpots(_ range: ClosedRange<Double>, usableWidth: Double, receiver: (Double) -> CheckedReceiver) -> [Double] {
        var spots: [Double] = []
        // Off the center, where the center spike would hide the line.
        let offset = 0.15 * usableWidth
        for stretch in CheckedReceiver.rspduoRanges {
            let low = max(range.lowerBound, stretch.lowerBound), high = min(range.upperBound, stretch.upperBound - 1)
            guard low < high else { continue }
            let known = receiver(low)
            guard known.oscillatorAtCenter, let clock = known.clockHz else { continue }
            for multiple in 2 ... 13 {
                let k = Double(multiple)
                let first = ((k * low - offset) / clock).rounded(.up), last = ((k * high - offset) / clock).rounded(.down)
                guard first <= last else { continue }
                let picks = Set([first, ((first + last) / 2).rounded(), last]).sorted()
                for n in picks {
                    let spot = ((n * clock + offset) / k).rounded()
                    if !spots.contains(where: { abs($0 - spot) < offset / 13 }) { spots.append(spot) }
                }
            }
        }
        return spots
    }

    /// Receiver centers that cover `range`, overlapping so that a line near
    /// an edge is well inside the next step.
    public static func centers(_ range: ClosedRange<Double>, limits: ClosedRange<Double>?, usableWidth: Double) -> [Double] {
        guard let limits, usableWidth > 0 else { return [] }
        // Room to move the center to each side.
        let margin = 0.1 * usableWidth
        let low = max(range.lowerBound, limits.lowerBound + margin), high = min(range.upperBound, limits.upperBound - margin)
        guard low < high else { return [] }
        let step = 0.8 * usableWidth
        let count = max(Int(((high - low) / step).rounded(.up)), 1)
        guard count > 1 else { return [((low + high) / 2).rounded()] }
        return (0 ..< count).map { min((low + (Double($0) + 0.5) * step).rounded(), high) }
    }
}

/// Averaging for Check Signal, off the main actor.
enum SignalCheckEngine {
    static func observe(capture: SourceEngine, channel: Int, center: Double, usableWidth: Double, hidden: [ClosedRange<Double>],
                        settle: Double, seconds: Double) async -> TuningObservation? {
        // After a move there and back, samples from before it can still be
        // arriving with the right center, and give out part way.
        for _ in 0 ..< 3 {
            switch await attempt(capture: capture, channel: channel, center: center, usableWidth: usableWidth, hidden: hidden,
                                 settle: settle, seconds: seconds) {
            case .seen(let observation): return observation
            case .moved: continue
            case .nothing: return nil
            }
        }
        return nil
    }

    private enum Attempt {
        case seen(TuningObservation), moved, nothing
    }

    private static func attempt(capture: SourceEngine, channel: Int, center: Double, usableWidth: Double, hidden: [ClosedRange<Double>],
                                settle: Double, seconds: Double) async -> Attempt {
        // Samples from before a move can still be arriving.
        var waited = 0.0
        var start: (index: Int, rate: Double)?
        let begin = capture.sampleRange(channel: channel)?.upperBound ?? 0
        while start == nil {
            if let held = capture.sampleRange(channel: channel), !held.isEmpty, held.upperBound != begin,
               let newest = capture.slice(channel: channel, range: (held.upperBound - 1) ..< held.upperBound),
               let tuned = newest.centerFrequency, abs(tuned - center) < 1 {
                start = (held.upperBound, newest.sampleRate)
                break
            }
            guard waited < 3, !Task.isCancelled else { return .nothing }
            try? await Task.sleep(for: .milliseconds(20))
            waited += 0.02
        }
        guard let start, let averager = SpectrumAverager(sampleRate: start.rate, centerFrequency: center) else { return .nothing }
        var cursor = start.index + Int(settle * start.rate)
        let end = cursor + max(Int(seconds * start.rate), 10 * averager.size)
        let middle = Double(cursor + end) / 2 / start.rate
        waited = 0
        while cursor + averager.size <= end {
            guard !Task.isCancelled, let now = capture.sampleRange(channel: channel) else { return .nothing }
            guard now.upperBound >= cursor + averager.size else {
                guard waited < 5 else { return .nothing }
                try? await Task.sleep(for: .milliseconds(20))
                waited += 0.02
                continue
            }
            waited = 0
            cursor = max(cursor, now.lowerBound)
            if let slice = capture.slice(channel: channel, range: cursor ..< cursor + averager.size) {
                guard slice.sampleRate == start.rate, abs((slice.centerFrequency ?? 0) - center) < 1 else { return .moved }
                if slice.missingSamples == 0, slice.count == averager.size { averager.add(slice.samples) }
            }
            cursor += averager.size
        }
        guard let spectrum = averager.take(), spectrum.averages >= 5 else { return .nothing }
        let half = min(usableWidth / 2, 0.49 * start.rate)
        return .seen(TuningObservation(spectrum: spectrum, center: center, time: middle, range: (center - half) ... (center + half),
                                       hidden: hidden))
    }
}

/// What is known of a receiver when judging how its lines move.
public struct CheckedReceiver: Sendable, Equatable {
    public var name: String
    /// The receiver's reference clock, hertz, where it is published.
    public var clockHz: Double?
    /// The tuning oscillator runs at the center frequency, so the frequency
    /// behind a false copy can be worked out.
    public var oscillatorAtCenter: Bool
    /// A mirror image mirrors about the center.
    public var mirrorsAtCenter: Bool

    /// Where a rule confirmed at one center holds for others.
    public var oscillatorRanges: [Range<Double>]

    public init(name: String, clockHz: Double? = nil, oscillatorAtCenter: Bool, mirrorsAtCenter: Bool, oscillatorRanges: [Range<Double>] = []) {
        self.oscillatorRanges = oscillatorRanges
        self.name = name
        self.clockHz = clockHz
        self.oscillatorAtCenter = oscillatorAtCenter
        self.mirrorsAtCenter = mirrorsAtCenter
    }

    /// The rule a line follows, when the receiver's clock is behind it.
    public func pattern(of response: TuningResponse) -> ClockPattern? {
        guard case .oscillatorMultiple = response.kind, oscillatorAtCenter, let clockHz, response.clockMultiple(clockHz) != nil,
              let range = oscillatorRanges.first(where: { $0.contains(response.center) }) else { return nil }
        return ClockPattern(multiple: response.multiple, clockHz: clockHz, centers: range, confirmedFrequency: response.frequency,
                            confirmedCenter: response.center)
    }

    /// Stretches of center frequency that the RSPduo's tuner chip covers with
    /// one setting of its oscillator's divider (Linux msi001 driver).
    static let rspduoRanges: [Range<Double>] = [60e6 ..< 108e6, 108e6 ..< 330e6, 330e6 ..< 960e6, 960e6 ..< 2_000e6]

    /// The RSPduo's data sheet gives its 24 MHz reference. Its tuner first
    /// moves everything below about 50 MHz up by 120 MHz (Linux msi001
    /// driver), and with both tuners running it uses a low intermediate
    /// frequency, so there the oscillator is not at the center.
    public static func rspduo(center: Double, dualTuner: Bool, name: String = "RSPduo") -> CheckedReceiver {
        CheckedReceiver(name: name, clockHz: 24e6, oscillatorAtCenter: !dualTuner && center >= 60e6, mirrorsAtCenter: !dualTuner,
                        oscillatorRanges: rspduoRanges)
    }
}

extension StationController {
    /// Marks the strongest signal near `frequency`, checks it, and opens the
    /// marker list, where the answer shows.
    public func checkSignal(near frequency: Double) {
        let tolerance = viewport.visibleWidth * 0.005
        let shown = peakSearchSpectrum(covering: (frequency - tolerance) ... (frequency + tolerance))
        let peak = PeakSnap.nearest(in: shown.levels, span: shown.span, near: frequency, tolerance: tolerance)
        signalCheck.check(marker: placeSpectrumMarker(frequency: peak ?? frequency).id)
        showingMarkerList = true
    }

    var checkReceiver: CheckedReceiver { checkReceiver(at: displayedSettings?.centerFrequencyHz ?? 0) }

    func checkReceiver(at center: Double) -> CheckedReceiver {
        guard let profile = activeProfile else { return CheckedReceiver(name: "receiver", oscillatorAtCenter: false, mirrorsAtCenter: false) }
        if profile.id == ReceiverProfile.rspduo.id {
            return .rspduo(center: center, dualTuner: displayedSettings?.modeName == SDRplayConfiguration.dualTunerMode)
        }
        // The HackRF moves some bands with a mixer of its own before the
        // tuner; only its last stage is known to be at the center.
        return CheckedReceiver(name: profile.name, oscillatorAtCenter: false, mirrorsAtCenter: profile.id == ReceiverProfile.hackrfOne.id)
    }

    /// What two markers on one line, placed at different receiver centers,
    /// say about where it is made. Nil when they were placed at one
    /// center, or so far apart that the receiver never covered both: then
    /// they are two signals being measured, not one line marked twice.
    public func movement(from first: MeasureMarker, to second: MeasureMarker) -> MarkerMovement? {
        guard let a = first.tuning, let b = second.tuning, a.centerHz != b.centerHz,
              abs(a.centerHz - b.centerHz) < min(a.sampleRateHz, b.sampleRateHz) else { return nil }
        let uncertainty = 1.5 * max(a.resolutionHz, b.resolutionHz)
        let usable = min(usableWidth > 0 ? usableWidth : b.sampleRateHz, b.sampleRateHz)
        let response = TuningResponse.compare(first: (first.frequency, a.centerHz), second: (second.frequency, b.centerHz), uncertainty: uncertainty)
        return MarkerMovement(centerMove: b.centerHz - a.centerHz, lineMove: second.frequency - first.frequency,
                              verdict: response.map { SignalVerdict($0, receiver: checkReceiver, usableWidth: usable, uncertainty: uncertainty) })
    }
}

/// Two marks of one line from different tunings.
public struct MarkerMovement: Equatable, Sendable {
    public var centerMove: Double
    public var lineMove: Double
    /// Nil when the two don't fit one line that moves by any rule.
    public var verdict: SignalVerdict?

    public var summary: String {
        "The center moved " + SignalVerdict.signed(centerMove) + " and the line " + (abs(lineMove) < 1 ? "stayed" : SignalVerdict.signed(lineMove)) + "."
    }
}

/// Where a line is made, in words.
public struct SignalVerdict: Equatable, Sendable {
    public var title: String
    public var explanation: String
    /// What to do about it.
    public var advice: String?
    /// The receiver makes this copy: there is no signal at this frequency.
    public var isFalse: Bool

    public init(_ response: TuningResponse, receiver: CheckedReceiver, usableWidth: Double, uncertainty: Double = 0) {
        let mhz = { (hertz: Double) -> String in String(format: "%.3f MHz", hertz / 1e6) }
        let tolerance = max(200, 3 * uncertainty)
        let clock = receiver.clockHz.flatMap { clock in response.clockMultiple(clock, toleranceHz: tolerance).map { (n: $0, clock: clock) } }
        let clockText = clock.map { "\($0.n) × " + String(format: "%.0f MHz", $0.clock / 1e6) }
        switch response.kind {
        case .real:
            isFalse = false
            title = "Moves like a real signal"
            explanation = "It stayed at \(mhz(response.frequency)) when the receiver moved, so it isn't a mirror image or a false copy. "
                + "It is most likely a station, or interference picked up by the antenna."
            advice = "A few lines made inside a receiver stay put too. To rule that out, unplug the antenna: a real signal goes away."
            if let clockText {
                advice = "But it sits at \(clockText), a multiple of the \(receiver.name)'s own clock, so it may come from the receiver itself. "
                    + "Unplug the antenna: if it stays, it does."
            }
        case .mirror:
            isFalse = true
            title = "A mirror image, not a real signal"
            explanation = "It moved the opposite way from the stations. "
                + (receiver.mirrorsAtCenter ? "The real signal is on the other side of the center, at \(mhz(response.source ?? 0))." : "It is a copy of a signal on the other side of the center.")
        case .fixed:
            isFalse = true
            title = "Made in the receiver, not a signal here"
            let offset = response.frequency - response.center
            explanation = "It stayed \(String(format: "%.1f kHz", abs(offset) / 1e3)) \(offset < 0 ? "below" : "above") the center when the receiver moved, "
                + "so it is made after the tuning stage."
            advice = "Unplug the antenna. If it stays, the receiver makes it by itself. If it goes, strong signals from outside are mixing in the receiver: "
                + "lower the gain (on an SDRplay, a higher LNA state), and it should drop faster than real signals do."
        case .oscillatorMultiple(let n):
            isFalse = true
            title = "A false copy made by the receiver"
            var text = "It moved \(abs(response.multiple + 1)) times as far as the center. The \(Self.ordinal(n)) multiple of the tuning oscillator picks it up"
            if receiver.oscillatorAtCenter, let source = response.source {
                text += " from \(mhz(source))"
                if let clockText { text += ", which is \(clockText), a multiple of the \(receiver.name)'s own clock. So it is most likely made inside" }
                text += "."
                if clock == nil { text += " That may be a strong signal there, or one made inside. Unplug the antenna: if it stays, it is made inside." }
            } else {
                text += "."
            }
            explanation = text
        }
        if advice == nil, isFalse, let move = response.moveToAvoid(halfWidth: usableWidth / 2) {
            advice = "To get rid of it, move the receiver's center \(String(format: "%.0f kHz", (abs(move) / 1e3).rounded(.up))) \(move < 0 ? "down" : "up") or more."
        }
    }

    static func ordinal(_ n: Int) -> String {
        switch (n % 10, n % 100) {
        case (1, let t) where t != 11: return "\(n)st"
        case (2, let t) where t != 12: return "\(n)nd"
        case (3, let t) where t != 13: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    static func signed(_ hertz: Double) -> String { String(format: "%.1f kHz ", abs(hertz) / 1e3) + (hertz < 0 ? "down" : "up") }

    static let combTooWeak = "Fewer than two of the comb's lines stand 10 dB or more out of the noise, which is too few to follow. Try again when it is stronger."

    static func text(_ doubt: TuningResponse.Doubt) -> String {
        switch doubt {
        case .noLine: return "No narrow line stands 10 dB or more out of the noise at the marker. Wide signals such as voice or FM can't be checked this way."
        case .cameAndWent: return "It came and went, or changed level, during the check. Try again while it is steady."
        case .drifts: return "It drifts too much by itself to tell. Try again, or mark it twice by hand with a larger move."
        case .lost: return "It couldn't be found again after the receiver moved. It may have left the view: tune so that it is nearer the middle, and check again."
        case .severalFit: return "Other lines nearby fit just as well. Try again with the receiver tuned a little differently."
        }
    }
}
#endif
