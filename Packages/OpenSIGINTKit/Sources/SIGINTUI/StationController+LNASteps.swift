// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSDRplay

/// One RSPduo LNA state and how much gain it takes away.
public struct LNAStep: Identifiable, Equatable, Sendable {
    public var state: Int
    /// Gain reduction from state 0, dB.
    public var reductionDB: Double
    /// True when a guided level calibration measured it at this frequency;
    /// false for the nominal figure from SDRplay's table.
    public var measured: Bool
    public var id: Int { state }

    /// Short, with the direction in words: "0: full gain", "3: 18 dB
    /// less gain". (A minus sign beside "less" reads as more gain.) Whether
    /// the figure is nominal or measured goes in the tooltip.
    public var title: String {
        if reductionDB < 0.5 { return "\(state): full gain" }
        return String(format: "%d: %.0f dB less gain", state, reductionDB)
    }
}

extension StationController {
    /// The LNA states that exist for `channel` at its frequency and input,
    /// with their gain reduction: measured where a guided level calibration
    /// covers both that state and state 0 here, nominal otherwise. Empty
    /// for receivers without LNA states.
    public func lnaSteps(forChannel channel: Int) -> [LNAStep] {
        guard hasLNAStates, let settings = settings(forChannel: channel) else { return [] }
        let frequency = settings.centerFrequencyHz
        let nominal = RSPduoGainSteps.gainReductionDB(atHz: frequency, hiZ: Self.isHiZ(settings))
        let reference = channel == displayedChannel ? measuredFullScale(settings: settings, state: 0) : nil
        return nominal.enumerated().map { state, dB in
            if let reference, let here = measuredFullScale(settings: settings, state: state) {
                return LNAStep(state: state, reductionDB: max(here - reference, 0), measured: true)
            }
            return LNAStep(state: state, reductionDB: dB, measured: false)
        }
    }

    nonisolated static func isHiZ(_ settings: ReceiverSettings) -> Bool {
        settings.inputName?.contains("Hi-Z") == true
    }

    /// dBm for full scale at the settings' frequency from the best level
    /// calibration made with LNA state `state`, if one covers it.
    private func measuredFullScale(settings: ReceiverSettings, state: Int) -> Double? {
        guard let profile = receiver?.profile else { return nil }
        var withState = settings
        var options = withState.driverOptions ?? [:]
        options[SDRplayConfiguration.Option.lnaState] = Double(state)
        withState.driverOptions = options
        guard let conditions = CalibrationConditions(receiverID: profile.id, chainID: activeChain?.id, settings: withState) else { return nil }
        let frequency = settings.centerFrequencyHz
        let covering = levelCalibrations.filter { calibration in
            guard calibration.applies(to: conditions),
                  let low = calibration.fullScaleDBm.map(\.frequencyHz).min(),
                  let high = calibration.fullScaleDBm.map(\.frequencyHz).max() else { return false }
            return low <= frequency && frequency <= high
        }
        let best = covering.max { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return (a.date ?? .distantPast) < (b.date ?? .distantPast)
        }
        return best?.fullScaleDBm(atHz: frequency)
    }

    /// Lowers any LNA state that does not exist at its channel's frequency
    /// and input (fewer states below 60 MHz, fewer still on Hi-Z) to the
    /// highest that does, before the settings go to the receiver.
    func clampLNAStates() {
        guard hasLNAStates else { return }
        for channel in channelSettings.indices {
            let settings = channelSettings[channel]
            guard let state = settings.driverOptions?[SDRplayConfiguration.Option.lnaState] else { continue }
            let count = RSPduoGainSteps.gainReductionDB(atHz: settings.centerFrequencyHz, hiZ: Self.isHiZ(settings)).count
            guard Int(state) > count - 1 else { continue }
            channelSettings[channel].driverOptions?[SDRplayConfiguration.Option.lnaState] = Double(count - 1)
            log("LNA state \(Int(state)) does not exist here; set to \(count - 1), the most it goes.")
        }
    }
}
#endif
