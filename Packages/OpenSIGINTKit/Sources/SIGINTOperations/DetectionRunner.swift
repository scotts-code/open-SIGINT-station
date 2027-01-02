// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTStation

/// Finds events and carriers in the waterfall's lines, measures and lists
/// them, keeps the carrier log and the memory of each receiver's carriers,
/// and saves the signal of those asked for. It needs no window: what it
/// wants done, it asks of a `DetectionStation`.
@MainActor
@Observable
public final class DetectionRunner {
    /// The marked events, newest last.
    public internal(set) var events = SpectrumEventList()
    /// Carriers on now, refreshed a few times a second.
    public internal(set) var carriers: [TrackedCarrier] = []
    /// Measurements and users of carriers on now (and of recent ones).
    public package(set) var carrierInfo: [Int: CarrierInfo] = [:]
    /// Transmitters seen per slot.
    public internal(set) var slotUsers: [Int: [CarrierUser]] = [:]
    /// The newest log records (the rest are on disk).
    public internal(set) var recentRecords: [CarrierRecord] = []
    /// The newest automatic save of an event, and how many there were.
    public internal(set) var lastEventSave: URL?
    public internal(set) var eventSaveCount = 0
    public internal(set) var carrierSaveCount = 0
    /// The tracker's slots, copied from the analysis a few times a second.
    @ObservationIgnored public internal(set) var slots: [Int: CarrierSlot] = [:]

    @ObservationIgnored package weak var station: (any DetectionStation)?
    /// Changed through `apply(_:)`.
    @ObservationIgnored package internal(set) var settings = DetectionSettings()
    /// The time. Tests set their own.
    @ObservationIgnored package var now: () -> Date = { Date() }

    /// Detection and the carrier tracker, on a queue of their own.
    @ObservationIgnored let analysis = LineAnalysis()
    @ObservationIgnored let log: CarrierLogStore
    /// Slots and users remembered between runs, per receiver.
    @ObservationIgnored package let memory: CarrierMemoryStore
    /// The receiver profile whose memory is loaded (nil for a recording,
    /// whose carriers are not remembered).
    @ObservationIgnored private var memoryKey: String?
    @ObservationIgnored private var memoryChanged = false
    @ObservationIgnored private var memoryTask: Task<Void, Never>?

    // Saving (DetectionSaving.swift).
    @ObservationIgnored var pendingEventSaves: [PendingEventSave] = []
    @ObservationIgnored var eventSaveTimes: [Double] = []
    @ObservationIgnored var pendingCarrierSaves: [PendingCarrierSave] = []
    @ObservationIgnored var carrierSaveTimes: [Double] = []

    /// Seconds of signal measured for each carrier's modulation.
    static let measureSeconds = 1.0
    /// Records kept in memory (older ones are read from disk for queries).
    static let recentRecordLimit = 5_000
    /// Seconds between saves of the remembered slots while carriers come and go.
    static let memorySaveDelay = 10.0

    package init(log: CarrierLogStore, memory: CarrierMemoryStore) {
        self.log = log
        self.memory = memory
    }

    var nowSeconds: Double { now().timeIntervalSinceReferenceDate }

    /// A copy of the event detector as it is after the lines sent so far.
    package var eventDetector: SpectrumEventDetector { state { detector, _ in detector } }

    // MARK: Lines in

    /// Takes a waterfall line. What it holds is found on a queue of its own
    /// and comes back a little later.
    package func receive(_ line: LineAnalysis.Line) {
        analysis.submit(line) { [weak self] in
            Task { @MainActor [weak self] in self?.takeResults() }
        }
    }

    /// Runs `body` on the detector and tracker after the lines sent so far,
    /// having applied what those lines found, and returns its result.
    @discardableResult
    func state<R>(_ body: (inout SpectrumEventDetector, inout CarrierTracker) -> R) -> R {
        let value = analysis.withState(body)
        takeResults()
        return value
    }

    /// Waits for the analysis of the lines sent so far and applies it.
    package func settle() {
        state { _, _ in }
    }

    /// Applies what the analysis found in lines since the last call: events
    /// and carriers, in line order.
    private func takeResults() {
        for result in analysis.takeResults() {
            if let slots = result.slots { self.slots = slots }
            if result.inventory {
                apply(result.carrierChanges)
                if let now = result.carriers, now != carriers { carriers = now }
            }
            guard result.detect, !result.events.isEmpty else { continue }
            events.apply(result.events)
            if let oldest = station?.oldestLineNumber { events.prune(before: oldest) }
            if settings.saveEvents {
                for event in result.events where settings.saveKinds.contains(event.kind) { scheduleSave(of: event) }
            }
        }
    }

    /// A new run of sample indices: a source started, restarted or was
    /// moved. `memoryKey` names the receiver whose carriers to remember; a
    /// recording has none.
    package func beginSession(memoryKey: String?) {
        endCarriers()
        switchMemory(to: memoryKey)
        closeEvents(at: station?.newestDetectionLine)
        // Last: the lines still being analyzed above can ask for a save too,
        // of samples the new run knows by other numbers.
        pendingEventSaves.removeAll()
        pendingCarrierSaves.removeAll()
    }

    /// The source closed.
    package func endSession() {
        endCarriers()
        pendingCarrierSaves.removeAll()
    }

    /// Ends the open events and starts the detector over: levels step at
    /// `line`, or the lines stop there.
    package func closeEvents(at line: DetectionLine?) {
        let closed = state { detector, _ -> [SpectrumEvent] in
            defer { detector.reset() }
            guard let line else { return [] }
            return detector.closeAll(time: line.time, line: line.number, sampleIndex: line.sampleIndex)
        }
        events.apply(closed)
    }

    /// Takes changed settings. Switching detection off ends the open events;
    /// switching it on starts the detector fresh.
    package func apply(_ new: DetectionSettings) {
        let old = settings
        settings = new
        state { detector, tracker in
            detector.zones = new.zones
            detector.detectImpulses = new.detectImpulses
            detector.detectCarriers = new.detectCarriers
            detector.impulseThresholdDB = new.impulseThresholdDB
            detector.carrierThresholdDB = new.carrierThresholdDB
            detector.carrierSeconds = new.carrierSeconds
            detector.carrierMinimumBandwidthHz = new.carrierMinimumBandwidthHz
            tracker.settings = new.carriers
        }
        if old.enabled != new.enabled { closeEvents(at: station?.newestDetectionLine) }
        if old.inventoryEnabled, !new.inventoryEnabled { endCarriers() }
    }

    // MARK: Carriers

    /// Ends every carrier (stream stopped or restarted, inventory off).
    package func endCarriers() {
        let time = station?.newestDetectionLine?.time ?? nowSeconds
        apply(state { _, tracker in tracker.endAll(time: time) })
        carriers = []
    }

    private func apply(_ changes: [CarrierChange]) {
        guard !changes.isEmpty else { return }
        var records: [CarrierRecord] = []
        for change in changes {
            switch change {
            case .appeared(let carrier):
                let info = CarrierInfo()
                carrierInfo[carrier.id] = info
                records.append(record(.on, carrier, info: info, time: carrier.firstSeen))
                measure(carrier)
                station?.carrierChanged(carrier, measured: false)
            case .ended(let carrier):
                let info = carrierInfo[carrier.id] ?? CarrierInfo()
                records.append(record(.off, carrier, info: info, time: carrier.lastSeen))
                // A save waiting for this carrier now knows its end.
                for i in pendingCarrierSaves.indices where pendingCarrierSaves[i].carrierID == carrier.id {
                    pendingCarrierSaves[i].time = pendingCarrierSaves[i].time.lowerBound ... carrier.lastSeen + 1
                }
            }
        }
        // Keep the info of carriers no longer on for a while (for the log
        // and saving), but not forever.
        let onIDs = Set(carriers.map(\.id))
        if carrierInfo.count > 500 {
            for id in carrierInfo.keys.sorted().prefix(carrierInfo.count - 400) where !onIDs.contains(id) { carrierInfo[id] = nil }
        }
        add(records)
        noteMemoryChange()
    }

    private func record(_ kind: CarrierRecord.Kind, _ carrier: TrackedCarrier, info: CarrierInfo, time: Double) -> CarrierRecord {
        CarrierRecord(kind: kind, time: time, transmission: info.transmission, slot: carrier.slotID, user: info.user,
                      frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth, snrDB: Double(carrier.snrDB),
                      status: carrier.status, modulation: info.estimate?.modulation ?? .unknown, order: info.estimate?.order ?? 0,
                      symbolRate: info.estimate?.symbolRate?.value, duration: kind == .off ? carrier.duration : nil,
                      period: slots[carrier.slotID]?.period, scan: station?.scanRecordTag)
    }

    private func add(_ records: [CarrierRecord]) {
        guard !records.isEmpty else { return }
        log.append(records)
        recentRecords += records
        if recentRecords.count > Self.recentRecordLimit {
            recentRecords.removeFirst(recentRecords.count - Self.recentRecordLimit)
        }
    }

    /// Logs a measured sweep so it counts in the queries.
    package func logSweep(frequency: Double, time: Double) {
        add([CarrierRecord(kind: .sweep, time: time, transmission: UUID(), slot: 0, frequency: frequency, bandwidth: 0,
                           snrDB: 0, status: .new)])
    }

    // MARK: Measuring

    /// Measures a carrier's modulation from the newest second of raw signal,
    /// off the main thread, then matches it to a user of its slot.
    private func measure(_ carrier: TrackedCarrier) {
        guard let station, let newest = station.newestDetectionLine, newest.sampleRate > 0 else { return }
        let channel = station.displayedChannel
        let signal = station.bufferedSignal
        guard let range = signal.sampleRange(channel: channel) else { return }
        let rate = newest.sampleRate
        let count = Int(min(max(carrier.duration, 0.3), Self.measureSeconds) * rate)
        let wanted = max(range.lowerBound, range.upperBound - count) ..< range.upperBound
        let columnWidth = rate / Double(state { _, tracker in tracker.columns })
        Task.detached(priority: .utility) {
            guard let (estimate, fingerprint) = Self.measurement(of: carrier, in: signal, channel: channel, range: wanted,
                                                                 columnWidth: columnWidth) else { return }
            await MainActor.run { [weak self] in
                self?.measured(carrier, estimate: estimate, fingerprint: fingerprint)
            }
        }
    }

    private nonisolated static func measurement(of carrier: TrackedCarrier, in signal: any BufferedSignal, channel: Int, range: Range<Int>,
                                                columnWidth: Double) -> (ModulationEstimate, CarrierFingerprint)? {
        guard let slice = signal.slice(channel: channel, range: range), slice.count > 0 else { return nil }
        let center = slice.centerFrequency ?? 0
        let offset = carrier.centerFrequency - center
        let bandwidth = max(carrier.bandwidth * 1.6, 500)
        guard let narrow = Channel(from: slice.samples, sampleRate: slice.sampleRate, offset: offset, bandwidth: bandwidth) else {
            return nil
        }
        let estimate = ModulationClassifier().classify(samples: narrow.samples, sampleRate: narrow.sampleRate,
                                                       snrDB: Double(carrier.snrDB))
        var frequency: MeasuredValue?
        if let o = estimate.offset {
            frequency = MeasuredValue(center + offset + o.value, uncertainty: o.standardUncertainty, unit: .hertz)
        }
        let print = CarrierFingerprint(modulation: estimate.modulation, order: estimate.order, frequency: frequency,
                                       bandwidth: MeasuredValue(carrier.bandwidth, uncertainty: columnWidth, unit: .hertz),
                                       symbolRate: estimate.symbolRate, shift: estimate.shift, snrDB: Double(carrier.snrDB))
        return (estimate, print)
    }

    package func measured(_ carrier: TrackedCarrier, estimate: ModulationEstimate, fingerprint: CarrierFingerprint) {
        guard var info = carrierInfo[carrier.id] else { return }
        info.estimate = estimate
        info.fingerprint = fingerprint
        var users = slotUsers[carrier.slotID] ?? []
        let match = UserMatcher().assign(fingerprint, time: carrier.firstSeen, to: &users)
        slotUsers[carrier.slotID] = users
        info.user = users.first { $0.id == match.userID }?.name
        info.confidence = match.confidence
        info.alternatives = match.alternatives.compactMap { id in users.first { $0.id == id }?.name }
        carrierInfo[carrier.id] = info
        noteMemoryChange()
        station?.carrierChanged(carrier, measured: true)
        if let rule = settings.carrierSaveRules.first(where: { $0.matches(carrier, modulation: estimate.modulation) }) {
            requestSave(of: carrier, iq: rule.saveIQ, image: rule.saveImage, label: rule.name)
        }
    }

    /// Renames a user of a slot.
    public func renameUser(slot: Int, user: Int, to name: String) {
        guard var users = slotUsers[slot], let i = users.firstIndex(where: { $0.id == user }), !name.isEmpty else { return }
        let old = users[i].name
        users[i].name = name
        slotUsers[slot] = users
        for (id, info) in carrierInfo where info.user == old && carriers.first(where: { $0.id == id })?.slotID == slot {
            carrierInfo[id]?.user = name
        }
        noteMemoryChange()
        saveMemory()
    }

    // MARK: Memory between runs

    /// Loads the slots and users remembered under `key` (nil: an empty
    /// memory that is not saved), after saving the current ones. A recording
    /// has no key, so playing one back does not add its carriers to a
    /// receiver's.
    package func switchMemory(to key: String?) {
        guard key != memoryKey else { return }
        saveMemory()
        memoryKey = key
        slotUsers = [:]
        let carrierSettings = settings.carriers
        let now = nowSeconds
        let remembered = key.flatMap { memory.load(key: $0) }
        slots = state { _, tracker in
            tracker.settings = carrierSettings
            if let remembered {
                tracker.restore(slots: remembered.slots, nextSlotID: remembered.nextSlotID, time: now)
            } else {
                tracker.restore(slots: [])
            }
            return tracker.slots
        }
        guard let remembered else { return }
        slotUsers = remembered.usersBySlot(keeping: Set(slots.keys))
    }

    /// Marks the memory as changed and saves it a little later.
    private func noteMemoryChange() {
        guard memoryKey != nil else { return }
        memoryChanged = true
        guard memoryTask == nil else { return }
        memoryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.memorySaveDelay))
            guard let self else { return }
            self.memoryTask = nil
            self.saveMemory()
        }
    }

    /// Writes the remembered slots and users, if they changed.
    package func saveMemory() {
        guard memoryChanged, let key = memoryKey else { return }
        memoryChanged = false
        let (next, slots) = state { _, tracker in (tracker.nextSlotID, tracker.slotsForSaving()) }
        try? memory.save(CarrierMemory(savedAt: nowSeconds, nextSlotID: next, slots: slots, users: slotUsers), key: key)
    }

    /// Forgets every remembered slot and user of the receiver in use (the
    /// carriers on now keep theirs). The carrier log is kept.
    public func forgetMemory() {
        slots = state { _, tracker in
            tracker.forgetSlots()
            return tracker.slots
        }
        let kept = Set(slots.keys)
        slotUsers = slotUsers.filter { kept.contains($0.key) }
        noteMemoryChange()
        saveMemory()
    }

    // MARK: Queries

    /// Log records between two times: from memory when recent enough,
    /// otherwise from disk.
    public func records(from start: Double, to end: Double) -> [CarrierRecord] {
        if let first = recentRecords.first, first.time <= start {
            return recentRecords.filter { $0.time >= start && $0.time <= end }
        }
        return log.load(from: start, to: end)
    }

    /// Counts per window for a query over the last `span` seconds.
    public func counts(query: CarrierQuery, span: Double, window: Double, now: Double) -> [CarrierWindowCount] {
        // Look back further than the span so carriers already on at its start count.
        let records = records(from: now - span - 3_600, to: now)
        return CarrierStatistics.counts(records: records, query: query, from: now - span, to: now, window: window)
    }
}
#endif
