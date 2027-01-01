// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDetect
import SIGINTDisplay
import SIGINTProfiles

extension StationController {
    // MARK: Background zones

    /// Zones in use now: on, and inside the newest line's span.
    public var activeBackgroundZones: [ClosedRange<Double>] {
        guard historySettings.useBackgroundZones, let span = displayHistory.newest?.span else { return [] }
        return historySettings.backgroundZones.compactMap { zone in
            let low = max(zone.lowerBound, span.lowerBound), high = min(zone.upperBound, span.upperBound)
            return high > low ? low ... high : nil
        }
    }

    /// What the intensity trace pools: the active zones inside the trace
    /// band (all active zones if none is inside it), else the band itself.
    public var traceBands: [ClosedRange<Double>] {
        let zones = activeBackgroundZones
        guard !zones.isEmpty else { return [traceBand] }
        let band = traceBand
        let inside = zones.compactMap { zone -> ClosedRange<Double>? in
            let low = max(zone.lowerBound, band.lowerBound), high = min(zone.upperBound, band.upperBound)
            return high > low ? low ... high : nil
        }
        return inside.isEmpty ? zones : inside
    }

    /// Adds a zone (merging any it overlaps).
    public func addBackgroundZone(_ zone: ClosedRange<Double>) {
        undoable("Add Background Zone") {
            guard zone.upperBound > zone.lowerBound else { return }
            var merged = zone
            var kept: [ClosedRange<Double>] = []
            for existing in historySettings.backgroundZones {
                if existing.overlaps(merged) {
                    merged = min(existing.lowerBound, merged.lowerBound) ... max(existing.upperBound, merged.upperBound)
                } else {
                    kept.append(existing)
                }
            }
            kept.append(merged)
            historySettings.backgroundZones = kept.sorted { $0.lowerBound < $1.lowerBound }
        }
    }

    /// Adds the selected box's frequency range as a zone.
    public func addSelectionAsBackgroundZone() {
        guard let selection else { return }
        addBackgroundZone(selection.frequency)
    }

    public func removeBackgroundZone(_ zone: ClosedRange<Double>) {
        undoable("Remove Background Zone") {
            historySettings.backgroundZones.removeAll { $0 == zone }
        }
    }

    public func clearBackgroundZones() {
        undoable("Clear Background Zones") {
            historySettings.backgroundZones.removeAll()
        }
    }

    /// Replaces the zones inside the current span with the quietest steady
    /// segments of the lines on screen. Returns how many were found.
    @discardableResult
    public func pickQuietZones(count: Int = 4) -> Int {
        guard let span = displayHistory.newest?.span else { return 0 }
        let lines = sampledLinesOnScreen().map(\.line).filter { $0.span == span }
        let found = BackgroundZones.quiet(lines: lines, span: span, count: count)
        guard !found.isEmpty else { return 0 }
        var zones = historySettings.backgroundZones.filter { !$0.overlaps(span) }
        zones += found
        undoable("Pick Quiet Zones") {
            historySettings.backgroundZones = zones.sorted { $0.lowerBound < $1.lowerBound }
            historySettings.useBackgroundZones = true
        }
        return found.count
    }

    // MARK: Sweep tracking

    /// Measures a sweep in a box from the display history (works after the
    /// raw signal has left the IQ buffer). Sets `sweepTrack`.
    public func trackSweep(_ region: WaterfallRegion) async {
        var lines: [HistoryLine] = []
        for number in region.lines { if let line = displayHistory.line(number: number) { lines.append(line) } }
        let profile = receiver?.profile
        let settings = displayedSettings
        let antenna = activeAntenna
        let band = region.frequency
        let result = await Task.detached(priority: .userInitiated) {
            DisplaySweepTrack.rows(lines: lines, band: band, receiver: profile, settings: settings, antenna: antenna)
        }.value
        sweepTrack = SweepTrackResult(region: region, rows: result.rows, notes: result.notes)
    }

    // MARK: Background statistics and surveys

    /// Statistics of up to `seconds` of display history at the current
    /// span, computed off the main thread.
    public func backgroundStatistics(seconds: Double? = nil, occupancyThresholdDB: Float = 6) async -> BackgroundStatistics? {
        let rate = max(waterfall.rowsPerSecond, 0.1)
        let limit = seconds.map { max(Int($0 * rate), 2) } ?? displayHistory.count
        let lines = displayHistory.newestFirst(limit: limit)
        let zones = activeBackgroundZones
        return await Task.detached(priority: .userInitiated) {
            BackgroundStatistics(lines: lines, zones: zones, occupancyThresholdDB: occupancyThresholdDB)
        }.value
    }

    /// dBFS to dBm offset, when a level calibration applies and the gain is
    /// fixed. With a level calibration from Receiver > Calibration the level
    /// is referred to the antenna terminals (through the signal chain);
    /// otherwise the receiver profile's older amplitude calibration is used.
    public var levelCalibrationOffset: Double? {
        guard receiver != nil, let center = displayHistory.newest?.centerFrequency else { return nil }
        return calibratedLevelOffset(atHz: center)
    }

    /// A survey from statistics (and amplitude statistics of a band, if
    /// any), labelled with the profiles but no serial number or location.
    public func makeSurvey(name: String, statistics: BackgroundStatistics,
                           amplitude: BackgroundSurvey.AmplitudeSummary? = nil) -> BackgroundSurvey {
        let offset = levelCalibrationOffset
        var gain: String?
        if let settings = displayedSettings {
            switch settings.gain {
            case .agc: gain = "AGC"
            case .fixed(let dB): gain = String(format: "fixed %.0f dB", dB)
            }
        }
        return BackgroundSurvey(name: name, statistics: statistics, unit: offset == nil ? "dBFS" : calibratedLevelUnit,
                                unitOffsetDB: offset ?? 0, receiverModel: receiver?.profile.model ?? receiver?.profile.name,
                                antennaName: activeAntenna?.name, gain: gain, amplitude: amplitude)
    }
}
#endif
