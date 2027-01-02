// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Needs only Observation, so it builds and is tested on Linux; the views
// are Apple-only (InterferenceViews.swift, SiteNoiseViews.swift).
#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTStation

/// The comb finder's saved choices.
public struct InterferenceSettings: Codable, Equatable, Sendable {
    /// Look for combs while a source runs.
    public var findCombs = true
    /// Mark comb lines on the spectrum.
    public var showMarks = true
    /// List a comb's lines as one item instead of a carrier each.
    public var groupCarriers = true

    public init() {}
}

/// A comb being followed from one measurement to the next.
public struct TrackedComb: Identifiable, Sendable, Equatable {
    /// How far the lines stood above the floor at one moment, dB.
    public struct Height: Sendable, Equatable {
        public var time: Double
        public var dB: Double
    }

    public var id: Int
    public var comb: SpectralComb
    public var causes: [CombCause]
    /// Newest last, ten minutes at most.
    public var heights: [Height]
    /// When its lines were last picked out one by one.
    public var lastFound: Double
    /// Height when "Set Reference" was pressed: changes are shown against it.
    public var referenceDB: Double?
    /// Where it is made, once checked by moving the receiver.
    public var origin: SignalVerdict?

    /// A single pass that missed the lines doesn't count: a source that
    /// wanders can be hard to see for a moment.
    public var heightDB: Double {
        guard let last = heights.last?.dB else { return Double(comb.typicalHeightDB) }
        guard last < InterferenceController.goneBelowDB, heights.count > 1 else { return last }
        return heights[heights.count - 2].dB
    }
    /// Change since the reference, dB; negative is quieter.
    public var changeDB: Double? { referenceDB.map { heightDB - $0 } }
    /// The lines can still be measured (on average) above the floor.
    public var isPresent: Bool { heightDB >= InterferenceController.goneBelowDB }
}

/// Finds local interference: combs of evenly spaced lines in the running
/// source, and the guided site noise survey.
@MainActor
@Observable
public final class InterferenceController {
    public var settings: InterferenceSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    /// Combs in the capture, in the order they were found, so that rows and
    /// marks keep their places.
    public private(set) var combs: [TrackedComb] = []
    /// Carriers now listed that are lines of a comb: carrier id to comb id.
    public private(set) var combOfCarrier: [Int: Int] = [:]
    /// Carriers now listed that the receiver makes itself.
    public private(set) var ownCarriers: Set<Int> = []
    /// Lines on the spectrum now that a saved pattern accounts for.
    public private(set) var madeLines: [MadeLine] = []
    /// The receiver center `madeLines` were found at.
    public private(set) var madeLinesCenter: Double?
    /// The part of the spectrum being searched, nil when idle.
    public private(set) var band: ClosedRange<Double>?
    public internal(set) var survey = SiteNoiseSurveyState()
    /// What each receiver was found to make itself.
    public internal(set) var ownLines: ReceiverOwnLines {
        didSet { if station?.audio.placedNotches.receiverLines == true { station?.updateSound() } }
    }
    /// Noise sources the user has named, by name.
    public private(set) var namedSources: [NamedNoiseSource]

    /// A comb whose lines average less than this above the floor has gone, dB.
    nonisolated static let goneBelowDB = 0.5
    /// A comb less sure than this (log10 of the probability that it is
    /// chance) is listed only when the next pass finds it too.
    nonisolated static let sureLog10Chance = -12.0
    /// Half width of the receiver's center spike, left out of every search.
    nonisolated static let centerHalfWidth = ReceiverCenter.halfWidthHz

    /// True while a menu is open: SwiftUI rebuilds the menu bar when rows and
    /// marks come and go, which closes an open submenu, so combs wait.
    @ObservationIgnored var menuIsOpen: @MainActor () -> Bool = { MenuTracking.shared.isOpen }
    /// Combs whose details are open. They stay listed, so that the popover
    /// doesn't vanish while it is being read.
    @ObservationIgnored private var held: [Int: Int] = [:]
    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private let settingsURL: URL?
    @ObservationIgnored private let namedSourcesURL: URL?
    /// Rows named since they were found: comb id to source id. What they
    /// drift to is still that source.
    @ObservationIgnored private var namedRows: [Int: UUID] = [:]
    @ObservationIgnored private let engine = InterferenceEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var surveyTask: Task<Void, Never>?
    @ObservationIgnored private var nextID = 1
    /// Combs seen once and not sure enough yet to be listed.
    @ObservationIgnored private var candidates: [SpectralComb] = []
    @ObservationIgnored private var tuning: InterferenceEngine.Tuning?
    @ObservationIgnored private var stepping = false
    @ObservationIgnored var tick: Duration = .seconds(5)
    /// Seconds averaged for each half of the survey.
    @ObservationIgnored var surveySeconds = 8.0

    /// - Parameter directory: the session folder in Application Support;
    ///   nil keeps everything in memory (tests).
    public init(directory: URL?) {
        settingsURL = directory?.appendingPathComponent("interference.json")
        namedSourcesURL = directory?.appendingPathComponent("noise-sources.json")
        func load<T: Decodable>(_ type: T.Type, _ url: URL?) -> T? {
            url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        settings = load(InterferenceSettings.self, settingsURL) ?? InterferenceSettings()
        ownLines = ReceiverOwnLines()
        namedSources = load([NamedNoiseSource].self, namedSourcesURL) ?? []
    }

    func attach(_ station: StationController) {
        self.station = station
        updateLoop()
    }

    private func settingsChanged(from old: InterferenceSettings) {
        Self.save(settings, to: settingsURL)
        if old.findCombs != settings.findCombs { station?.log("Comb finder: \(settings.findCombs ? "on" : "off")") }
        updateLoop()
    }

    private nonisolated static func save(_ value: some Encodable, to url: URL?) {
        guard let url, let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Following combs

    private func updateLoop() {
        if !settings.findCombs { clearCombs() }
        // Saved patterns are looked for with the comb finder off, too.
        guard settings.findCombs || !ownLines.patterns.isEmpty || !ownLines.byReceiver.isEmpty else {
            loop?.cancel()
            loop = nil
            return
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let tick = self?.tick else { return }
                try? await Task.sleep(for: tick)
                await self?.step()
            }
        }
    }

    private func clearCombs() {
        if !combs.isEmpty { combs = [] }
        if !combOfCarrier.isEmpty { combOfCarrier = [:] }
        if !ownCarriers.isEmpty { ownCarriers = [] }
        if !madeLines.isEmpty { madeLines = [] }
        if band != nil { band = nil }
        candidates = []
        namedRows = [:]
        tuning = nil
    }

    /// Keeps a comb listed until `release`, also when it is no longer found.
    func hold(_ id: TrackedComb.ID) { held[id, default: 0] += 1 }

    func release(_ id: TrackedComb.ID) {
        guard let count = held[id] else { return }
        held[id] = count > 1 ? count - 1 : nil
    }

    /// One pass: average the newest few seconds, find combs, follow the ones
    /// known, and sort the carriers.
    func step(now: Double = Date().timeIntervalSinceReferenceDate) async {
        guard !stepping, !menuIsOpen() else { return }
        guard settings.findCombs || !patterns.isEmpty || ownLineCount > 0 else {
            if !madeLines.isEmpty { madeLines = [] }
            return
        }
        // A signal check moves the receiver and back again: the combs keep.
        if station?.signalCheck.isRunning == true { return }
        guard let station, station.sourceName != nil else {
            clearCombs()
            return
        }
        stepping = true
        defer { stepping = false }
        let findCombs = settings.findCombs
        var request = request(station)
        request.findCombs = findCombs
        let result = await engine.live(request, following: combs.map(\.comb), carriers: station.carriers)
        guard settings.findCombs == findCombs, !menuIsOpen(), !station.signalCheck.isRunning else { return }  // changed or a menu opened meanwhile
        guard let result else {
            // No samples yet, or a retune cut them short: a stream that has
            // only paused keeps what was found.
            if station.captureCenter != tuning?.center { clearCombs() }
            return
        }
        apply(result, now: now)
    }

    private func request(_ station: StationController) -> InterferenceEngine.Request {
        let profile = station.activeProfile
        return InterferenceEngine.Request(capture: station.capture, channel: station.displayedChannel, usableWidth: station.usableWidth,
                                          receiverPPM: profile?.referenceStandardUncertaintyPPM ?? 1,
                                          own: station.receiver == nil ? nil : profile.map { ($0.id, ownLines) })
    }

    func apply(_ result: InterferenceEngine.LiveResult, now: Double) {
        if tuning != result.tuning {
            clearCombs()
            tuning = result.tuning
        }
        band = settings.findCombs ? result.range : nil
        // A pattern deleted during the pass takes its lines along.
        let made = result.madeLines.filter { line in line.pattern.map { kept in patterns.contains { $0.id == kept.id } } ?? true }
        if made != madeLines { madeLines = made }
        if madeLinesCenter != result.tuning.center { madeLinesCenter = result.tuning.center }
        var next = combs
        for i in next.indices where i < result.heights.count {
            next[i].heights.append(.init(time: now, dB: Double(result.heights[i] ?? 0)))
            next[i].heights.removeAll { now - $0.time > 600 }
        }
        // Which comb the lines at an anchor belong to, for the carriers below.
        var owner: [Double: Int] = [:]
        for item in next { owner[item.comb.anchor] = item.id }
        var unsure: [SpectralComb] = []
        for comb in result.found.combs {
            let causes = CombCauses.suggest(for: comb)
            let tolerance = 5 * result.binWidth
            /// The comb now stands for these rows: one stays, preferably one being read.
            func replace(_ ids: [Int]) {
                guard let id = ids.first(where: { held[$0] != nil }) ?? ids.first, let i = next.firstIndex(where: { $0.id == id }) else { return }
                next[i].comb = comb.led(by: next[i].comb, toleranceHz: 3 * result.binWidth)
                next[i].causes = causes
                next[i].lastFound = now
                // Its lines may have moved since the last pass.
                if let height = result.newHeights[comb.anchor], !next[i].heights.isEmpty {
                    next[i].heights[next[i].heights.count - 1].dB = Double(height)
                }
                next.removeAll { $0.id != id && ids.contains($0.id) }
                for (anchor, old) in owner where ids.contains(old) { owner[anchor] = id }
                owner[comb.anchor] = id
            }
            let parts = next.filter { comb.covers($0.comb, toleranceHz: tolerance) }.map(\.id)
            let sameRate = next.filter { $0.comb.sharesRate(with: comb) }.map(\.id)
            if let i = next.firstIndex(where: { $0.comb.isSameComb(as: comb, toleranceHz: 3 * result.binWidth) }) {
                replace([next[i].id] + sameRate.filter { $0 != next[i].id })
            } else if let i = next.firstIndex(where: { $0.comb.covers(comb, toleranceHz: tolerance) }) {
                // Only some of the lines of one already followed.
                next[i].lastFound = now
                owner[comb.anchor] = next[i].id
            } else if !parts.isEmpty {
                // What was followed was only part of this one.
                replace(parts + sameRate.filter { !parts.contains($0) })
            } else if let id = sameRate.first, let i = next.firstIndex(where: { $0.id == id }) {
                // Another set of lines at a rate already followed. Stay with
                // the first, whose level is on the chart, unless it has gone,
                // or this one is much surer, or stronger: the lines of a
                // source that wanders are elsewhere each time.
                let known = next[i]
                let surer = comb.log10Chance < 2 * known.comb.log10Chance && comb.spacing.value < 1.5 * known.comb.spacing.value
                let level = known.heights.last?.dB ?? 0
                let stronger = comb.spacing.value < 1.5 * known.comb.spacing.value && Double(result.newHeights[comb.anchor] ?? 0) > level + 1
                if stronger || level < Self.goneBelowDB || (surer && known.referenceDB == nil) {
                    replace(sameRate)
                } else {
                    next[i].lastFound = now
                    owner[comb.anchor] = id
                }
            } else if comb.log10Chance > Self.sureLog10Chance,
                      !candidates.contains(where: { $0.covers(comb, toleranceHz: tolerance) || comb.covers($0, toleranceHz: tolerance) }) {
                unsure.append(comb)
            } else {
                owner[comb.anchor] = nextID
                next.append(TrackedComb(id: nextID, comb: comb, causes: causes,
                                        heights: [.init(time: now, dB: Double(result.newHeights[comb.anchor] ?? comb.typicalHeightDB))],
                                        lastFound: now))
                nextID += 1
                let cause = causes[0]
                let known = InterferenceFormat.looksLike(sources(like: comb))
                station?.log("Comb found: \(InterferenceFormat.title(comb)), \(comb.allLines.count) lines. "
                             + (known ?? "\(cause.confidence.name): \(cause.name)"))
            }
        }
        candidates = unsure
        // One no longer found is kept a minute, or for as long as it is being
        // compared with a reference (that it went is then the answer).
        next.removeAll { $0.referenceDB == nil && held[$0.id] == nil && now - $0.lastFound > 60 }
        combs = next
        learnDrift()

        var members: [Int: Int] = [:]
        for (carrier, anchor) in result.members {
            if let id = owner[anchor], next.contains(where: { $0.id == id }) { members[carrier] = id }
        }
        if members != combOfCarrier { combOfCarrier = members }
        if result.ownCarriers != ownCarriers { ownCarriers = result.ownCarriers }
    }

    func setOrigin(_ verdict: SignalVerdict, of id: TrackedComb.ID) {
        guard let i = combs.firstIndex(where: { $0.id == id }) else { return }
        combs[i].origin = verdict
    }

    // MARK: Named sources

    /// The named sources a comb looks like, nearest first.
    public func sources(like comb: SpectralComb) -> [NamedNoiseSource] { NamedNoiseSource.matches(for: comb, among: namedSources) }

    /// Names what makes a comb. A name already in use gains this comb's
    /// spacing; otherwise the source is new.
    public func name(_ id: TrackedComb.ID, _ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let comb = combs.first(where: { $0.id == id })?.comb else { return }
        // The same name far from the spacings known is a second pattern of it.
        if let i = namedSources.firstIndex(where: { Self.sameName($0.name, name) && $0.distance(to: comb) != nil }) {
            namedSources[i].add(comb)
            namedRows[id] = namedSources[i].id
        } else {
            let source = NamedNoiseSource(name: name, comb: comb)
            namedSources.append(source)
            namedRows[id] = source.id
        }
        saveSources()
        station?.log("Noise source named: \(name), \(InterferenceFormat.title(comb))")
    }

    public func rename(_ id: NamedNoiseSource.ID, _ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = namedSources.firstIndex(where: { $0.id == id }), namedSources[i].name != name else { return }
        namedSources[i].name = name
        saveSources()
    }

    public func removeSource(_ id: NamedNoiseSource.ID) {
        namedSources.removeAll { $0.id == id }
        namedRows = namedRows.filter { $0.value != id }
        saveSources()
    }

    /// True while a comb that looks like the source is being received.
    public func isHeard(_ source: NamedNoiseSource) -> Bool {
        combs.contains { $0.isPresent && source.distance(to: $0.comb) != nil }
    }

    private static func sameName(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }

    private func saveSources() {
        namedSources.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        Self.save(namedSources, to: namedSourcesURL)
    }

    /// A row the user named is that source while it is followed, so what its
    /// spacing drifts to is learned.
    private func learnDrift() {
        var next = namedSources
        for (row, source) in namedRows {
            guard let comb = combs.first(where: { $0.id == row })?.comb, let i = next.firstIndex(where: { $0.id == source }),
                  next[i].distance(to: comb) ?? 0 > 0 else { continue }
            next[i].add(comb)
        }
        guard next != namedSources else { return }
        namedSources = next
        Self.save(namedSources, to: namedSourcesURL)
    }

    /// Remembers every comb's height now, to show what turning things off changes.
    public func setReference() {
        for i in combs.indices { combs[i].referenceDB = combs[i].heightDB }
    }

    public func clearReference() {
        for i in combs.indices { combs[i].referenceDB = nil }
    }

    /// The combs the carrier lists show, one item each: all of them, also
    /// those whose lines are too weak to be listed as carriers.
    public var groupedCombs: [TrackedComb] { settings.groupCarriers ? combs : [] }

    /// Carriers to list one by one: all but the lines of a comb.
    public func ungrouped(_ carriers: [TrackedCarrier]) -> [TrackedCarrier] {
        guard settings.groupCarriers, !combOfCarrier.isEmpty else { return carriers }
        return carriers.filter { combOfCarrier[$0.id] == nil }
    }

    // MARK: Site noise survey

    /// Why a survey can't be started, nil when it can.
    public var surveyObstacle: SiteNoiseSurveyState.Obstacle? {
        guard let station, station.receiver != nil, let settings = station.displayedSettings else { return .noReceiver }
        return settings.gain.isFixed ? nil : .automaticGain
    }

    /// Turns the receiver's AGC off, at the middle of its gain range.
    public func fixGain() {
        guard let station, let gain = station.activeProfile?.gainControl.manualGainRangeDB.map({ ($0.minimum + $0.maximum) / 2 }) else { return }
        station.updateSettings(forChannel: station.displayedChannel) { $0.gain = .fixed(dB: gain.rounded()) }
    }

    /// Step 1: measures with the antenna connected. Done again later, it is
    /// compared with the unplugged measurement already there.
    public func measureConnected() { measure(.connected) }
    /// Step 2: measures with the antenna unplugged, then compares.
    public func measureUnplugged() { measure(.unplugged) }

    /// Forgets the survey and goes back to its start.
    public func restartSurvey() {
        surveyTask?.cancel()
        surveyTask = nil
        survey = SiteNoiseSurveyState()
    }

    private func measure(_ half: SiteNoiseSurveyState.Half) {
        guard surveyTask == nil, surveyObstacle == nil, let station, let conditions = conditions(station) else { return }
        if half == .unplugged, survey.connected == nil { return }
        survey.problem = nil
        survey.measuring = half
        survey.progress = 0
        let request = request(station)
        let seconds = surveySeconds
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                if self?.survey.measuring == half { self?.survey.progress = fraction }
            }
        }
        surveyTask = Task { [engine] in
            let result = await engine.survey(request, seconds: seconds, conditions: conditions, progress: report)
            guard !Task.isCancelled else { return }
            surveyTask = nil
            survey.measuring = nil
            finish(half, result)
        }
    }

    /// Waits for a measurement under way.
    func finishMeasuring() async { await surveyTask?.value }

    func finish(_ half: SiteNoiseSurveyState.Half, _ result: Result<SiteNoiseMeasurement, InterferenceEngine.Failure>) {
        guard let station else { return }
        switch result {
        case .failure(let failure):
            survey.problem = failure.text
        case .success(let measurement):
            guard conditions(station) == measurement.conditions else {
                survey.problem = "The tuning, gain or input changed while measuring, so this measurement was not used. Measure again."
                return
            }
            // The new one is always kept. The other half stands only if it
            // was measured at the same settings.
            switch half {
            case .connected: survey.connected = measurement
            case .unplugged: survey.unplugged = measurement
            }
            survey.outdated = nil
            survey.report = nil
            guard let connected = survey.connected, let unplugged = survey.unplugged else { return }
            guard let report = try? SiteNoiseReport(connected: connected, unplugged: unplugged) else {
                survey.outdated = half == .connected ? .unplugged : .connected
                survey.problem = half == .connected
                    ? "The unplugged measurement was made at different settings. Unplug the antenna and press Redo Unplugged."
                    : "The measurement with the antenna was made at different settings. Connect the antenna and press Redo with Antenna."
                return
            }
            survey.report = report
            survey.finished = Date()
            // An antenna left connected would teach the receiver's list the
            // lines of real signals.
            if !report.nothingChanged { learnOwnLines(report, unplugged) }
            station.log("Site noise survey: " + SiteNoiseText.headline(report))
        }
    }

    /// Everything that must be equal in both halves, to compare and to show.
    func conditions(_ station: StationController) -> String? {
        guard let settings = station.displayedSettings else { return nil }
        var text = StationController.describe([settings])
        // Never set is the same as 0.
        if station.activeProfile?.id == ReceiverProfile.rspduo.id, settings.driverOptions?[StationController.lnaStateOption] == nil {
            text += ", LNA 0"
        }
        let channel = station.displayedChannel
        for filter in station.switchableFilters(forChannel: channel) where station.isFilterOn(filter, channel: channel) {
            text += ", \(filter.name) on"
        }
        return text
    }

    private func learnOwnLines(_ report: SiteNoiseReport, _ measurement: SiteNoiseMeasurement) {
        guard let receiver = station?.activeProfile?.id else { return }
        ownLines.learn(report.receiverLines + report.receiverCombs.flatMap(\.allLines), receiver: receiver, tunedTo: measurement.centerFrequency,
                       sampleRate: measurement.sampleRate)
        keepOwnLines(receiver)
    }

    /// Takes over what the file of the receiver now in use holds.
    func load(_ file: ReceiverFile?) {
        guard let file else { return }
        let found = ReceiverOwnLines(receiver: file.profileID, lines: file.ownLines, patterns: file.patterns)
        guard found != ownLines else { return }
        ownLines = found
        ownCarriers = []
        madeLines = []
        updateLoop()
    }

    private func keepOwnLines(_ receiver: String) {
        // For a recording of another model there is no file to keep them in.
        guard station?.receivers.open?.profileID == receiver else { return }
        station?.receivers.updateOpen {
            $0.ownLines = ownLines.byReceiver[receiver] ?? []
            $0.patterns = ownLines.patterns[receiver] ?? []
        }
    }

    /// The rules saved for the receiver in use.
    public var patterns: [ClockPattern] { station?.receiver == nil ? [] : station?.activeProfile.flatMap { ownLines.patterns[$0.id] } ?? [] }

    func save(_ pattern: ClockPattern) {
        guard let receiver = station?.activeProfile?.id else { return }
        ownLines.add(pattern, receiver: receiver)
        keepOwnLines(receiver)
        updateLoop()
        station?.log("Saved a pattern of the receiver's own lines: \(InterferenceFormat.pattern(pattern))")
    }

    public func delete(_ pattern: ClockPattern) {
        guard let receiver = station?.activeProfile?.id else { return }
        ownLines.remove(pattern: pattern.id, receiver: receiver)
        madeLines.removeAll { $0.pattern?.id == pattern.id }
        keepOwnLines(receiver)
        updateLoop()
    }

    /// Lines known for the receiver in use, at every tuning learned.
    public var ownLineCount: Int { station?.activeProfile.flatMap { ownLines.byReceiver[$0.id]?.count } ?? 0 }

    public func forgetOwnLines() {
        guard let receiver = station?.activeProfile?.id else { return }
        ownLines.forget(receiver: receiver)
        ownCarriers = []
        madeLines.removeAll { $0.pattern == nil }
        keepOwnLines(receiver)
    }

    /// Keeps what a birdie hunt found.
    func save(_ result: BirdieHunt.Result) {
        guard let receiver = station?.activeProfile?.id else { return }
        for pattern in result.patterns { ownLines.add(pattern, receiver: receiver) }
        // One seen from two tunings is known to stay put.
        for seen in result.steadyByTuning { ownLines.learn(seen.lines, receiver: receiver, tunedTo: seen.center, sampleRate: result.sampleRate) }
        keepOwnLines(receiver)
        updateLoop()
        station?.log("Saved from the birdie hunt: \(result.patterns.count) patterns, \(result.steady.count) steady lines")
    }
}

/// A line on the spectrum known to be the receiver's own.
public struct MadeLine: Sendable, Equatable, Identifiable {
    public var frequency: Double
    /// The multiple of the clock behind it, for a line of a pattern.
    public var clockMultiple = 0
    /// Nil for one that keeps its frequency, found by a birdie hunt.
    public var pattern: ClockPattern?
    public var id: String { pattern.map { "\($0.id) \(clockMultiple)" } ?? String(format: "%.0f", (frequency / 1_000).rounded()) }
}

/// Where a guided site noise survey has got to.
public struct SiteNoiseSurveyState: Sendable {
    public enum Half: Sendable, Equatable { case connected, unplugged }
    public enum Obstacle: Sendable, Equatable { case noReceiver, automaticGain }

    public var connected: SiteNoiseMeasurement?
    public var unplugged: SiteNoiseMeasurement?
    public var report: SiteNoiseReport?
    public var finished: Date?
    /// The half measured at other settings than the newer one: it has to be
    /// done again before there can be a report.
    public var outdated: Half?
    public var measuring: Half?
    public var progress = 0.0
    /// What went wrong with the last measurement.
    public var problem: String?

    public init() {}

    /// Measured, and at the same settings as the other half.
    public func isDone(_ half: Half) -> Bool {
        (half == .connected ? connected : unplugged) != nil && outdated != half
    }
}

/// Averages and searches off the main actor.
actor InterferenceEngine {
    struct Tuning: Sendable, Equatable {
        var center: Double
        var sampleRate: Double
        var channel: Int
    }

    struct Request: Sendable {
        var capture: SourceEngine
        var channel: Int
        var usableWidth: Double
        var receiverPPM: Double
        /// The receiver's profile id and what is known of its own lines.
        var own: (receiver: String, lines: ReceiverOwnLines)?
        var findCombs = true
    }

    struct LiveResult: Sendable {
        var tuning: Tuning
        var range: ClosedRange<Double>
        var binWidth: Double
        var found: CombFinder.Result
        /// Heights of the combs already followed, in their order.
        var heights: [Float?] = []
        /// Heights of the combs found, by anchor.
        var newHeights: [Double: Float] = [:]
        /// Carrier id to the anchor of the comb it is a line of.
        var members: [Int: Double] = [:]
        var ownCarriers: Set<Int> = []
        /// Lines seen where a saved pattern puts one.
        var madeLines: [MadeLine] = []
    }

    enum Failure: Error, Sendable, Equatable {
        case noSamples, retuned, tooNarrow
        var text: String {
            switch self {
            case .noSamples: return "No samples arrived. Check that the receiver is running, then measure again."
            case .retuned: return "The receiver was retuned while measuring. Measure again."
            case .tooNarrow: return "The capture is too narrow to survey. Choose a higher sample rate."
            }
        }
    }

    /// Frames averaged for a live pass, spread over the newest few seconds.
    static let liveFrames = 64
    static let liveSeconds = 4.0

    private func averager(_ request: Request) -> (SpectrumAverager, Tuning)? {
        guard let now = request.capture.tuning(channel: request.channel),
              let averager = SpectrumAverager(sampleRate: now.sampleRate, centerFrequency: now.centerFrequency) else { return nil }
        return (averager, Tuning(center: now.centerFrequency, sampleRate: now.sampleRate, channel: request.channel))
    }

    private func range(_ request: Request, _ tuning: Tuning) -> ClosedRange<Double> {
        let half = min(max(request.usableWidth, 0) / 2, 0.49 * tuning.sampleRate)
        return (tuning.center - half) ... (tuning.center + half)
    }

    private func centerZone(_ tuning: Tuning) -> ClosedRange<Double> {
        let half = InterferenceController.centerHalfWidth
        return (tuning.center - half) ... (tuning.center + half)
    }

    func live(_ request: Request, following: [SpectralComb], carriers: [TrackedCarrier]) -> LiveResult? {
        guard let (averager, tuning) = averager(request), let held = request.capture.sampleRange(channel: request.channel) else { return nil }
        let size = averager.size
        let first = max(held.lowerBound, held.upperBound - Int(Self.liveSeconds * tuning.sampleRate))
        let frames = min(Self.liveFrames, (held.upperBound - first) / size)
        // Too few frames leave the noise too ragged to pick lines from.
        guard frames >= 8 else { return nil }
        let step = Double(held.upperBound - first - size) / Double(max(frames - 1, 1))
        let range = range(request, tuning)
        // For sources whose lines wander while they are averaged.
        var straightener = request.findCombs ? SpectrumStraightener(range: range) : nil
        let moment = straightener == nil ? nil : SpectrumAverager(sampleRate: tuning.sampleRate, centerFrequency: tuning.center, size: size / 4)
        for i in 0 ..< frames {
            let start = first + Int(Double(i) * step)
            guard let slice = request.capture.slice(channel: request.channel, range: start ..< start + size), !slice.retuned,
                  slice.centerFrequency == tuning.center, slice.sampleRate == tuning.sampleRate, slice.missingSamples == 0 else { continue }
            averager.add(slice.samples)
            if let moment {
                moment.add(Array(slice.samples.prefix(2 * moment.size)))
                if let spectrum = moment.take() { straightener?.add(spectrum) }
            }
        }
        guard let spectrum = averager.take(), spectrum.averages >= 8 else { return nil }
        let straightened = straightener?.straightened()

        let made = madeLines(request, tuning, spectrum, range)
        let learned = request.own.map { $0.lines.expected(receiver: $0.receiver, tunedTo: tuning.center, sampleRate: tuning.sampleRate) } ?? []
        let own = learned + made.map(\.frequency)
        guard request.findCombs else {
            var result = LiveResult(tuning: tuning, range: range, binWidth: spectrum.binWidth, found: CombFinder.Result())
            result.madeLines = made
            for carrier in carriers where CarrierGrouping.isMade(of: own, carrier: carrier.frequency, spectrum: spectrum) {
                result.ownCarriers.insert(carrier.id)
            }
            return result
        }
        let ownZones = own.map { ($0 - 3 * spectrum.binWidth) ... ($0 + 3 * spectrum.binWidth) }
        let excluded = [centerZone(tuning)] + ownZones
        var finderSettings = CombFinderSettings()
        finderSettings.receiverPPM = request.receiverPPM
        let finder = CombFinder(settings: finderSettings)
        let found = finder.find(in: spectrum, range: range, excluded: excluded, straightened: straightened)
        var result = LiveResult(tuning: tuning, range: range, binWidth: spectrum.binWidth, found: found)
        result.madeLines = made
        /// The better of the two averages: a wandering comb only stands out in one.
        func height(_ comb: SpectralComb) -> Float? {
            let plain = finder.height(of: comb, in: spectrum, range: range, excluded: excluded)
            guard let straightened, let other = finder.height(of: comb, in: straightened, range: range, excluded: excluded) else { return plain }
            return max(plain ?? other, other)
        }
        result.heights = following.map(height)
        for comb in found.combs { result.newHeights[comb.anchor] = height(comb) }
        for carrier in carriers {
            // A comb this pass missed still owns its carriers.
            if let comb = (found.combs + following).first(where: { CarrierGrouping.isLine(of: $0, carrier: carrier.frequency, spectrum: spectrum) }) {
                result.members[carrier.id] = comb.anchor
            } else if CarrierGrouping.isMade(of: own, carrier: carrier.frequency, spectrum: spectrum) {
                result.ownCarriers.insert(carrier.id)
            }
        }
        return result
    }

    /// The lines really there, 10 dB or more above the floor, at the places
    /// the saved patterns give.
    private func madeLines(_ request: Request, _ tuning: Tuning, _ spectrum: AveragedSpectrum, _ range: ClosedRange<Double>) -> [MadeLine] {
        guard let own = request.own else { return [] }
        let patterns = own.lines.patterns[own.receiver] ?? []
        let half = (range.upperBound - range.lowerBound) / 2
        var places = patterns.flatMap { pattern in
            pattern.lines(center: tuning.center, halfWidth: half).map { MadeLine(frequency: $0.frequency, clockMultiple: $0.clockMultiple, pattern: pattern) }
        }
        places += own.lines.steady(receiver: own.receiver, in: range).map { MadeLine(frequency: $0) }
        guard !places.isEmpty else { return [] }
        let seen = TuningObservation(spectrum: spectrum, center: tuning.center, time: 0, range: range, hidden: [centerZone(tuning)])
        let tolerance = max(200, 4 * spectrum.binWidth)
        return places.compactMap { place in
            let near = seen.lines.filter { $0.heightDB >= 10 && abs($0.frequency - place.frequency) <= tolerance }
            guard let line = near.min(by: { abs($0.frequency - place.frequency) < abs($1.frequency - place.frequency) }) else { return nil }
            var found = place
            found.frequency = line.frequency
            return found
        }
    }

    func survey(_ request: Request, seconds: Double, conditions: String,
                progress: @Sendable (Double) -> Void) async -> Result<SiteNoiseMeasurement, Failure> {
        guard let (averager, tuning) = averager(request), let held = request.capture.sampleRange(channel: request.channel) else {
            return .failure(.noSamples)
        }
        // Only samples from after the button was pressed count.
        let begin = held.upperBound
        let end = begin + max(Int(seconds * tuning.sampleRate), 16 * averager.size)
        let follower = RingFollower(engine: request.capture, tuner: request.channel, maximumLag: .infinity, from: begin)
        var position = begin
        var waited = 0.0
        while position + averager.size <= end {
            guard !Task.isCancelled else { return .failure(.noSamples) }
            guard let now = request.capture.tuning(channel: request.channel), now.range.upperBound >= position,
                  now.centerFrequency == tuning.center, now.sampleRate == tuning.sampleRate else { return .failure(.retuned) }
            guard let piece = follower.piece(of: averager.size) else {
                guard waited < 5 else { return .failure(.noSamples) }
                try? await Task.sleep(for: .milliseconds(50))
                waited += 0.05
                continue
            }
            waited = 0
            // Retuned there and back, or the stream started over.
            guard piece.centerFrequency == tuning.center, piece.sampleRate == tuning.sampleRate, piece.startIndex >= position else {
                return .failure(.retuned)
            }
            position = piece.startIndex + averager.size
            // Later than asked for, after a gap.
            guard position <= end else { break }
            averager.add(piece.samples)
            progress(min(Double(position - begin) / Double(end - begin), 1))
        }
        guard let spectrum = averager.take(), spectrum.averages >= 8 else { return .failure(.noSamples) }
        let range = range(request, tuning)
        guard (range.upperBound - range.lowerBound) / spectrum.binWidth >= 1_200 else { return .failure(.tooNarrow) }
        var settings = CombFinderSettings()
        settings.receiverPPM = request.receiverPPM
        return .success(SiteNoiseMeasurement(spectrum: spectrum, range: range, centerFrequency: tuning.center, sampleRate: tuning.sampleRate,
                                             conditions: conditions, excluded: [centerZone(tuning)], finder: CombFinder(settings: settings)))
    }
}

/// Decides whether a listed carrier is only a comb's line.
///
/// The carrier list works in columns of a kilohertz or more, so with lines
/// a few kilohertz apart almost any signal has one inside it. A carrier is
/// taken for a line only when it is narrow and most of its power is within a
/// few bins of the line.
enum CarrierGrouping {
    static let powerShare = 0.6

    static func isLine(of comb: SpectralComb, carrier: ClosedRange<Double>, spectrum: AveragedSpectrum) -> Bool {
        let inside = comb.allLines.map(\.frequency).filter { carrier.contains($0) }
        return isMade(of: inside, carrier: carrier, spectrum: spectrum)
    }

    /// True when most of the power above the floor in `carrier` sits on `lines`.
    static func isMade(of lines: [Double], carrier: ClosedRange<Double>, spectrum: AveragedSpectrum) -> Bool {
        let count = spectrum.levelsDB.count
        let inside = lines.filter { carrier.contains($0) }
        let low = Int(max(spectrum.bin(of: carrier.lowerBound).rounded(.down), 0))
        let high = Int(min(spectrum.bin(of: carrier.upperBound).rounded(.up), Double(count - 1)))
        guard !inside.isEmpty, low < high, high - low < 8_192 else { return false }
        // The floor beside the carrier.
        let around = spectrum.levelsDB[max(low - 64, 0) ... min(high + 64, count - 1)].sorted()
        let floor = pow(10, Double(around[around.count / 4]) / 10)
        var total = 0.0, onLines = 0.0
        for bin in low ... high {
            let power = max(pow(10, Double(spectrum.levelsDB[bin]) / 10) - 1.2 * floor, 0)
            total += power
            let frequency = spectrum.frequency(ofBin: Double(bin))
            if inside.contains(where: { abs($0 - frequency) <= 4 * spectrum.binWidth }) { onLines += power }
        }
        return total > 0 && onLines / total >= powerShare
    }
}

/// Text for combs, shared by the views and the system log.
public enum InterferenceFormat {
    /// "7 × tuning against the 24 MHz clock, between 108 and 330 MHz"
    public static func pattern(_ pattern: ClockPattern) -> String {
        "\(abs(pattern.multiple)) × tuning against the " + String(format: "%.0f MHz", pattern.clockHz / 1e6) + " clock, between " + range(pattern)
    }

    public static func range(_ pattern: ClockPattern) -> String {
        String(format: "%.0f and %.0f MHz", pattern.lowestCenter / 1e6, pattern.highestCenter / 1e6)
    }

    /// "8.000 kHz comb" to as many digits as the measurement supports.
    public static func title(_ comb: SpectralComb) -> String { spacing(comb) + " comb" }

    /// "Looks like “LED light”", nil when a comb looks like nothing named.
    public static func looksLike(_ sources: [NamedNoiseSource]) -> String? {
        guard !sources.isEmpty else { return nil }
        // One source can have several patterns under one name.
        var names: [String] = []
        for source in sources where !names.contains(source.name) { names.append(source.name) }
        return "Looks like " + names.prefix(3).map { "“\($0)”" }.joined(separator: " or ")
    }

    /// "16.00 kHz", or "253.1 to 254.0 kHz" for one that drifted.
    public static func spacing(_ source: NamedNoiseSource) -> String {
        let low = String(format: "%.2f", source.lowestSpacing / 1_000), high = String(format: "%.2f", source.highestSpacing / 1_000)
        return low == high ? "\(low) kHz" : "\(low) to \(high) kHz"
    }

    public static func spacing(_ comb: SpectralComb) -> String {
        let kHz = comb.spacing.value / 1_000
        let error = max(comb.spacing.standardUncertainty * 2, 0.5) / 1_000
        let decimals = min(max(Int((-log10(error)).rounded(.down)), 0), 3)
        return String(format: "%.\(decimals)f kHz", kHz)
    }

    public static func range(_ comb: SpectralComb) -> String {
        String(format: "%.3f to %.3f MHz", comb.fullRange.lowerBound / 1e6, comb.fullRange.upperBound / 1e6)
    }

    /// "66 of 197 lines", over every set.
    public static func count(_ comb: SpectralComb) -> String {
        "\(comb.allLines.count) of \(comb.sets.reduce(0) { $0 + $1.expectedLines }) lines"
    }

    /// Says why a comb has several sets of lines, nil when it has one.
    public static func sets(_ comb: SpectralComb) -> String? {
        guard !comb.companions.isEmpty else { return nil }
        return "\(comb.sets.count) sets of lines. Their spacings are equal or in a simple ratio such as 1:2 or 2:3, so they probably come from one source."
    }

    public static func alignment(_ comb: SpectralComb) -> String {
        switch comb.alignment {
        case .harmonics: return "The lines are exact multiples of the spacing: harmonics of one oscillator."
        case .shifted: return "The lines are not multiples of the spacing: something at that rate modulates another clock or carrier."
        case .unknown: return "Can't tell whether the lines are exact multiples of the spacing at this frequency."
        }
    }

    public static func change(_ dB: Double) -> String { String(format: "%+.1f dB", dB) }
}

/// The survey's result in words.
public enum SiteNoiseText {
    public static func headline(_ report: SiteNoiseReport) -> String {
        if report.nothingChanged { return "Unplugging the antenna changed nothing." }
        switch report.floorVerdict {
        case .externalNoise: return "Your noise comes in through the antenna."
        case .mixed: return "Antenna noise and receiver noise are about equally strong."
        case .receiverLimited: return "The receiver's own noise is the limit here."
        }
    }

    public static func advice(_ report: SiteNoiseReport) -> String {
        if report.nothingChanged {
            return "Check that the antenna was connected for the first measurement and unplugged for the second. If it was, the antenna or its cable may be broken."
        }
        let rise = String(format: "%.0f dB", max(report.floorRiseDB, 0))
        switch report.floorVerdict {
        case .externalNoise:
            return "With the antenna connected the background rises \(rise). More gain won't help, because it raises noise and signals together. Moving the antenna away from the source will."
        case .mixed:
            return "With the antenna connected the background rises \(rise). A little more gain may help; so may a quieter spot for the antenna."
        case .receiverLimited:
            return "With the antenna connected the background rises less than 1 dB. More gain (or a lower LNA state) or a better antenna should bring up weak signals."
        }
    }

    /// The whole result as plain text, with no serial number or location.
    /// "Site noise survey 7.150 MHz 2026-12-27 2201.txt", in local time.
    public static func reportName(center: Double, date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return String(format: "Site noise survey %.3f MHz ", center / 1e6) + formatter.string(from: date) + ".txt"
    }

    public static func summary(_ report: SiteNoiseReport, measurement: SiteNoiseMeasurement) -> String {
        var lines = ["Site noise survey, \(measurement.conditions)", headline(report), advice(report), ""]
        func add(_ title: String, _ items: [String]) {
            lines.append("\(title): " + (items.isEmpty ? "none" : ""))
            lines += items.map { "  " + $0 }
        }
        func comb(_ c: SpectralComb) -> String {
            "\(InterferenceFormat.title(c)), \(InterferenceFormat.range(c)), \(CombCauses.suggest(for: c)[0].name.lowercased())?"
        }
        func line(_ l: SpectralLine) -> String { String(format: "%.4f MHz, %.0f dB above the floor", l.frequency / 1e6, l.heightDB) }
        add("Local interference", report.localCombs.map(comb))
        add("Broadcast channels", report.stationCombs.map(comb))
        add("Single lines arriving by the antenna", report.antennaLines.map(line))
        add("Wide signals or raised noise", report.wideSignals.map {
            String(format: "%.3f MHz, %.0f kHz wide, %.0f dB above the floor", $0.center / 1e6, $0.width / 1e3, $0.heightDB)
        })
        add("The receiver's own", report.receiverCombs.map(comb) + report.receiverLines.map(line))
        return lines.joined(separator: "\n") + "\n"
    }
}
#endif
