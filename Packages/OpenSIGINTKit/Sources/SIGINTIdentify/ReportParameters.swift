// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

public extension SignalReport {
    /// The report's value for a signature parameter, with its uncertainty,
    /// or the reason it is not available. Signed quantities (sweep and
    /// chirp slopes) are returned as magnitudes, because signal guides
    /// quote them that way.
    func parameter(_ p: SignatureParameter) -> Parameter {
        switch p {
        case .centerFrequency: return centerFrequency
        case .bandwidth3dB: return bandwidth?.minus3dB ?? .notMeasured(reason: noBandwidthReason)
        case .bandwidth26dB: return bandwidth?.minus26dB ?? .notMeasured(reason: noBandwidthReason)
        case .occupiedBandwidth: return bandwidth?.occupied99 ?? .notMeasured(reason: noBandwidthReason)
        case .sweepSpan: return magnitude(sweep?.span) ?? .notMeasured(reason: noSweepReason)
        case .sweepRate: return magnitude(sweep?.rate) ?? .notMeasured(reason: noSweepReason)
        case .sweepRepetitionFrequency: return sweep?.repetitionFrequency ?? .notMeasured(reason: noSweepReason)
        case .pulseWidth: return pulses?.pulseWidth ?? .notMeasured(reason: noPulseReason)
        case .pri: return pulses?.pri.meanPRI ?? .notMeasured(reason: noPulseReason)
        case .prf: return pulses?.pri.meanPRF ?? .notMeasured(reason: noPulseReason)
        case .dutyCycle: return pulses?.pri.dutyCycle ?? .notMeasured(reason: noPulseReason)
        case .intrapulseChirpRate: return magnitude(pulses?.intrapulseChirpRate) ?? .notMeasured(reason: noPulseReason)
        case .scanPeriod: return scan?.period ?? .notMeasured(reason: "no scan analysis for this emission")
        }
    }

    private var noBandwidthReason: String { "no bandwidth measurement for this \(family.rawValue) emission" }
    private var noSweepReason: String { "not a swept emission (classified \(family.rawValue))" }
    private var noPulseReason: String { "not a pulsed emission (classified \(family.rawValue))" }

    private func magnitude(_ p: Parameter?) -> Parameter? {
        guard let p else { return nil }
        guard var v = p.value else { return p }
        v.value = abs(v.value)
        return .measured(v)
    }
}
