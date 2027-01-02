// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Guided level calibration and passband measurement. A CW source of known
// level (a tinySA Ultra+ in signal generator mode, say) is wired straight
// to the receiver input. For each frequency the user sets the source and
// clicks Measure; the app then steps the RSPduo through its LNA states by
// itself, reading the tone each time, and at the end saves one level
// calibration per LNA state. The passband run keeps the tone still and
// retunes so it falls at offsets across the sampled band.
#if canImport(Observation)
import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTProfiles

/// Where a guided calibration has got to, for the Levels tab.
public struct GuidedRunStatus: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case level, passband }

    public var kind: Kind
    /// Index of the frequency the user is asked to set (level runs).
    public var frequencyIndex: Int
    public var frequencyCount: Int
    /// What to do now, or what happened.
    public var message: String
    /// True while the app waits for the user to set the source and click Measure.
    public var waitingForUser: Bool
    public var measuring: Bool
    public var finished: Bool
    public var readings: [GuidedReading]
    /// Passband runs: relative offset (fraction of the sample rate) and tone dBFS.
    public var passbandPoints: [FrequencyPoint]
    /// The source frequency and level the user should set now.
    public var sourceFrequencyHz: Double?
    public var sourceDBm: Double?
}

extension StationController {
    /// Driver option for the RSPduo LNA state.
    nonisolated static let lnaStateOption = "sdrplay.lnaState"

    /// True if the open receiver has RSPduo-style LNA states.
    public var hasLNAStates: Bool {
        receiver?.profile.id == ReceiverProfile.rspduo.id
    }

    /// LNA states that exist at a frequency on the displayed input.
    public func lnaStates(atHz frequency: Double) -> [Int] {
        guard hasLNAStates else { return [] }
        let hiZ = displayedSettings?.inputName?.contains("Hi-Z") == true
        return RSPduoGainSteps.states(atHz: frequency, hiZ: hiZ)
    }

    // MARK: Level table

    /// Starts a guided level calibration. Needs a receiver streaming at a
    /// fixed gain (the IF gain reduction for the RSPduo).
    public func startGuidedLevelCalibration(_ plan: GuidedLevelPlan) {
        selfTest.stop(reason: "a guided calibration was started.")
        signalCheck.cancel()
        guard receiver != nil, let settings = displayedSettings else {
            errorMessage = "Start the receiver first."
            return
        }
        guard case .fixed = settings.gain else {
            errorMessage = "Turn AGC off and set a fixed gain: a level calibration holds only for fixed gain."
            return
        }
        guard !plan.frequenciesHz.isEmpty else {
            errorMessage = "Add at least one frequency."
            return
        }
        cancelGuidedRun(restore: false)
        guidedPlan = plan
        guidedRestore = settings
        guidedRun = GuidedRunStatus(kind: .level, frequencyIndex: 0, frequencyCount: plan.frequenciesHz.count, message: "",
                                    waitingForUser: true, measuring: false, finished: false, readings: [], passbandPoints: [],
                                    sourceFrequencyHz: nil, sourceDBm: plan.sourceDBm)
        promptForLevelStep()
        log("Guided level calibration started: \(plan.frequenciesHz.count) frequencies, \(plan.source.name)")
    }

    private func promptForLevelStep() {
        guard var run = guidedRun, let plan = guidedPlan, run.frequencyIndex < plan.frequenciesHz.count else { return }
        let f = plan.frequenciesHz[run.frequencyIndex]
        run.sourceFrequencyHz = f
        run.waitingForUser = true
        run.measuring = false
        let states = lnaStates(atHz: f).filter { plan.lnaStates.isEmpty || plan.lnaStates.contains($0) }
        let stepping = states.isEmpty ? "" : " The app then steps through LNA states \(states.map(String.init).joined(separator: ", ")) by itself."
        run.message = String(format: "Step %d of %d: set the source to %@ at %.1f dBm, output on, then click Measure.%@",
                             run.frequencyIndex + 1, plan.frequenciesHz.count, FrequencyFormatting.string(hertz: f), plan.sourceDBm, stepping)
        guidedRun = run
    }

    /// Reads the current step (all its LNA states), then moves on.
    public func measureGuidedStep() {
        guard let run = guidedRun, run.waitingForUser, !run.measuring else { return }
        switch run.kind {
        case .level: measureLevelStep()
        case .passband: measurePassband()
        }
    }

    /// Skips the current frequency (for a source that cannot reach it).
    public func skipGuidedStep() {
        guard var run = guidedRun, run.kind == .level, run.waitingForUser else { return }
        run.frequencyIndex += 1
        guidedRun = run
        if run.frequencyIndex >= run.frequencyCount { finishLevelRun() } else { promptForLevelStep() }
    }

    private func measureLevelStep() {
        guard var run = guidedRun, let plan = guidedPlan, let base = guidedRestore else { return }
        let f = plan.frequenciesHz[run.frequencyIndex]
        let states = lnaStates(atHz: f).filter { plan.lnaStates.isEmpty || plan.lnaStates.contains($0) }
        run.waitingForUser = false
        run.measuring = true
        run.message = "Measuring at \(FrequencyFormatting.string(hertz: f))…"
        guidedRun = run
        guidedTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let center = f - plan.toneOffsetFraction * base.sampleRate
            var readings: [GuidedReading] = []
            for state in (states.isEmpty ? [nil] : states.map { Optional($0) }) {
                if Task.isCancelled { return }
                self.tuneForGuided(centerHz: center, lnaState: state)
                if let state { self.setGuidedMessage("Measuring at \(FrequencyFormatting.string(hertz: f)), LNA state \(state)…") }
                let reading = await self.readTone(atHz: f, centerHz: center)
                if Task.isCancelled { return }
                if let reading {
                    var problem = GuidedReading.problem(readingDBFS: reading.powerDBFS, snrDB: reading.snrDB)
                    if self.overloaded { problem = "The receiver reported an overload" }
                    if abs(reading.peakHz - f) > max(base.sampleRate / 200, 2_000) {
                        problem = String(format: "Strongest signal is at %@, not at the source frequency: check the source", FrequencyFormatting.string(hertz: reading.peakHz))
                    }
                    readings.append(GuidedReading(frequencyHz: f, lnaState: state, readingDBFS: reading.powerDBFS,
                                                  snrDB: reading.snrDB, problem: problem))
                } else {
                    readings.append(GuidedReading(frequencyHz: f, lnaState: state, readingDBFS: 0, snrDB: 0,
                                                  problem: "No spectrum came in: is the receiver running?"))
                }
            }
            guard var run = self.guidedRun else { return }
            run.readings += readings
            run.frequencyIndex += 1
            run.measuring = false
            self.guidedRun = run
            if run.frequencyIndex >= run.frequencyCount { self.finishLevelRun() } else { self.promptForLevelStep() }
        }
    }

    private func finishLevelRun() {
        guard var run = guidedRun, let plan = guidedPlan, let base = guidedRestore, let profile = receiver?.profile else { return }
        restoreAfterGuided()
        guard let conditions = CalibrationConditions(receiverID: profile.id, chainID: nil, settings: base) else { return }
        let calibrations = plan.calibrations(from: run.readings, base: conditions, lnaOption: Self.lnaStateOption)
        receivers.updateOpen { file in
            for calibration in calibrations { file.levelCalibrations.keep(calibration) }
        }
        refreshCalibration()
        let bad = run.readings.filter { $0.problem != nil }.count
        run.finished = true
        run.waitingForUser = false
        run.measuring = false
        run.sourceFrequencyHz = nil
        run.message = calibrations.isEmpty
            ? "No usable readings, so nothing was saved. Check the cabling and the source level."
            : "Saved \(calibrations.count) level calibration\(calibrations.count == 1 ? "" : "s") for \(plan.unitName)"
                + (bad > 0 ? " (\(bad) reading\(bad == 1 ? "" : "s") left out; see the table)." : ".")
                + " Turn the source off before connecting the antenna again."
        guidedRun = run
        guidedPlan = nil
        log("Guided level calibration finished: \(calibrations.count) saved")
    }

    // MARK: Passband

    /// Starts a passband measurement: the source stays at `frequencyHz` and
    /// the app retunes so the tone visits offsets across the band.
    public func startPassbandMeasurement(frequencyHz: Double, sourceDBm: Double) {
        selfTest.stop(reason: "a guided calibration was started.")
        signalCheck.cancel()
        guard receiver != nil, let settings = displayedSettings else {
            errorMessage = "Start the receiver first."
            return
        }
        cancelGuidedRun(restore: false)
        guidedRestore = settings
        guidedRun = GuidedRunStatus(kind: .passband, frequencyIndex: 0, frequencyCount: 1,
                                    message: String(format: "Set the source to %@ at %.1f dBm, output on, then click Measure. The app moves the tuning %d times; it takes about a minute.",
                                                    FrequencyFormatting.string(hertz: frequencyHz), sourceDBm, PassbandResponse.defaultOffsets.count),
                                    waitingForUser: true, measuring: false, finished: false, readings: [], passbandPoints: [],
                                    sourceFrequencyHz: frequencyHz, sourceDBm: sourceDBm)
    }

    private func measurePassband() {
        guard var run = guidedRun, let f = run.sourceFrequencyHz, let base = guidedRestore else { return }
        run.waitingForUser = false
        run.measuring = true
        guidedRun = run
        guidedTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var points: [(offsetFraction: Double, dBFS: Double)] = []
            for (index, offset) in PassbandResponse.defaultOffsets.enumerated() {
                if Task.isCancelled { return }
                let center = f - offset * base.sampleRate
                self.tuneForGuided(centerHz: center, lnaState: nil)
                self.setGuidedMessage(String(format: "Measuring offset %+.0f %% of the band (%d of %d)…", offset * 100, index + 1,
                                             PassbandResponse.defaultOffsets.count))
                if let reading = await self.readTone(atHz: f, centerHz: center), reading.snrDB >= 10 {
                    points.append((offset, reading.powerDBFS))
                    if var run = self.guidedRun {
                        run.passbandPoints.append(FrequencyPoint(frequencyHz: offset, value: reading.powerDBFS))
                        self.guidedRun = run
                    }
                }
            }
            self.finishPassband(points: points, frequencyHz: f, settings: base)
        }
    }

    private func finishPassband(points: [(offsetFraction: Double, dBFS: Double)], frequencyHz: Double, settings: ReceiverSettings) {
        guard var run = guidedRun, let profile = receiver?.profile else { return }
        restoreAfterGuided()
        run.measuring = false
        run.finished = true
        run.sourceFrequencyHz = nil
        if let response = PassbandResponse.from(readings: points, receiverID: profile.id, inputName: settings.inputName,
                                                sampleRate: settings.sampleRate, bandwidthKHz: Self.ifBandwidthKHz(settings),
                                                unitName: calibrationUnitName, measuredAtHz: frequencyHz) {
            receivers.updateOpen { $0.passbandResponses.keep(response) }
            refreshCalibration()
            let usable = response.usableFraction().map { String(format: " Flat within 1 dB over %.0f %% of the band.", $0 * 100) } ?? ""
            run.message = String(format: "Saved the passband shape for %g MS/s.", settings.sampleRate / 1e6) + usable + " Turn the source off."
        } else {
            run.message = "Not enough clean readings near the centre, so nothing was saved. Check the source and its level."
        }
        guidedRun = run
        log("Passband measurement finished")
    }

    public func deletePassbandResponse(id: UUID) {
        receivers.updateOpen { $0.passbandResponses.removeAll { $0.id == id } }
        refreshCalibration()
    }

    // MARK: Shared

    /// Stops a guided run and puts the receiver settings back.
    public func cancelGuidedRun(restore: Bool = true) {
        guidedTask?.cancel()
        guidedTask = nil
        if restore, guidedRun?.finished == false { restoreAfterGuided() }
        guidedRun = nil
        guidedPlan = nil
    }

    /// Clears a finished run's report.
    public func dismissGuidedRun() {
        guard guidedRun?.finished == true else { return }
        guidedRun = nil
    }

    private func restoreAfterGuided() {
        guard let saved = guidedRestore, channelSettings.indices.contains(displayedChannel) else { return }
        channelSettings[displayedChannel] = saved
        applyReceiverSettings()
        guidedRestore = nil
    }

    private func setGuidedMessage(_ text: String) {
        guard var run = guidedRun else { return }
        run.message = text
        guidedRun = run
    }

    private func tuneForGuided(centerHz: Double, lnaState: Int?) {
        guard channelSettings.indices.contains(displayedChannel) else { return }
        channelSettings[displayedChannel].centerFrequencyHz = centerHz
        if let lnaState {
            var options = channelSettings[displayedChannel].driverOptions ?? [:]
            options[Self.lnaStateOption] = Double(lnaState)
            channelSettings[displayedChannel].driverOptions = options
        }
        applyReceiverSettings()
    }

    /// Waits for spectra from the new tuning, lets the average settle, and
    /// averages a dozen tone readings (in power).
    private func readTone(atHz toneHz: Double, centerHz: Double) async -> ToneMeasurement.Result? {
        // Wait for lines from the new centre (up to 3 s).
        var waited = 0
        while (captureCenter.map { abs($0 - centerHz) > 1 } ?? true) && waited < 60 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
            if Task.isCancelled { return nil }
        }
        try? await Task.sleep(nanoseconds: 600_000_000) // settle: gain change and spectrum average
        let enbw = waterfall.window.enbwBins(size: waterfall.fftSize)
        var results: [ToneMeasurement.Result] = []
        for _ in 0..<12 {
            if Task.isCancelled { return nil }
            if let center = captureCenter, captureRate > 0,
               let result = ToneMeasurement.measure(powerDB: spectrum, centerHz: center, sampleRate: captureRate, toneHz: toneHz,
                                                    enbwBins: enbw, searchHz: min(20e3, captureRate / 50)) {
                results.append(result)
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        guard var mean = results.first else { return nil }
        let n = Double(results.count)
        mean.powerDBFS = 10 * Foundation.log10(results.map { Foundation.pow(10, $0.powerDBFS / 10) }.reduce(0, +) / n)
        mean.snrDB = results.map(\.snrDB).reduce(0, +) / n
        return mean
    }
}
#endif
