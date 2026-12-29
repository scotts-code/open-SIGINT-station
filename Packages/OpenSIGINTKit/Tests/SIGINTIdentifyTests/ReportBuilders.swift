// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTMeasure

/// Hand-built measurement reports for matcher tests.
enum Reports {
    static func hz(_ v: Double, _ u: Double, bound: MeasurementBound = .estimate) -> Parameter {
        .measured(MeasuredValue(v, uncertainty: u, unit: .hertz, bound: bound))
    }

    static let notMeasured = Parameter.notMeasured(reason: "test: not measured")

    static func swept(id: Int = 1, center: Double, centerU: Double = 50, span: Double, spanU: Double,
                      repetition: Double, repetitionU: Double, shape: SweepShape = .sawtooth) -> SignalReport {
        let sweep = SweepAnalysis(
            shape: shape,
            rate: .measured(MeasuredValue(span * repetition, uncertainty: span * repetition * 0.01, unit: .hertzPerSecond)),
            start: hz(center - span / 2, spanU / 2), stop: hz(center + span / 2, spanU / 2), span: hz(span, spanU),
            repetitionInterval: .measured(MeasuredValue(1 / repetition, uncertainty: repetitionU / (repetition * repetition), unit: .seconds)),
            repetitionFrequency: hz(repetition, repetitionU), sweeps: 20, explanation: "test sweep")
        return SignalReport(id: id, family: .swept, familyReason: "test", firstSeen: 0, lastSeen: 1,
                            centerFrequency: hz(center, centerU), power: notMeasured, snr: notMeasured, sweep: sweep)
    }

    static func continuous(id: Int = 1, center: Double, centerU: Double, occupied: Double? = nil, occupiedU: Double = 1) -> SignalReport {
        var bw: BandwidthMeasurement?
        if let occupied {
            bw = BandwidthMeasurement(minus3dB: notMeasured, minus26dB: notMeasured, occupied99: hz(occupied, occupiedU),
                                      centroid: hz(center, centerU), peakSNRDB: 20)
        }
        return SignalReport(id: id, family: .continuous, familyReason: "test", firstSeen: 0, lastSeen: 1,
                            centerFrequency: hz(center, centerU), bandwidth: bw, power: notMeasured, snr: notMeasured)
    }

    static func pulsed(id: Int = 1, center: Double, centerU: Double = 50, prf: Double, prfU: Double,
                       pulseWidth: Double, pulseWidthU: Double, occupied: Double? = nil, occupiedU: Double = 100) -> SignalReport {
        let pri = PRIAnalysis(
            pattern: .constant, pulseCount: 40, missedPulses: 0, silences: 0, outliers: 0,
            meanPRI: .measured(MeasuredValue(1 / prf, uncertainty: prfU / (prf * prf), unit: .seconds)),
            meanPRF: hz(prf, prfU), jitterPercent: notMeasured, staggerLevels: [], framePeriod: notMeasured, dwells: [],
            slideRate: notMeasured, dutyCycle: notMeasured, explanation: "test PRI")
        let train = PulseTrainReport(pulseCount: 40,
                                     pulseWidth: .measured(MeasuredValue(pulseWidth, uncertainty: pulseWidthU, unit: .seconds)),
                                     riseTime: notMeasured, amplitude: notMeasured, intrapulseChirpRate: notMeasured,
                                     pulseToPulseFrequencySpread: notMeasured, pri: pri, groupingBasis: "test")
        var bw: BandwidthMeasurement?
        if let occupied {
            bw = BandwidthMeasurement(minus3dB: notMeasured, minus26dB: notMeasured, occupied99: hz(occupied, occupiedU),
                                      centroid: hz(center, centerU), peakSNRDB: 20)
        }
        return SignalReport(id: id, family: .pulsed, familyReason: "test", firstSeen: 0, lastSeen: 1,
                            centerFrequency: hz(center, centerU), bandwidth: bw, power: notMeasured, snr: notMeasured,
                            pulses: train)
    }
}
