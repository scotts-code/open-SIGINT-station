// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTProfiles
import SIGINTSources
import SIGINTStation

/// What a box's signal was received with, noted when the box was drawn: by
/// the time a tool runs, the settings may have changed or the receiver or
/// recording may have been closed.
struct SignalReception: Sendable {
    var profile: ReceiverProfile?
    var settings: ReceiverSettings?
    var antenna: AntennaProfile?
    /// The recording that was playing, if one was.
    var recording: SigMFRecording?
    /// What goes into the metadata when the box is saved.
    var context: RecordingContext
    /// Which opened source it was (`StationController.sourceNumber`).
    var source: Int
}

/// The raw signal of a box, copied out of the IQ buffer when the box is
/// drawn, so every tool can use it after the buffer has moved on. The copy is
/// a temporary file on the Mac's internal drive, or in memory where the
/// signal may not be written to disk.
struct HeldSignal: Sendable {
    /// The box it was copied for (another with the same lines can share it).
    var region: WaterfallRegion
    var ring: SampleRing
    var reception: SignalReception
    /// The box was longer than the memory left for boxes, so only its newest
    /// part was copied.
    var shortened: Bool

    var bytes: Int { ring.bytes }

    /// Whether this is the signal of `other`: the same tuner, and the same
    /// lines or some of them. Line numbers are never reused, but a box
    /// across a restart holds only the part after it, so there only the very
    /// same lines will do.
    func belongs(to other: WaterfallRegion) -> Bool {
        guard other.channel == region.channel else { return false }
        if other.lines == region.lines { return true }
        return !region.restarted && !other.restarted
            && region.lines.contains(other.lines.lowerBound) && region.lines.contains(other.lines.upperBound)
    }
}

/// A box on the waterfall, by number, with its raw signal. Several can be
/// there at once; one of them is the active one, which the commands use.
public struct WaterfallSelection: Identifiable, Sendable {
    /// Its number, as shown on the waterfall and in window titles.
    public let id: Int
    public internal(set) var region: WaterfallRegion
    /// Off the waterfall, with its signal kept: Analysis > Selections shows
    /// it again.
    public internal(set) var isHidden = false
    var held: HeldSignal?

    public var name: String { Self.name(id) }

    static func name(_ id: Int) -> String { "Selection \(id)" }

    /// "Selection 2: 850 kHz around 99.644 MHz, 1.8 s".
    public var summary: String {
        String(format: "%@: %@ around %@, %@", name, FrequencyFormatting.string(hertz: region.bandwidth),
               FrequencyFormatting.string(hertz: (region.frequency.lowerBound + region.frequency.upperBound) / 2, decimals: 3),
               region.durationText)
    }

    /// Space its raw signal takes, on disk or in memory.
    public var heldBytes: Int { held?.bytes ?? 0 }
}

/// A box's raw signal, ready for a tool, with when it was received.
struct BoxSignal: Sendable {
    var slice: RollingIQBuffer.Slice
    /// When the slice's first sample was received (seconds since 2001-01-01):
    /// for a played-back recording that says when it was made, its own time.
    var startTime: Double
    var anchor: TimeAnchor?
    /// Set when the signal came from the box's own copy or was kept for the
    /// paused view.
    var reception: SignalReception?
    /// The band the recording it came from really holds, if that is a saved region.
    var savedBand: ClosedRange<Double>?
}

extension StationController {
    // MARK: The boxes

    /// The active box: the one the commands and the tool bar use.
    public var activeSelection: WaterfallSelection? {
        activeSelectionID.flatMap { selection(id: $0) }
    }

    /// The active box's lines and frequencies.
    public var selection: WaterfallRegion? { activeSelection?.region }

    public func selection(id: Int) -> WaterfallSelection? { selections.first { $0.id == id } }

    /// Adds a box and makes it the active one. The others stay until they
    /// are deleted. Numbers are never used twice in a session, so a box can't
    /// be mistaken for an earlier one.
    func addSelection(_ region: WaterfallRegion) {
        // The active box drawn again with other frequencies has its signal
        // already: share it, or copy it if the buffer now has more.
        let shared = selections.compactMap(\.held).filter { $0.belongs(to: region) }
            .max { held($0, covers: region) < held($1, covers: region) }
        let id = nextSelectionID
        nextSelectionID += 1
        var added = WaterfallSelection(id: id, region: region)
        let buffered = bufferCoverage(of: region).availableSeconds
        if let shared, held(shared, covers: region) >= buffered { added.held = shared }
        undoable("Draw \(added.name)") {
            selections.append(added)
            activeSelectionID = id
            selectedCarrier = nil
            displayUndo.openBoxes.append(BoxEdit(.drawn, id: id))
        }
        if added.held == nil, buffered > 0 { hold(region, for: id) }
    }

    /// Makes a box the active one, showing it if hidden and scrolling the
    /// waterfall to it if it is not on screen.
    public func activateSelection(id: Int) {
        guard let i = selections.firstIndex(where: { $0.id == id }) else { return }
        if selections[i].isHidden { selections[i].isHidden = false }
        let picked = selections[i]
        activeSelectionID = id
        selectedCarrier = nil
        let newest = picked.region.lines.upperBound
        guard displayHistory.line(number: newest) != nil else { return }
        holdViewForSelection()
        if let top = topLineNumber, newest > top || newest <= top - linesOnScreen { showHistory(topLine: newest + linesOnScreen / 3) }
    }

    /// Removes a box. Undo brings it back, for `discardedSignalMinutes` with
    /// its raw signal. Windows opened on it keep what they already show.
    public func removeSelection(id: Int) {
        undoable("Discard \(WaterfallSelection.name(id))") {
            guard let box = takeAwaySelection(id: id) else { return }
            displayUndo.openBoxes.append(BoxEdit(.discarded, id: id, box: box))
        }
    }

    /// Takes a box off the waterfall. It keeps its raw signal, its results
    /// and its place in the menus.
    public func hideSelection(id: Int) {
        guard let i = selections.firstIndex(where: { $0.id == id }), !selections[i].isHidden else { return }
        undoable("Hide \(selections[i].name)") {
            selections[i].isHidden = true
            deactivateSelection(id: id)
            displayUndo.openBoxes.append(BoxEdit(.hidden, id: id))
        }
    }

    func deactivateSelection(id: Int) {
        guard activeSelectionID == id else { return }
        activeSelectionID = nil
        // Back to live if the view was held only for the selection and has
        // not been moved since.
        if let hold = selectionHold, historyAnchor == hold { goLive() }
        selectionHold = nil
    }

    /// Removes every box.
    public func removeAllSelections() {
        undoable("Discard All Selections") {
            for id in selections.map(\.id) { removeSelection(id: id) }
        }
    }

    // MARK: Saving them when quitting

    /// The boxes with raw signal that would be lost at quit: not those whose
    /// signal is in a file already.
    public var selectionsWorthSaving: [WaterfallSelection] {
        selections.filter { !hasNoRawSignal($0) && savedFile(of: $0.region) == nil }
    }

    /// Why a box can't be saved: it has no raw signal, or its band is one
    /// where recording is blocked. Nil when it can.
    func savingBlocked(_ selection: WaterfallSelection) -> String? {
        if hasNoRawSignal(selection) { return "no raw signal to save" }
        // The file is somewhat wider than the box, and all of it counts.
        let region = selection.region
        let band = region.frequency
        let bandwidth = band.upperBound - band.lowerBound
        let rate = region.sampleRate / Double(Channel.decimation(sampleRate: region.sampleRate, bandwidth: bandwidth))
        let half = max(rate, bandwidth) / 2, middle = (band.lowerBound + band.upperBound) / 2
        return privacyPolicy.checkRecording(lowerHz: middle - half, upperHz: middle + half).isAllowed
            ? nil : "recording is blocked in this band"
    }

    /// What the quit window says after a box's name: its size, or why it
    /// can't be saved.
    func savingDetail(_ selection: WaterfallSelection) -> String {
        savingBlocked(selection) ?? Self.megabytes(selection.held?.bytes ?? bytesToHold(selection.region))
    }

    /// Saves a box's raw signal as SigMF in the recordings folder, writing
    /// off the main thread. Returns what went wrong, or nil.
    func saveForQuit(_ selection: WaterfallSelection) async -> String? {
        if let reason = savingBlocked(selection) { return "\(selection.name) was not saved: \(reason)." }
        guard let extracted = await extract(selection.region) else { return "\(selection.name) has no raw signal left to save." }
        let context = savingContext(extracted)
        do {
            let url = try newRecordingURL(prefix: "selection-\(selection.id)", centerFrequency: extracted.knownCenter, date: extracted.startDate)
            _ = try await Task.detached(priority: .userInitiated) { try extracted.save(baseURL: url, context: context) }.value
            lastRecording = url
            savedSignals.note(extracted, in: url)
            noteSessionRecording(url)
            return nil
        } catch {
            return "\(selection.name) was not saved: \(error.localizedDescription)"
        }
    }

    /// The receiver settings a region's file is saved with: those it was
    /// received with, under the recording policy in force now.
    func savingContext(_ extracted: ExtractedRegion) -> RecordingContext {
        var context = extracted.reception?.context ?? regionContext(sampleRate: extracted.region.sampleRate)
        context.policy = privacyPolicy
        return context
    }

    // MARK: Their raw signal

    /// Most memory the raw signal of all boxes together may take when it
    /// can't go to disk: half of what one tuner's buffer may (2 GB on a 48 GB
    /// Mac, about 0.7 GB on an 8 GB one).
    var heldMemoryLimit: Int { heldMemoryLimitOverride ?? capture.maximumBytesPerTuner / 2 }

    /// Space left free on the internal drive when boxes are written to it.
    nonisolated static let diskReserve = 10_000_000_000

    /// Space the raw signal of all boxes takes on disk and in memory (a copy
    /// shared by two boxes counts once).
    public var heldSignalBytes: (disk: Int, memory: Int) {
        var seen: Set<ObjectIdentifier> = []
        var disk = 0, memory = 0
        for held in selections.compactMap(\.held) where seen.insert(ObjectIdentifier(held.ring)).inserted {
            if held.ring.isInFile { disk += held.bytes } else { memory += held.bytes }
        }
        return (disk, memory)
    }

    /// "Raw signal kept: 1.2 GB on disk, 130 MB in memory", for the menu.
    public var heldSignalSummary: String {
        let bytes = heldSignalBytes
        var parts: [String] = []
        if bytes.disk > 0 || bytes.memory == 0 { parts.append(Self.megabytes(bytes.disk) + " on disk") }
        if bytes.memory > 0 { parts.append("\(Self.megabytes(bytes.memory)) of \(Self.megabytes(heldMemoryLimit)) in memory") }
        return "Raw signal kept: " + parts.joined(separator: ", ")
    }

    /// Space the raw signal of a box would take if it were drawn now: the
    /// whole captured span, however narrow the box, for the part of its time
    /// still in the IQ buffer. 0 when none of it is.
    func bytesToHold(_ region: WaterfallRegion) -> Int {
        let bytes: Int
        let recent = recentSignal(of: region)
        if let file = signalInFile(of: region, beyond: recent?.coverage) {
            bytes = file.bytes
            if mayWriteToDisk(file) { return bytes }
        } else {
            guard let ring = recent?.ring else { return 0 }
            let range = region.samples.clamped(to: ring.indexRange)
            bytes = range.count * ring.storage.bytesPerSample
            if range.isEmpty || mayWriteToDisk(ring, range) { return bytes }
        }
        // In memory it gets what the other boxes leave.
        return min(bytes, max(heldMemoryLimit - heldSignalBytes.memory, 0))
    }

    /// For the label of a box being drawn: its edges, "99.350 to 101.300 MHz",
    /// and under them "6.7 s, 1.95 MHz wide, 107 MB".
    func drawingSummary(of region: WaterfallRegion) -> String {
        let bytes = bytesToHold(region)
        let size = bytes > 0 ? Self.megabytes(bytes) : "no raw signal"
        return Self.edgesText(region.frequency, visibleWidth: viewport.visibleWidth)
            + "\n\(region.durationText), \(region.widthText) wide, \(size)"
    }

    /// Two frequencies in one unit, as finely as the pointer can set them:
    /// to about a thousandth of the width on screen, at least to 1 kHz.
    nonisolated static func edgesText(_ range: ClosedRange<Double>, visibleWidth: Double) -> String {
        let step = min(max(visibleWidth / 1_000, 1), 1_000)
        let places = Int((-log10(step / 1e6)).rounded(.up))
        let low = range.lowerBound, high = range.upperBound
        if max(abs(low), abs(high)) >= 1e6 {
            return String(format: "%.\(places)f to %.\(places)f MHz", low / 1e6, high / 1e6)
        }
        return String(format: "%.\(places - 3)f to %.\(places - 3)f kHz", low / 1e3, high / 1e3)
    }

    /// "Discard Selection 2 (107 MB)": the space it gives back.
    func discardTitle(of selection: WaterfallSelection) -> String {
        "Discard \(selection.name)" + (selection.heldBytes > 0 ? " (\(Self.megabytes(selection.heldBytes)))" : "")
    }

    /// "128 MB", "1.2 GB".
    nonisolated static func megabytes(_ bytes: Int) -> String {
        let value = Double(bytes) / 1e6
        if value >= 1_000 { return String(format: "%.1f GB", value / 1_000) }
        return bytes == 0 ? "0 MB" : String(format: "%.0f MB", max(value, 1))
    }

    /// Whether a stretch of signal may be written to disk: no part of the
    /// captured span may touch a band the privacy policy blocks, as for any
    /// recording. A span at an unknown frequency can't be checked.
    func mayWriteToDisk(_ ring: SampleRing, _ range: Range<Int>) -> Bool {
        let tunings = ring.segments(in: range)
        return !tunings.isEmpty && tunings.allSatisfy { tuning in
            guard let center = tuning.centerFrequency else { return false }
            let half = tuning.sampleRate / 2
            return privacyPolicy.checkRecording(lowerHz: center - half, upperHz: center + half).isAllowed
        }
    }

    /// Copies a box's raw signal out of the buffer, off the main thread. The
    /// tools read the buffer until the copy is ready (well under a second for
    /// most boxes).
    private func hold(_ region: WaterfallRegion, for id: Int) {
        let recent = recentSignal(of: region)
        if let file = signalInFile(of: region, beyond: recent?.coverage) {
            hold(file, of: region, for: id)
            return
        }
        guard let source = recent else { return }
        let ring = source.ring
        let held = ring.indexRange
        let start = max(region.samples.lowerBound, held.lowerBound)
        let end = min(region.samples.upperBound, held.upperBound)
        guard end > start else { return }
        let directory = mayWriteToDisk(ring, start ..< end) ? heldSignalDirectory : nil
        makeRoom(for: (end - start) * ring.storage.bytesPerSample, in: directory)
        // Without the disk, the newest part that fits in the memory left.
        let room = memoryForSignals / ring.storage.bytesPerSample
        let reception = source.reception ?? currentReception(sampleRate: region.sampleRate)
        let spare = spareRoom
        holdTask = Task { [weak self] in
            let copy = await Task.detached(priority: .userInitiated) { () -> SampleRing? in
                if let directory, (spare ?? Self.spareRoom(in: directory)) > (end - start) * ring.storage.bytesPerSample,
                   let file = try? ring.copy(of: start ..< end, inFileAt: directory) { return file }
                guard room > 0 else { return nil }
                return try? ring.copy(of: max(start, end - room) ..< end)
            }.value
            guard let self, let copy else { return }
            let held = HeldSignal(region: region, ring: copy, reception: reception, shortened: !copy.isInFile && end - start > room)
            if let i = self.selections.firstIndex(where: { $0.id == id && $0.region == region }) {
                self.selections[i].held = held
            } else if let box = self.discardedBoxes.first(where: { $0.selection.id == id && $0.selection.region == region }) {
                // Discarded before the copy was ready.
                box.selection.held = held
            }
        }
    }

    /// Reads a box's raw signal from the open recording's file. The tools
    /// read the file themselves until the copy is ready.
    private func hold(_ signal: RecordingSignal, of region: WaterfallRegion, for id: Int) {
        let directory = mayWriteToDisk(signal) ? heldSignalDirectory : nil
        makeRoom(for: signal.bytes, in: directory)
        let room = memoryForSignals / signal.storage.bytesPerSample
        let reception = currentReception(sampleRate: region.sampleRate)
        let spare = spareRoom
        holdTask = Task { [weak self] in
            let copy = await Task.detached(priority: .userInitiated) { () -> SampleRing? in
                if let directory, (spare ?? Self.spareRoom(in: directory)) > signal.bytes, let file = try? signal.read(inFileAt: directory) { return file }
                guard room > 0 else { return nil }
                var newest = signal
                newest.samples = max(signal.samples.lowerBound, signal.samples.upperBound - room) ..< signal.samples.upperBound
                return try? newest.read()
            }.value
            guard let self, let copy else { return }
            let held = HeldSignal(region: region, ring: copy, reception: reception,
                                  shortened: !copy.isInFile && signal.samples.count > room)
            if let i = self.selections.firstIndex(where: { $0.id == id && $0.region == region }) {
                self.selections[i].held = held
            } else if let box = self.discardedBoxes.first(where: { $0.selection.id == id && $0.selection.region == region }) {
                // Discarded before the copy was ready.
                box.selection.held = held
            }
        }
    }

    /// Copies the raw signal of a box that Undo brought back without it, as
    /// far as the buffer still has it.
    func holdAgain(_ selection: WaterfallSelection) {
        if bufferCoverage(of: selection.region).availableSeconds > 0 { hold(selection.region, for: selection.id) }
    }

    /// Lets discarded boxes' raw signal go where a new box needs the room.
    private func makeRoom(for bytes: Int, in directory: URL?) {
        if let directory, !discardedBoxes.isEmpty {
            // The system frees a file's space a little after it is let go,
            // so what was let go counts as free.
            let used = discardedSignalBytes.disk
            let spare = spareRoom ?? Self.spareRoom(in: directory)
            releaseDiscardedSignals(toFit: bytes + 1, isInFile: true) { spare + used - discardedSignalBytes.disk }
            if spare + used - discardedSignalBytes.disk > bytes { return }
        } else if directory != nil {
            return
        }
        releaseDiscardedSignals(toFit: min(bytes, heldMemoryLimit), isInFile: false) { memoryForSignals }
    }

    /// Memory left for the raw signal of boxes.
    private var memoryForSignals: Int { max(heldMemoryLimit - heldSignalBytes.memory - discardedSignalBytes.memory, 0) }

    /// What the source is received with now.
    func currentReception(sampleRate: Double) -> SignalReception {
        SignalReception(profile: receiver?.profile ?? activeProfile, settings: displayedSettings, antenna: activeAntenna,
                        recording: fileSource?.recording, context: regionContext(sampleRate: sampleRate), source: sourceNumber)
    }

    /// Bytes the drive can take with the reserve left free.
    nonisolated static func spareRoom(in directory: URL) -> Int {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let free = (values?[.systemFreeSize] as? NSNumber)?.intValue else { return 0 }
        return max(free - diskReserve, 0)
    }

    /// Frees every box's raw signal (tests).
    func releaseHeldSignals() {
        for i in selections.indices { selections[i].held = nil }
    }

    /// The copy that has the most of a region, if any box has some of it.
    private func heldSignal(for region: WaterfallRegion) -> HeldSignal? {
        selections.compactMap(\.held).filter { $0.belongs(to: region) && held($0, covers: region) > 0 }
            .max { held($0, covers: region) < held($1, covers: region) }
    }

    /// Seconds of a region that a copy has.
    private func held(_ held: HeldSignal, covers region: WaterfallRegion) -> Double {
        IQCoverage(region: region, buffered: held.ring.indexRange).availableSeconds
    }

    /// Where a region's raw signal is, apart from the boxes' copies: in the
    /// IQ buffer or kept for the paused view, whichever has more of it. Nil
    /// when neither has any.
    func recentSignal(of region: WaterfallRegion) -> (ring: SampleRing, coverage: IQCoverage, reception: SignalReception?)? {
        guard let line = displayHistory.line(number: region.lines.upperBound) else { return nil }
        var found: (ring: SampleRing, coverage: IQCoverage, reception: SignalReception?)?
        func consider(_ ring: SampleRing, _ reception: SignalReception?) {
            let coverage = IQCoverage(region: region, buffered: ring.indexRange)
            if coverage.availableSeconds > found?.coverage.availableSeconds ?? 0 { found = (ring, coverage, reception) }
        }
        if line.session == streamSession, let ring = capture.ring(channel: region.channel) { consider(ring, nil) }
        for paused in pausedSignals where paused.session == line.session && paused.channel == region.channel {
            consider(paused.ring, paused.reception)
        }
        return found
    }

    /// How much of a region the IQ buffer, or what is kept for the paused
    /// view, has.
    private func bufferCoverage(of region: WaterfallRegion) -> IQCoverage {
        let recent = recentSignal(of: region)?.coverage
        if let file = signalInFile(of: region, beyond: recent) { return IQCoverage(region: region, buffered: file.samples) }
        return recent ?? IQCoverage(region: region, buffered: nil)
    }

    /// How much of a region's raw signal there is, in its box's own copy or
    /// in the IQ buffer, whichever has more.
    public func coverage(of region: WaterfallRegion) -> IQCoverage {
        let buffer = bufferCoverage(of: region)
        guard let own = heldSignal(for: region) else { return buffer }
        let copy = IQCoverage(region: region, buffered: own.ring.indexRange)
        return copy.availableSeconds >= buffer.availableSeconds ? copy : buffer
    }

    /// Where to read a region's raw signal, for tools that read it in pieces
    /// or want some of the signal around it: the IQ buffer, or what is kept
    /// for the paused view, while it has as much of the region as the box's
    /// own copy, which may end at the box.
    func rawSignalRing(of region: WaterfallRegion) -> SampleRing? {
        let recent = recentSignal(of: region)
        if let own = heldSignal(for: region), held(own, covers: region) > recent?.coverage.availableSeconds ?? 0 { return own.ring }
        return recent?.ring
    }

    /// Whether the source has started over since a region was received, which
    /// drops the raw signal from before (its lines stay on the waterfall).
    func sourceRestarted(since region: WaterfallRegion) -> Bool {
        displayHistory.line(number: region.lines.upperBound).map { $0.session != streamSession } ?? false
    }

    /// Whether a box has only display data, so there is nothing to save or
    /// to analyze from raw signal.
    public func hasNoRawSignal(_ selection: WaterfallSelection) -> Bool {
        coverage(of: selection.region).state == .displayOnly
    }

    /// A box for the menus: its summary, and whether it is hidden or empty.
    func menuTitle(of selection: WaterfallSelection) -> String {
        selection.summary + (hasNoRawSignal(selection) ? ", no raw signal" : "") + (selection.isHidden ? " (hidden)" : "")
    }

    /// One line for the tool bar: how much raw signal the box has, and
    /// whether it stays.
    public func signalSummary(of selection: WaterfallSelection) -> String {
        let coverage = coverage(of: selection.region)
        guard let held = selection.held else {
            if coverage.state == .displayOnly {
                return "This box has no raw signal, only the picture. " + (sourceRestarted(since: selection.region)
                    ? "The recording was moved back, or the source restarted, after this part was received."
                    : "This part is older than the raw IQ buffer." + (pausedShortfallText.map { " " + $0 } ?? ""))
            }
            return coverage.summary + (heldSignalBytes.memory >= heldMemoryLimit
                ? " There is no room to keep it with the box, so tools work only until it leaves the raw IQ buffer. Discard a selection to make room."
                : "")
        }
        let place = held.ring.isInFile ? "on disk" : "in memory"
        let size = "\(Self.megabytes(held.bytes)) \(place)"
        let all = heldSignalBytes
        let total = selections.count > 1 ? ", \(Self.megabytes(all.disk + all.memory)) for all selections" : ""
        if held.shortened {
            let seconds = Double(held.ring.indexRange.count) / max(selection.region.sampleRate, 1)
            return coverage.summary + String(format: " Only its newest %.1f s stay with the box (%@): there is no room for more.",
                                             seconds, size + total)
        }
        if coverage.state == .full { return "The raw signal stays with this box, for every tool (\(size)\(total))." }
        return coverage.summary
    }

    /// The raw signal of a region, for any tool: from its box's own copy, or
    /// from the IQ buffer when that has more. Copied off the main thread.
    func rawSignal(of region: WaterfallRegion) async -> BoxSignal? {
        let recent = recentSignal(of: region)
        let own = heldSignal(for: region)
        let useOwn = own.map { held($0, covers: region) >= recent?.coverage.availableSeconds ?? 0 } ?? false
        let memory = useOwn ? own?.ring : recent?.ring
        // What memory does not have in full comes from the open recording's file.
        let file = signalInFile(of: region, beyond: memory.map { IQCoverage(region: region, buffered: $0.indexRange) })
        guard memory != nil || file != nil else { return nil }
        let reception = useOwn ? own?.reception : recent?.reception
        // Of the recording the signal came from, which need not be the one open now.
        let savedBand = reception == nil ? savedBand : reception?.recording.flatMap { SavedBand.limits(of: $0.metadata) }
        let length = (reception == nil ? fileSource?.recording : reception?.recording)?.sampleCount
        return await Task.detached(priority: .userInitiated) { () -> BoxSignal? in
            guard let ring = file.flatMap({ try? $0.read() }) ?? memory,
                  let slice = ring.slice(channel: region.channel, range: region.samples), slice.sampleRate > 0 else { return nil }
            // The box's last line gives the time, so it stays right after
            // the source starts over and its sample indices with it.
            let shown = region.time.upperBound - Double(region.samples.upperBound - slice.startIndex) / slice.sampleRate
            let anchor = ring.timeAnchor(atOrBefore: slice.startIndex) ?? ring.timeAnchor(atOrBefore: ring.indexRange.upperBound)
            return BoxSignal(slice: slice, startTime: Self.recordedTime(ofSample: slice.startIndex, anchor: anchor, length: length) ?? shown,
                             anchor: anchor,
                             reception: reception, savedBand: savedBand)
        }.value
    }

    // MARK: Radar windows

    /// The radar results of a box, or with 0 those of the newest signal.
    /// Nil when the box is gone and no window shows its results.
    public func radarWorkspace(id: Int) -> RadarWorkspace? {
        if id == 0 { return recentRadar }
        return radarWorkspaces[id]
    }

    /// The radar results Analysis > Radar acts on: those of the window used last.
    public var radar: RadarWorkspace { radarWorkspaces[currentRadarID] ?? recentRadar }

    /// Readies a box's own radar results; returns the id of their window.
    @discardableResult
    public func openRadar(forSelection id: Int) -> Int {
        guard selection(id: id) != nil else {
            currentRadarID = 0
            return 0
        }
        if radarWorkspaces[id] == nil { radarWorkspaces[id] = RadarWorkspace(selectionID: id) }
        currentRadarID = id
        return id
    }

    /// Whether a box has radar results to show, or raw signal to analyze.
    func canShowRadar(forSelection id: Int) -> Bool {
        if let workspace = radarWorkspaces[id], workspace.analysis != nil || workspace.openWindows > 0 { return true }
        return selection(id: id).map { coverage(of: $0.region).state != .displayOnly } ?? false
    }

    /// For the Radar Analysis buttons: readies a box's own radar window and
    /// returns its id. Results already there are shown as they are; a box
    /// not analyzed yet is analyzed.
    func showRadar(forSelection id: Int) -> Int {
        if selection(id: id) == nil, radarWorkspaces[id] != nil {
            currentRadarID = id
            return id
        }
        let window = openRadar(forSelection: id)
        if let workspace = radarWorkspaces[window], workspace.analysis == nil, !workspace.isWorking {
            Task { await analyzeSelectionAsRadar(id: window) }
        }
        return window
    }

    /// Whether a box has an inspector to show, or raw signal to open one on.
    func canShowInspector(forSelection id: Int) -> Bool {
        inspectors.contains { $0.selectionID == id }
            || (selection(id: id).map { coverage(of: $0.region).state != .displayOnly } ?? false)
    }

    /// The id of a box's newest open inspector, or of a new one if it has
    /// none. Nil when the box is gone.
    func showInspector(forSelection id: Int) -> Int? {
        if let open = inspectors.last(where: { $0.selectionID == id }) { return open.id }
        return selection(id: id).map { openInspector(for: $0.region) }
    }

    func radarWindowClosed(id: Int) {
        guard let workspace = radarWorkspace(id: id) else { return }
        workspace.windowClosed()
        guard workspace.openWindows == 0 else { return }
        if id != 0, selection(id: id) == nil { radarWorkspaces[id] = nil }
        if currentRadarID == id, radarWorkspaces[id] == nil { currentRadarID = 0 }
    }
}
#endif
