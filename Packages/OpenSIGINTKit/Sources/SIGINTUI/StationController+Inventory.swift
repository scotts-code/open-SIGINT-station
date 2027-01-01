// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTOperations
import SIGINTSources
import SIGINTStation

/// What the Events list shows.
public enum EventListMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case events, carriers
    public var id: String { rawValue }
    public var name: String { self == .events ? "Events" : "Carriers On Now" }
}

/// What was measured about one carrier.
public struct CarrierInfo: Sendable, Equatable {
    public var transmission = UUID()
    public var estimate: ModulationEstimate?
    public var fingerprint: CarrierFingerprint?
    public var user: String?
    public var confidence: UserMatchConfidence?
    /// Other users that also fit ("A or B").
    public var alternatives: [String] = []
    /// Where its data was saved, if it was.
    public var saved: URL?
    public var saveRequested = false
}

/// Saves the data of carriers that match: their raw signal (narrowed to the
/// carrier) and a picture of the waterfall around them.
public struct CarrierSaveRule: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name = "New rule"
    public var enabled = true
    /// Empty matches any.
    public var modulations: Set<ModulationClass> = []
    public var statuses: Set<CarrierStatus> = []
    public var lowerFrequencyHz: Double?
    public var upperFrequencyHz: Double?
    public var maximumBandwidthHz: Double?
    public var saveIQ = true
    public var saveImage = true

    public init() {}

    /// The rule's carriers in the criteria model the alert rules share.
    public var criteria: CarrierCriteria {
        get {
            CarrierCriteria(lowerFrequencyHz: lowerFrequencyHz, upperFrequencyHz: upperFrequencyHz, modulations: modulations,
                            statuses: statuses, maximumBandwidthHz: maximumBandwidthHz)
        }
        set {
            lowerFrequencyHz = newValue.lowerFrequencyHz
            upperFrequencyHz = newValue.upperFrequencyHz
            modulations = newValue.modulations
            statuses = newValue.statuses
            maximumBandwidthHz = newValue.maximumBandwidthHz
        }
    }

    public func matches(_ carrier: TrackedCarrier, modulation: ModulationClass) -> Bool {
        guard enabled else { return false }
        return criteria.matches(frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth, status: carrier.status,
                                modulation: modulation, snrDB: Double(carrier.snrDB))
    }
}

/// A carrier save waiting for its last second of signal to arrive.
struct PendingCarrierSave: Sendable {
    var carrierID: Int
    var channel: Int
    var session: Int
    var samples: Range<Int>
    var sampleRate: Double
    var frequency: ClosedRange<Double>
    var time: ClosedRange<Double>
    var label: String
    var iq: Bool
    var image: Bool
}

extension StationController {
    /// Seconds of signal measured for each carrier's modulation.
    static let measureSeconds = 1.0
    /// Records kept in memory (older ones are read from disk for queries).
    static let recentRecordLimit = 5_000

    // MARK: Lines in

    // Lines go to the tracker through `lineAnalysis` (see
    // StationController+History); `takeAnalysisResults` applies its changes.

    /// Gives the tracker one line outside the display history and applies
    /// what it found before returning (tests feed lines this way).
    func updateCarriers(_ powerDB: [Float], time: Double, centerFrequency: Double?, sampleRate: Double) {
        guard historySettings.inventoryEnabled else { return }
        var usable: Double?
        if let profile = receiver?.profile, sampleRate > 0 {
            usable = min(profile.usableBandwidth(sampleRate: sampleRate) / sampleRate, 0.98)
        }
        let line = LineAnalysis.Line(powerDB: powerDB, number: 0, time: time, sampleIndex: 0, channel: displayedChannel,
                                     centerFrequency: centerFrequency, sampleRate: sampleRate, linesPerSecond: 0,
                                     usableFraction: usable, detect: false, inventory: true,
                                     centerExclusion: receiverCenterZone(at: centerFrequency))
        lineAnalysis.submit(line) {}
        settleLineAnalysis()
    }

    /// Ends every carrier (stream stopped or restarted, inventory off).
    package func endCarriers() {
        let time = displayHistory.newest?.time ?? Date().timeIntervalSinceReferenceDate
        let ended = analysisState { _, tracker in tracker.endAll(time: time) }
        apply(ended, time: time)
        carriers = []
    }

    func apply(_ changes: [CarrierChange], time: Double) {
        guard !changes.isEmpty else { return }
        var records: [CarrierRecord] = []
        for change in changes {
            switch change {
            case .appeared(let carrier):
                var info = CarrierInfo()
                info.saveRequested = false
                carrierInfo[carrier.id] = info
                records.append(record(.on, carrier, info: info, time: carrier.firstSeen))
                measure(carrier)
                monitorCarrier(carrier, measured: false)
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
        addRecords(records)
        carrierMemoryChanged()
    }

    func record(_ kind: CarrierRecord.Kind, _ carrier: TrackedCarrier, info: CarrierInfo, time: Double) -> CarrierRecord {
        CarrierRecord(kind: kind, time: time, transmission: info.transmission, slot: carrier.slotID, user: info.user,
                      frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth, snrDB: Double(carrier.snrDB),
                      status: carrier.status, modulation: info.estimate?.modulation ?? .unknown, order: info.estimate?.order ?? 0,
                      symbolRate: info.estimate?.symbolRate?.value, duration: kind == .off ? carrier.duration : nil,
                      period: carrierSlots[carrier.slotID]?.period, scan: scanning.recordTag)
    }

    func addRecords(_ records: [CarrierRecord]) {
        guard !records.isEmpty else { return }
        carrierLog.append(records)
        recentCarrierRecords += records
        if recentCarrierRecords.count > Self.recentRecordLimit {
            recentCarrierRecords.removeFirst(recentCarrierRecords.count - Self.recentRecordLimit)
        }
    }

    /// Logs a measured sweep (from Track Sweep) so it counts in the queries.
    public func logSweep(frequency: Double, time: Double) {
        addRecords([CarrierRecord(kind: .sweep, time: time, transmission: UUID(), slot: 0, frequency: frequency, bandwidth: 0,
                                  snrDB: 0, status: .new)])
    }

    // MARK: Measuring

    /// Measures a carrier's modulation from the newest second of raw signal,
    /// off the main thread, then matches it to a user of its slot.
    func measure(_ carrier: TrackedCarrier) {
        let channel = displayedChannel
        guard let range = capture.sampleRange(channel: channel), let newest = displayHistory.newest, newest.sampleRate > 0 else {
            return
        }
        let rate = newest.sampleRate
        let count = Int(min(max(carrier.duration, 0.3), Self.measureSeconds) * rate)
        let wanted = max(range.lowerBound, range.upperBound - count) ..< range.upperBound
        let capture = capture
        let columnWidth = rate / Double(analysisState { _, tracker in tracker.columns })
        Task.detached(priority: .utility) {
            guard let slice = capture.slice(channel: channel, range: wanted), slice.count > 0 else { return }
            let center = slice.centerFrequency ?? 0
            let offset = carrier.centerFrequency - center
            let bandwidth = max(carrier.bandwidth * 1.6, 500)
            guard let narrow = Channel(from: slice.samples, sampleRate: slice.sampleRate, offset: offset, bandwidth: bandwidth) else {
                return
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
            await MainActor.run { [weak self] in
                self?.measured(carrier, estimate: estimate, fingerprint: print)
            }
        }
    }

    func measured(_ carrier: TrackedCarrier, estimate: ModulationEstimate, fingerprint: CarrierFingerprint) {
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
        carrierMemoryChanged()
        monitorCarrier(carrier, measured: true)
        if let rule = historySettings.carrierSaveRules.first(where: { $0.matches(carrier, modulation: estimate.modulation) }) {
            requestCarrierSave(carrier, iq: rule.saveIQ, image: rule.saveImage, label: rule.name)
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
        carrierMemoryChanged()
        saveCarrierMemory()
    }

    // MARK: Memory between runs

    /// Seconds between saves of the remembered slots while carriers come and go.
    static let carrierMemorySaveDelay = 10.0

    /// Loads the remembered slots and users of the source that is starting,
    /// after saving those of the one before. A recording starts with an
    /// empty memory and is not saved, so playing one back does not add its
    /// carriers to a receiver's.
    func switchCarrierMemory() {
        switchCarrierMemory(to: receiver?.profile.id)
    }

    /// Loads the memory saved under `key` (nil: an empty one that is not
    /// saved), after saving the current one.
    func switchCarrierMemory(to key: String?) {
        guard key != carrierMemoryKey else { return }
        saveCarrierMemory()
        carrierMemoryKey = key
        slotUsers = [:]
        let settings = historySettings.carrierSettings
        let now = Date().timeIntervalSinceReferenceDate
        let memory = key.flatMap { carrierMemory.load(key: $0) }
        carrierSlots = analysisState { _, tracker in
            tracker.settings = settings
            if let memory {
                tracker.restore(slots: memory.slots, nextSlotID: memory.nextSlotID, time: now)
            } else {
                tracker.restore(slots: [])
            }
            return tracker.slots
        }
        guard let memory else { return }
        slotUsers = memory.usersBySlot(keeping: Set(carrierSlots.keys))
    }

    /// Marks the memory as changed and saves it a little later.
    func carrierMemoryChanged() {
        guard carrierMemoryKey != nil else { return }
        carrierMemoryDirty = true
        guard carrierMemoryTask == nil else { return }
        carrierMemoryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.carrierMemorySaveDelay))
            guard let self else { return }
            self.carrierMemoryTask = nil
            self.saveCarrierMemory()
        }
    }

    /// Writes the remembered slots and users, if they changed.
    func saveCarrierMemory() {
        guard carrierMemoryDirty, let key = carrierMemoryKey else { return }
        carrierMemoryDirty = false
        let (next, slots) = analysisState { _, tracker in (tracker.nextSlotID, tracker.slotsForSaving()) }
        let memory = CarrierMemory(savedAt: Date().timeIntervalSinceReferenceDate, nextSlotID: next, slots: slots, users: slotUsers)
        try? carrierMemory.save(memory, key: key)
    }

    /// Slots remembered for the receiver in use.
    public var rememberedSlotCount: Int { carrierSlots.count }

    /// Forgets every remembered slot and user of the receiver in use (the
    /// carriers on now keep theirs). The carrier log is kept.
    public func forgetCarrierMemory() {
        carrierSlots = analysisState { _, tracker in
            tracker.forgetSlots()
            return tracker.slots
        }
        let kept = Set(carrierSlots.keys)
        slotUsers = slotUsers.filter { kept.contains($0.key) }
        carrierMemoryChanged()
        saveCarrierMemory()
    }

    // MARK: Carrier actions

    /// Listens to a carrier with a demodulator that suits its measured modulation.
    public func listen(to carrier: TrackedCarrier) {
        applyListenSuggestion(suggestListening(to: carrier.frequency, estimate: carrierInfo[carrier.id]?.estimate), at: carrier.centerFrequency)
        listen(at: Self.listeningFrequency(for: carrier.frequency, mode: audio.demod.mode))
    }

    /// The mode and filter for a detected signal, or nil where nothing says.
    func suggestListening(to signal: ClosedRange<Double>, estimate: ModulationEstimate?) -> ListenSuggestion? {
        let center = (signal.lowerBound + signal.upperBound) / 2
        return Self.suggestListening(estimate: estimate, width: signal.upperBound - signal.lowerBound, at: center, usual: usualListening(at: center))
    }

    /// USB data modes are heard best tuned just below the signal.
    nonisolated static func listeningFrequency(for signal: ClosedRange<Double>, mode: DemodMode) -> Double {
        mode == .usb ? signal.lowerBound - 200 : (signal.lowerBound + signal.upperBound) / 2
    }

    /// Selects the last seconds of a carrier (up to 20) as a region, ready
    /// for an inspector window. Returns the inspector's id.
    public func analyze(_ carrier: TrackedCarrier) -> Int? { selectBox(around: carrier).map { openInspector(for: $0) } }

    /// Draws a box around a carrier, over its last 20 seconds at most.
    @discardableResult
    func selectBox(around carrier: TrackedCarrier) -> WaterfallRegion? {
        guard let newest = displayHistory.newestNumber, let newestLine = displayHistory.newest else { return nil }
        let start = max(carrier.firstSeen, newestLine.time - 20)
        let first = displayHistory.number(atOrBefore: start) ?? displayHistory.oldestNumber ?? newest
        let margin = max(carrier.bandwidth, 2_000)
        selectRegion(fromLine: first, toLine: newest, frequencies: carrier.frequency.lowerBound - margin,
                     carrier.frequency.upperBound + margin)
        return selection
    }

    // MARK: Saving data

    /// Saves a carrier's raw signal (narrowed to it) and a waterfall
    /// picture: by hand from the list, or by a rule.
    public func saveCarrierData(_ carrier: TrackedCarrier) {
        requestCarrierSave(carrier, iq: true, image: true, label: "saved")
    }

    func requestCarrierSave(_ carrier: TrackedCarrier, iq: Bool, image: Bool, label: String) {
        guard carrierInfo[carrier.id]?.saveRequested != true, let newest = displayHistory.newest, newest.sampleRate > 0,
              let range = capture.sampleRange(channel: displayedChannel) else { return }
        carrierInfo[carrier.id]?.saveRequested = true
        let rate = newest.sampleRate
        // From a second before it came on (as far as the buffer reaches) to a second after now.
        let start = max(range.lowerBound, range.upperBound - Int((newest.time - carrier.firstSeen + 1) * rate))
        let end = range.upperBound + Int(rate)
        pendingCarrierSaves.append(PendingCarrierSave(carrierID: carrier.id, channel: displayedChannel, session: streamSession,
                                                      samples: start ..< end, sampleRate: rate, frequency: carrier.frequency,
                                                      time: (carrier.firstSeen - 1) ... (newest.time + 1), label: label,
                                                      iq: iq, image: image))
    }

    /// The folder for saved carrier data (inside the recordings folder).
    var carrierDataDirectory: URL { recordingsDirectory.appendingPathComponent("Carriers", isDirectory: true) }

    func runCarrierSaves() {
        guard !pendingCarrierSaves.isEmpty else { return }
        let now = Date().timeIntervalSinceReferenceDate
        carrierSaveTimes.removeAll { now - $0 > 3_600 }
        var waiting: [PendingCarrierSave] = []
        for pending in pendingCarrierSaves {
            guard pending.session == streamSession, let range = capture.sampleRange(channel: pending.channel) else { continue }
            guard range.upperBound >= pending.samples.upperBound else {
                waiting.append(pending)
                continue
            }
            guard carrierSaveTimes.count < HistorySettings.maximumAutoSavesPerHour else { continue }
            carrierSaveTimes.append(now)
            writeCarrierData(pending)
        }
        pendingCarrierSaves = waiting
        enforceCarrierStorageLimit()
    }

    /// Writes the files, then notes them on the carrier. The waterfall
    /// picture comes from the display history here; the raw signal is cut
    /// out of the buffer, filtered and written off the main thread.
    func writeCarrierData(_ pending: PendingCarrierSave) {
        checkSaveFolder()
        let center = (pending.frequency.lowerBound + pending.frequency.upperBound) / 2
        let width = pending.frequency.upperBound - pending.frequency.lowerBound
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: Date(timeIntervalSinceReferenceDate: pending.time.lowerBound + 1))
        let base = carrierDataDirectory.appendingPathComponent(String(format: "carrier_%@_%.3fkHz", stamp, center / 1e3))
        let finished: @MainActor (Error?) -> Void = { [weak self] error in
            guard let self else { return }
            if let block = error as? PrivacyBlock {
                // A picture is still saved; the raw signal is not.
                self.log("Carrier saved without its raw signal. \(block.localizedDescription)")
                guard pending.image else { return }
            } else if let error {
                self.errorMessage = "Could not save carrier data: \(error.localizedDescription)"
                return
            }
            self.carrierInfo[pending.carrierID]?.saved = base
            self.carrierSaveCount += 1
        }
        do {
            try FileManager.default.createDirectory(at: carrierDataDirectory, withIntermediateDirectories: true)
            if pending.image {
                let margin = max(3 * width, 5_000)
                let lines = (displayHistory.oldestNumber.flatMap { oldest in
                    displayHistory.newestNumber.map { newest in
                        (oldest ... newest).compactMap { displayHistory.line(number: $0) }
                    }
                } ?? []).filter { pending.time.contains($0.time) }
                if let picture = WaterfallPicture.render(lines: lines, frequency: (center - margin) ... (center + margin), width: 400,
                                                       colors: waterfall.colors, floorDB: coarseScale.floorDB,
                                                       ceilingDB: coarseScale.ceilingDB) {
                    try WaterfallPicture.png(width: picture.width, height: picture.height, rgb: picture.rgb)
                        .write(to: base.appendingPathExtension("png"))
                }
            }
        } catch {
            finished(error)
            return
        }
        guard pending.iq else {
            finished(nil)
            return
        }
        let capture = self.capture
        let context = regionContext(sampleRate: pending.sampleRate)
        let reference = displayHistory.newest
        let newestTime = reference?.time ?? Date().timeIntervalSinceReferenceDate
        let newestIndex = reference?.sampleIndex
        let length = fileSource?.recording.sampleCount
        Task {
            let error = await Task.detached(priority: .utility) { () -> Error? in
                // Cut with the station's channelizer (half-band stages, then
                // one short filter): several times less work than the
                // single long filter used before.
                let tap = ChannelTap(tuner: pending.channel, centerFrequency: center, bandwidth: max(width * 2, 2_000))
                guard let slice = capture.slice(channel: pending.channel, range: pending.samples), let sliceCenter = slice.centerFrequency,
                      let narrow = tap.process(IQBlock(samples: slice.samples, sampleRate: slice.sampleRate, centerFrequency: sliceCenter,
                                                       startIndex: slice.startIndex, channel: pending.channel)),
                      !narrow.samples.isEmpty else { return nil }
                do {
                    var context = context
                    context.settings.sampleRate = narrow.sampleRate
                    context.settings.centerFrequencyHz = center
                    // The first narrow sample stands for this capture sample
                    // (the filters' delay before it).
                    let anchor = capture.timeAnchor(channel: pending.channel, near: narrow.captureIndex)
                    let start = Self.recordedTime(ofSample: narrow.captureIndex, anchor: anchor, length: length)
                        ?? newestTime - Double((newestIndex ?? narrow.captureIndex) - narrow.captureIndex) / slice.sampleRate
                    let recorder = try IQRecorder(baseURL: base, context: context, channel: pending.channel,
                                                  startDate: Date(timeIntervalSinceReferenceDate: start),
                                                  description: "Carrier at \(FrequencyFormatting.string(hertz: center)) (\(pending.label))")
                    try recorder.append(IQBlock(samples: narrow.samples, sampleRate: narrow.sampleRate, centerFrequency: center,
                                                startIndex: 0, channel: pending.channel))
                    try recorder.finish()
                    return nil
                } catch {
                    return error
                }
            }.value
            finished(error)
        }
    }

    /// Deletes the oldest saved carrier files while the folder is over its
    /// limit. Only files named as the app names them: the folder is the
    /// user's, and may hold other things.
    func enforceCarrierStorageLimit() {
        let limit = Int64(historySettings.carrierStorageLimitMB * 1_048_576)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: carrierDataDirectory, includingPropertiesForKeys: keys)
        else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard url.lastPathComponent.hasPrefix("carrier_"), let values = try? url.resourceValues(forKeys: Set(keys)), let size = values.fileSize else { return nil }
            return (url, Int64(size), values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        while total > limit, !entries.isEmpty {
            let (url, size, _) = entries.removeFirst()
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    // MARK: Queries

    /// Log records between two times: from memory when recent enough,
    /// otherwise from disk.
    public func carrierRecords(from start: Double, to end: Double) -> [CarrierRecord] {
        if let first = recentCarrierRecords.first, first.time <= start {
            return recentCarrierRecords.filter { $0.time >= start && $0.time <= end }
        }
        return carrierLog.load(from: start, to: end)
    }

    /// Counts per window for a query over the last `span` seconds.
    public func carrierCounts(query: CarrierQuery, span: Double, window: Double,
                              now: Double = Date().timeIntervalSinceReferenceDate) -> [CarrierWindowCount] {
        // Look back further than the span so carriers already on at its start count.
        let records = carrierRecords(from: now - span - 3_600, to: now)
        return CarrierStatistics.counts(records: records, query: query, from: now - span, to: now, window: window)
    }

    /// Carriers on now in the list's order.
    public func sortedCarriers(by sort: CarrierSort) -> [TrackedCarrier] {
        switch sort {
        case .frequency: return carriers.sorted { $0.centerFrequency < $1.centerFrequency }
        case .newest: return carriers.sorted { $0.firstSeen > $1.firstSeen }
        case .strongest: return carriers.sorted { $0.snrDB > $1.snrDB }
        case .longest: return carriers.sorted { $0.duration > $1.duration }
        case .widest: return carriers.sorted { $0.bandwidth > $1.bandwidth }
        }
    }
}

/// Orders for the carrier list.
public enum CarrierSort: String, CaseIterable, Identifiable, Sendable, Codable {
    case frequency, newest, strongest, longest, widest
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .frequency: return "Frequency"
        case .newest: return "Newest first"
        case .strongest: return "Strongest"
        case .longest: return "Longest on"
        case .widest: return "Widest"
        }
    }
}
#endif
