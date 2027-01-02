// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTOperations
import SIGINTProfiles
import SIGINTScan

#if canImport(Observation)
// Automatic scans run in `ScanRunner` (SIGINTOperations). Here is what the
// views use of it, and what it asks for.

extension StationController {
    // MARK: For the views

    /// What the scan is doing (idle when none is running).
    public var scanStatus: ScanStatus { scanning.status }
    /// The running (or last) scan's stitched results, for the scan window.
    public var scanDisplay: ScanDisplay? { scanning.display }
    /// The scan plan and saved scan results.
    public var scans: ScanStore { scanning.store }

    /// Stops the scan and tunes to a hit.
    public func tune(toScanHit hit: ScanHit) {
        scanning.stop(reason: "Stopped to look at a carrier.", returnToStart: false)
        tune(to: hit.centerHz)
        if audio.enabled { setVFOInTunedSpan(hit.centerHz) }
    }

    /// Saves the stitched scan as a background survey, so the survey tools
    /// can compare it with other places and times.
    @discardableResult
    public func saveScanAsBackgroundSurvey(name: String) -> BackgroundSurvey? {
        guard let display = scanDisplay, !display.frequencies.isEmpty else { return nil }
        let conditions = scanConditions
        let survey = BackgroundSurvey(name: name, scan: display, receiverModel: conditions.receiverModel,
                                      antennaName: conditions.antennaName, gain: conditions.gain,
                                      duration: scanStatus.started.map { Date().timeIntervalSince($0) } ?? 0,
                                      lines: scanning.survey?.visits ?? 0)
        backgroundSurveys.add(survey)
        return survey
    }
}

// MARK: - What it asks for

extension StationController: ScanStation {
    package var canScan: Bool { receiver != nil }

    package var scanTunableRange: ClosedRange<Double>? {
        guard let profile = activeProfile, let low = profile.frequencyRanges.map(\.lowerHz).min(),
              let high = profile.frequencyRanges.map(\.upperHz).max(), high > low else { return nil }
        return low ... high
    }

    package var scanConditions: ScanConditions {
        let rate = displayedSettings?.sampleRate ?? captureRate
        return ScanConditions(
            centerHz: displayedSettings?.centerFrequencyHz, resolutionHz: rate / Double(max(waterfall.fftSize, 1)),
            measurement: ScanMeasurementContext(
                independence: ScanMeasurementContext.independence(averaging: Double(waterfall.averaging)),
                referencePPM: activeProfile?.referenceStandardUncertaintyPPM ?? 0,
                windowENBWBins: waterfall.window.enbwBins(size: waterfall.fftSize)),
            receiverModel: receiver?.profile.model ?? receiver?.profile.name, antennaName: activeAntenna?.name,
            gain: scanGainDescription)
    }

    private var scanGainDescription: String? {
        guard let settings = displayedSettings else { return nil }
        switch settings.gain {
        case .agc: return "AGC"
        case .fixed(let dB): return String(format: "fixed %.0f dB", dB)
        }
    }

    package func prepareForScan() {
        selfTest.stop(reason: "a scan was started.")
        signalCheck.cancel()
    }

    package func tuneScanStep(to frequency: Double) {
        guard channelSettings.indices.contains(displayedChannel) else { return }
        channelSettings[displayedChannel].centerFrequencyHz = frequency
        applyReceiverSettings()
    }

    package var measuresCarriers: Bool { historySettings.inventoryEnabled }

    package var measuredCarriers: [ClosedRange<Double>] { carriers.filter { carrierInfo[$0.id]?.estimate != nil }.map(\.frequency) }

    /// dBFS to dBm offset at a frequency, when a level calibration applies
    /// and the gain is fixed: referred to the antenna terminals through the
    /// signal chain when there is a Calibration-menu level calibration,
    /// otherwise the receiver profile's amplitude calibration.
    package func scanLevelOffset(atHz frequency: Double) -> Double? {
        guard receiver != nil else { return nil }
        return calibratedLevelOffset(atHz: frequency)
    }

    /// The nearest point in the receiver's profile.
    package func scanNoiseFigure(atHz frequency: Double) -> Double? {
        activeProfile?.noiseFigureDB.min { abs($0.frequencyHz - frequency) < abs($1.frequencyHz - frequency) }?.value
    }
}
#endif

extension BackgroundSurvey {
    /// A survey from a scan's stitched statistics (levels already in `scan.unit`).
    public init(name: String, scan: ScanDisplay, receiverModel: String?, antennaName: String?, gain: String?, duration: Double,
                lines: Int, date: Date = Date()) {
        id = UUID()
        self.name = name
        self.date = date
        centerFrequency = (scan.span.lowerBound + scan.span.upperBound) / 2
        spanLow = scan.span.lowerBound
        spanHigh = scan.span.upperBound
        let step = max(1, Int((Double(scan.frequencies.count) / Double(Self.maximumColumns)).rounded(.up)))
        let picks = Array(stride(from: 0, to: scan.frequencies.count, by: step))
        frequencies = picks.map { scan.frequencies[$0] }
        median = picks.map { scan.median[$0] }
        percentile10 = picks.map { scan.percentile10[$0] }
        percentile90 = picks.map { scan.percentile90[$0] }
        occupancy = picks.map { scan.occupancy[$0].isFinite ? scan.occupancy[$0] : 0 }
        let floors = scan.floor.filter(\.isFinite).sorted()
        noiseFloorDB = floors.isEmpty ? .nan : floors[floors.count / 2]
        floorSpreadDB = floors.isEmpty ? 0
            : floors[min(Int(0.9 * Double(floors.count)), floors.count - 1)] - floors[Int(0.1 * Double(floors.count))]
        floorDriftDBPerHour = nil
        occupancyThresholdDB = Float(scan.occupancyThresholdDB)
        self.duration = duration
        lineCount = lines
        unit = scan.unit
        unitOffsetDB = scan.unitOffsetDB
        self.receiverModel = receiverModel
        self.antennaName = antennaName
        self.gain = gain
        amplitude = nil
        notes = "From an automatic scan: levels are medians over visits, the spread is across frequency."
    }
}
