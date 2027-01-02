// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SIGINTSources
import SIGINTStation

/// What the Events list shows.
public enum EventListMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case events, carriers
    public var id: String { rawValue }
    public var name: String { self == .events ? "Events" : "Carriers On Now" }
}

// Events and carriers are found, listed and saved by `DetectionRunner`
// (SIGINTOperations). Here is what the views use of it, and what it asks for.

extension StationController {
    // MARK: For the views

    /// The marked events, newest last.
    public var spectrumEvents: SpectrumEventList { detections.events }
    /// Carriers on now, refreshed a few times a second.
    public var carriers: [TrackedCarrier] { detections.carriers }
    /// Measurements and users of carriers on now (and of recent ones).
    public var carrierInfo: [Int: CarrierInfo] { detections.carrierInfo }
    /// Where carriers have been, by the carriers' `slotID`.
    var carrierSlots: [Int: CarrierSlot] { detections.slots }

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

    /// Counts per window for a query over the last `span` seconds.
    public func carrierCounts(query: CarrierQuery, span: Double, window: Double,
                              now: Double = Date().timeIntervalSinceReferenceDate) -> [CarrierWindowCount] {
        detections.counts(query: query, span: span, window: window, now: now)
    }

    /// Logs a measured sweep (from Track Sweep) so it counts in the queries.
    public func logSweep(frequency: Double, time: Double) { detections.logSweep(frequency: frequency, time: time) }

    /// Saves a carrier's raw signal (narrowed to it) and a waterfall
    /// picture, by hand from the list.
    public func saveCarrierData(_ carrier: TrackedCarrier) {
        detections.requestSave(of: carrier, iq: true, image: true, label: "saved")
    }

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
    public func analyze(_ carrier: TrackedCarrier) -> Int? {
        guard let newest = displayHistory.newestNumber, let newestLine = displayHistory.newest else { return nil }
        let start = max(carrier.firstSeen, newestLine.time - 20)
        let first = displayHistory.number(atOrBefore: start) ?? displayHistory.oldestNumber ?? newest
        let margin = max(carrier.bandwidth, 2_000)
        selectRegion(fromLine: first, toLine: newest, frequencies: carrier.frequency.lowerBound - margin,
                     carrier.frequency.upperBound + margin)
        guard let region = selection else { return nil }
        return openInspector(for: region)
    }

    // MARK: For tests

    /// A copy of the event detector as it is after the lines sent so far.
    var eventDetector: SpectrumEventDetector { detections.eventDetector }

    /// Gives the tracker one line outside the display history and applies
    /// what it found before returning.
    func updateCarriers(_ powerDB: [Float], time: Double, centerFrequency: Double?, sampleRate: Double) {
        guard historySettings.inventoryEnabled else { return }
        var usable: Double?
        if let profile = receiver?.profile, sampleRate > 0 {
            usable = min(profile.usableBandwidth(sampleRate: sampleRate) / sampleRate, 0.98)
        }
        detections.receive(LineAnalysis.Line(powerDB: powerDB, number: 0, time: time, sampleIndex: 0, channel: displayedChannel,
                                             centerFrequency: centerFrequency, sampleRate: sampleRate, linesPerSecond: 0,
                                             usableFraction: usable, detect: false, inventory: true,
                                             centerExclusion: receiverCenterZone(at: centerFrequency)))
        detections.settle()
    }
}

// MARK: - What it asks for

extension StationController: DetectionStation {
    package var bufferedSignal: any BufferedSignal { capture }

    package var newestDetectionLine: DetectionLine? {
        displayHistory.newest.map {
            DetectionLine(number: displayHistory.appendedCount - 1, time: $0.time, sampleIndex: $0.sampleIndex, sampleRate: $0.sampleRate)
        }
    }

    package var oldestLineNumber: Int? { displayHistory.oldestNumber }
    package var playedSampleCount: Int? { fileSource?.recording.sampleCount }
    package var scanRecordTag: CarrierScanContext? { scanning.recordTag }

    package func carrierChanged(_ carrier: TrackedCarrier, measured: Bool) { monitorCarrier(carrier, measured: measured) }

    package func endCarriers() { detections.endCarriers() }

    package func carrierRecords(from start: Double, to end: Double) -> [CarrierRecord] { detections.records(from: start, to: end) }

    package func recordingContext(sampleRate: Double) -> RecordingContext { regionContext(sampleRate: sampleRate) }

    package func newEventURL(prefix: String) throws -> URL { try newRecordingURL(prefix: prefix) }

    /// Inside the recordings folder.
    package var carrierDataDirectory: URL { recordingsDirectory.appendingPathComponent("Carriers", isDirectory: true) }

    package func waterfallPicture(frequency: ClosedRange<Double>, time: ClosedRange<Double>) -> Data? {
        guard let oldest = displayHistory.oldestNumber, let newest = displayHistory.newestNumber else { return nil }
        let lines = (oldest ... newest).compactMap { displayHistory.line(number: $0) }.filter { time.contains($0.time) }
        return WaterfallPicture.render(lines: lines, frequency: frequency, width: 400, colors: waterfall.colors,
                                       floorDB: coarseScale.floorDB, ceilingDB: coarseScale.ceilingDB)
            .map { WaterfallPicture.png(width: $0.width, height: $0.height, rgb: $0.rgb) }
    }

    package func showDetectionProblem(_ text: String) { errorMessage = text }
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
