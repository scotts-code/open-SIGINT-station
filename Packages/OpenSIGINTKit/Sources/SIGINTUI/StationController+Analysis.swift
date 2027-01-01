// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTMeasure
import SIGINTProfiles

/// Saved analyses: capture the working state into an `AnalysisSession`,
/// save it by name, and put it back. Global preferences stay in the session
/// file (see `SessionState`).
extension StationController {
    /// True when there is analysis state that would be lost at quit.
    public var hasAnalysisWorthSaving: Bool {
        !availableAnalysisElements.subtracting([.scanPlan, .listen, .tuning, .levelPlane]).isEmpty
    }

    /// The elements that have something in them now, for the save panel's tiles.
    public var availableAnalysisElements: Set<AnalysisElement> {
        var set: Set<AnalysisElement> = []
        if !markers.isEmpty { set.insert(.markers) }
        if case .manual = analysisBand.mode { set.insert(.analysisBand) }
        if !historySettings.backgroundZones.isEmpty { set.insert(.backgroundZones) }
        if isZoomed, captureRate > 0 { set.insert(.view) }
        if receiver != nil, !channelSettings.isEmpty { set.insert(.tuning) }
        if receiver != nil || fileSource != nil { set.insert(.listen) }
        if !inspectors.isEmpty { set.insert(.inspectors) }
        if !scans.plan.ranges.isEmpty { set.insert(.scanPlan) }
        if fileSource != nil { set.insert(.recording) }
        if receiver != nil || fileSource != nil { set.insert(.levelPlane) }
        return set
    }

    /// A short description of what an element holds now, for its tile.
    public func analysisElementSummary(_ element: AnalysisElement) -> String {
        switch element {
        case .markers:
            return markers.count == 1 ? "1 marker" : "\(markers.count) markers"
        case .analysisBand:
            if case .manual(let lower, let upper) = analysisBand.mode {
                return FrequencyFormatting.string(hertz: (lower + upper) / 2, decimals: 3) + ", "
                    + FrequencyFormatting.string(hertz: upper - lower) + " wide"
            }
            return "Auto"
        case .backgroundZones:
            let count = historySettings.backgroundZones.count
            return count == 1 ? "1 zone" : "\(count) zones"
        case .view:
            return FrequencyFormatting.string(hertz: viewport.visibleWidth) + " on screen"
        case .tuning:
            return channelSettings.map { FrequencyFormatting.string(hertz: $0.centerFrequencyHz, decimals: 3) }
                .joined(separator: " + ")
        case .listen:
            return audio.mode.name + " " + FrequencyFormatting.string(hertz: audio.demod.vfoFrequency, decimals: 3)
        case .inspectors:
            return inspectors.count == 1 ? "1 window" : "\(inspectors.count) windows"
        case .scanPlan:
            let count = scans.plan.ranges.count
            return count == 1 ? "1 range" : "\(count) ranges"
        case .recording:
            return fileSource.map { $0.recording.metadataURL.lastPathComponent } ?? "None open"
        case .levelPlane:
            return levelPlane == .antennaTerminals ? "At the antenna" : "At the receiver input"
        case .notes:
            return "Typed below"
        }
    }

    /// The working state as an analysis, holding only `elements`.
    public func captureAnalysis(name: String, elements: Set<AnalysisElement>, notes: String? = nil,
                                automatic: Bool = false, now: Date = Date()) -> AnalysisSession {
        var session = AnalysisSession(name: name, created: now)
        session.appVersion = AppVersion.current.text
        if automatic { session.automatic = true }
        if let existing = analyses.first(where: { !$0.automatic && $0.name == name }),
           let saved = try? analysisLibrary?.load(existing.url) {
            session.created = saved.created
        }
        session.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        session.markers = markers.map { AnalysisSession.Marker(name: $0.name, frequencyHz: $0.frequency, locked: $0.locked, tuning: $0.tuning) }
        let bars = measurementBars.compactMap { bar -> AnalysisSession.BarPair? in
            guard let from = marker(id: bar.fromID), let to = marker(id: bar.toID) else { return nil }
            return AnalysisSession.BarPair(from: from.name, to: to.name)
        }
        session.measurementBars = bars.isEmpty ? nil : bars
        switch analysisBand.mode {
        case .auto: session.analysisBand = .auto
        case .manual(let lower, let upper): session.analysisBand = .manual(.init(lowerHz: lower, upperHz: upper))
        }
        session.backgroundZones = historySettings.backgroundZones.map(AnalysisSession.Span.init)
        if isZoomed, captureRate > 0 { session.view = AnalysisSession.Span(viewport.visible) }
        if receiver != nil, !channelSettings.isEmpty {
            session.tuning = AnalysisSession.Tuning(
                tuners: channelSettings.map { AnalysisSession.Tuner(centerFrequencyHz: $0.centerFrequencyHz, sampleRate: $0.sampleRate) },
                displayedTuner: displayedChannel)
        }
        let demod = audio.demod
        session.listen = AnalysisSession.Listen(mode: audio.mode.id, vfoHz: demod.vfoFrequency, filterHz: demod.bandwidth,
                                                squelchDB: effectiveSquelchDB, agc: demod.agc.rawValue, toneSquelchHz: demod.toneSquelchHz)
        session.inspectors = inspectors.map {
            AnalysisSession.Inspector(span: AnalysisSession.Span($0.band), followsAnalysisBand: $0.followsAnalysisBand,
                                      fftSize: $0.fftSize, tab: $0.tab.rawValue, wasRegion: $0.source == .region)
        }
        session.scanPlan = scans.plan
        session.levelPlane = levelPlane.rawValue
        if let fileSource { session.recording = AnalysisSession.Recording(url: fileSource.recording.metadataURL) }
        return session.keeping(elements)
    }

    /// Saves the working state under `name`, replacing an analysis of that
    /// name. Returns the file.
    @discardableResult
    public func saveAnalysis(name: String, elements: Set<AnalysisElement>, notes: String? = nil) throws -> URL {
        checkSaveFolder()
        guard let analysisLibrary else { throw CocoaError(.fileNoSuchFile) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = captureAnalysis(name: trimmed.isEmpty ? "Untitled" : trimmed, elements: elements, notes: notes)
        let url = try analysisLibrary.save(session)
        offerSaveFolder(for: url)
        currentAnalysisName = session.name
        currentAnalysisNotes = session.notes
        lastAnalysisFile = url.lastPathComponent
        quitSnapshotNeeded = false
        refreshAnalyses()
        scheduleSave()
        log("Saved analysis \"\(session.name)\": " + describeElements(session.elements))
        return url
    }

    /// Keeps everything at quit in `last-session.analysis.json`, so Continue
    /// can bring it back even when the user did not save. Skipped after a
    /// save from the quit panel, and when there is nothing to keep.
    public func saveQuitSnapshot() {
        guard quitSnapshotNeeded, hasAnalysisWorthSaving, let analysisLibrary else { return }
        let session = captureAnalysis(name: AnalysisLibrary.automaticName,
                                      elements: Set(AnalysisElement.allCases), notes: currentAnalysisNotes, automatic: true)
        _ = try? analysisLibrary.save(session)
    }

    /// Opens a saved analysis, restoring `elements` of it (all by default).
    /// Returns the ids of the inspectors it reopened, for their windows.
    @discardableResult
    public func openAnalysis(url: URL, elements: Set<AnalysisElement>? = nil) throws -> [Int] {
        guard let analysisLibrary else { throw CocoaError(.fileNoSuchFile) }
        let session = try analysisLibrary.load(url)
        let opened = apply(session, elements: elements ?? session.elements)
        if session.automatic != true {
            currentAnalysisName = session.name
            lastAnalysisFile = url.lastPathComponent
            scheduleSave()
        }
        currentAnalysisNotes = session.notes
        continueAnalysisOffer = nil
        return opened
    }

    /// The analysis Restore Last Analysis opens: the newest saved one, or the
    /// quit snapshot when that is newer (the user quit without saving).
    public var analysisToContinue: AnalysisSummary? { analyses.first }

    /// The analysis the bar offers at launch: `analysisToContinue`, unless the
    /// user already declined it. An older one is not offered in its place.
    var analysisToOffer: AnalysisSummary? {
        guard let last = analysisToContinue, declinedAnalysis?.matches(last) != true else { return nil }
        return last
    }

    /// Closes the bar and stops offering this analysis at launch. It stays in
    /// the library, and saving it again makes it worth offering again.
    public func declineContinueAnalysis() {
        guard let offer = continueAnalysisOffer else { return }
        declinedAnalysis = DeclinedAnalysis(offer)
        continueAnalysisOffer = nil
        scheduleSave()
    }

    /// Opens `analysisToContinue`; returns the inspectors it reopened.
    @discardableResult
    public func restoreLastAnalysis() -> [Int] {
        guard let last = analysisToContinue else { return [] }
        do {
            return try openAnalysis(url: last.url)
        } catch {
            errorMessage = "Could not open the analysis: \(error.localizedDescription)"
            return []
        }
    }

    public func deleteAnalysis(_ summary: AnalysisSummary) {
        analysisLibrary?.delete(summary.url)
        if lastAnalysisFile == summary.url.lastPathComponent { lastAnalysisFile = nil }
        if continueAnalysisOffer?.url == summary.url { continueAnalysisOffer = nil }
        refreshAnalyses()
        scheduleSave()
    }

    public func refreshAnalyses() {
        checkSaveFolder()
        analyses = analysisLibrary?.list() ?? []
    }

    /// Puts `elements` of `session` back. The recording opens first, so the
    /// zoom and markers land on its capture; zoom and tuning that need a
    /// capture or a receiver wait for one.
    @discardableResult
    public func apply(_ session: AnalysisSession, elements: Set<AnalysisElement>) -> [Int] {
        var opened: [Int] = []
        let wanted = elements.intersection(session.elements)
        if wanted.contains(.recording), let recording = session.recording {
            let url = recording.url()
            if FileManager.default.fileExists(atPath: url.path) {
                if fileSource?.recording.metadataURL.standardizedFileURL != url.standardizedFileURL { openRecording(url: url) }
            } else {
                log("Analysis \"\(session.name)\": recording \(recording.fileName) is no longer at \(recording.path)")
            }
        }
        if wanted.contains(.tuning), let tuning = session.tuning {
            if receiver != nil { applyAnalysisTuning(tuning) } else { pendingAnalysisTuning = tuning }
        }
        if !wanted.isDisjoint(with: [.analysisBand, .backgroundZones, .markers]) { forgetDisplayEdits() }
        if wanted.contains(.analysisBand), let band = session.analysisBand {
            if band.mode == "manual", let span = band.span {
                analysisBand.mode = .manual(lower: span.lowerHz, upper: span.upperHz)
            } else {
                analysisBand.mode = .auto
            }
        }
        if wanted.contains(.backgroundZones), let zones = session.backgroundZones {
            historySettings.backgroundZones = zones.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
        }
        if wanted.contains(.markers), let saved = session.markers {
            markers = saved.map { MeasureMarker(name: $0.name, frequency: $0.frequencyHz, locked: $0.locked, tuning: $0.tuning) }
            referenceMarkerID = nil
            activeMarkerID = markers.last?.id
            measurementBars = (session.measurementBars ?? []).compactMap { pair -> MeasurementBar? in
                guard let from = markers.first(where: { $0.name == pair.from }),
                      let to = markers.first(where: { $0.name == pair.to }), from.id != to.id else { return nil }
                return MeasurementBar(fromID: from.id, toID: to.id)
            }
        }
        if wanted.contains(.listen), let listen = session.listen {
            if let mode = ListenMode(id: listen.mode) { setListenMode(mode) }
            setFilterWidth(listen.filterHz)
            audio.demod.vfoFrequency = listen.vfoHz
            audio.demod.squelchDB = listen.squelchDB
            audio.demod.toneSquelchHz = listen.toneSquelchHz
            if let agc = listen.agc.flatMap(AudioAGC.init(rawValue:)) { audio.demod.agc = agc }
        }
        if wanted.contains(.scanPlan), let plan = session.scanPlan {
            scans.plan = plan
        }
        if wanted.contains(.levelPlane), let plane = session.levelPlane.flatMap(ReferencePlane.init(rawValue:)) {
            levelPlane = plane
        }
        if wanted.contains(.inspectors), let saved = session.inspectors {
            for entry in saved {
                let inspector = InspectorController(id: nextInspectorID, station: self, band: entry.span.range)
                nextInspectorID += 1
                inspector.followsAnalysisBand = entry.followsAnalysisBand && !entry.wasRegion
                inspector.fftSize = entry.fftSize
                if let tab = InspectorTab(rawValue: entry.tab) { inspector.tab = tab }
                inspectors.append(inspector)
                opened.append(inspector.id)
            }
        }
        if wanted.contains(.view), let view = session.view {
            pendingAnalysisView = view.range
            applyPendingAnalysisView()
        }
        log("Opened analysis \"\(session.name)\": " + describeElements(wanted))
        return opened
    }

    /// Shows the analysis's zoom once the capture covers it.
    func applyPendingAnalysisView() {
        guard let range = pendingAnalysisView, captureRate > 0, captureCenter != nil else { return }
        let span = viewport.span
        guard span.lowerBound <= range.upperBound, range.lowerBound <= span.upperBound else { return }
        pendingAnalysisView = nil
        let clamped = max(range.lowerBound, span.lowerBound) ... min(range.upperBound, span.upperBound)
        if clamped.upperBound > clamped.lowerBound { viewport.show(clamped) }
    }

    /// Zooms to `range` once the display shows the capture around `center`:
    /// now, or with the first line of a retune on its way.
    func showZoom(_ range: ClosedRange<Double>, whenCenteredAt center: Double) {
        pendingAnalysisView = range
        if let captureCenter, abs(captureCenter - center) < 1 { applyPendingAnalysisView() }
    }

    /// Tunes to an analysis's frequencies once a receiver is open.
    func applyPendingAnalysisTuning() {
        guard let tuning = pendingAnalysisTuning, receiver != nil else { return }
        pendingAnalysisTuning = nil
        applyAnalysisTuning(tuning)
    }

    private func applyAnalysisTuning(_ tuning: AnalysisSession.Tuning) {
        guard !channelSettings.isEmpty else { return }
        var settings = channelSettings
        var rateChanged = false
        for (index, tuner) in tuning.tuners.enumerated() where settings.indices.contains(index) {
            settings[index].centerFrequencyHz = tuner.centerFrequencyHz
            if tuner.sampleRate > 0, settings[index].sampleRate != tuner.sampleRate {
                settings[index].sampleRate = tuner.sampleRate
                rateChanged = true
            }
        }
        channelSettings = settings
        if settings.indices.contains(tuning.displayedTuner) { displayedChannel = tuning.displayedTuner }
        if rateChanged { restartReceiver() } else { applyReceiverSettings() }
    }

    func describeElements(_ elements: Set<AnalysisElement>) -> String {
        let names = AnalysisElement.allCases.filter(elements.contains).map(\.name)
        return names.isEmpty ? "nothing" : names.joined(separator: ", ")
    }
}
#endif
