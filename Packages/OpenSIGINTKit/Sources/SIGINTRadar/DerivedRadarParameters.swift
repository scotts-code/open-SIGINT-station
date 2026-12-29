// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// One radar characteristic worked out from measured externals, with its
/// uncertainty carried through, and how it was worked out.
public struct DerivedRadarParameter: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var value: Parameter
    /// The formula and the measurements it used, in plain language.
    public var basis: String

    public init(name: String, value: Parameter, basis: String) {
        self.name = name
        self.value = value
        self.basis = basis
    }
}

/// Radar characteristics that follow directly from what a receiver can
/// measure: range figures from PRI and pulse width, beamwidth and rotation
/// from the scan. They are what the radar is built to do, read from the
/// outside; each one names its formula and its inputs.
public enum DerivedRadarParameters {
    /// Meters per second (free space).
    public static let speedOfLight = 299_792_458.0

    public static func compute(for report: SignalReport, kind: RadarEmitterKind,
                               propagationSpeed c: Double = speedOfLight) -> [DerivedRadarParameter] {
        switch kind {
        case .pulsed: return pulsed(report, c: c)
        case .swept: return swept(report, c: c)
        }
    }

    // MARK: Pulsed

    static func pulsed(_ report: SignalReport, c: Double) -> [DerivedRadarParameter] {
        guard let train = report.pulses else { return [] }
        var result: [DerivedRadarParameter] = []
        let pri = train.pri.meanPRI.value
        let pw = train.pulseWidth.value

        // Unambiguous range.
        let patternNote: String
        switch train.pri.pattern {
        case .constant: patternNote = ""
        case .stagger, .dwellSwitch: patternNote = "; the radar combines several PRIs to resolve range beyond this, so it is a guide"
        default: patternNote = "; the PRI is not constant, so this is a guide"
        }
        result.append(DerivedRadarParameter(
            name: "Maximum unambiguous range",
            value: scaled(pri, by: c / 2, unit: .meters, missing: "needs the PRI"),
            basis: "c × mean PRI / 2" + patternNote))

        // Duty cycle (measured with the pulse train).
        result.append(DerivedRadarParameter(name: "Duty cycle", value: train.pri.dutyCycle, basis: "mean pulse width / mean PRI"))

        // Range resolution: pulse compression when the chirp is significant.
        let chirp = train.intrapulseChirpRate.value
        if let pw, let chirp, abs(chirp.value) * pw.value * pw.value >= 5 {
            let bandwidth = abs(chirp.value) * pw.value
            let relative = quadratureSum(chirp.standardUncertainty / max(abs(chirp.value), 1e-30), pw.standardUncertainty / pw.value)
            let resolution = c / (2 * bandwidth)
            result.append(DerivedRadarParameter(
                name: "Range resolution",
                value: .measured(MeasuredValue(resolution, uncertainty: resolution * relative, unit: .meters)),
                basis: String(format: "c / (2 B), pulse compression of the %.3g MHz chirp inside each pulse (time-bandwidth product %.0f)",
                              bandwidth / 1e6, bandwidth * pw.value)))
        } else {
            result.append(DerivedRadarParameter(
                name: "Range resolution",
                value: scaled(pw, by: c / 2, unit: .meters, missing: "needs the pulse width"),
                basis: "c × pulse width / 2, for an uncompressed pulse (no significant chirp measured inside the pulses)"))
        }
        result.append(DerivedRadarParameter(
            name: "Blind range",
            value: scaled(pw, by: c / 2, unit: .meters, missing: "needs the pulse width"),
            basis: "c × pulse width / 2: a monostatic radar can't receive while it transmits"))

        // Scan.
        if let scan = report.scan {
            if let period = scan.period.value {
                if scan.type == .circular || scan.type == .conical {
                    let rpm = 60 / period.value
                    result.append(DerivedRadarParameter(
                        name: scan.type == .circular ? "Rotation rate" : "Conical scan rate",
                        value: .measured(MeasuredValue(rpm, uncertainty: rpm * period.standardUncertainty / period.value, unit: .ratio,
                                                       bound: flipped(period.bound))),
                        basis: "60 / scan period, revolutions per minute"))
                }
                if scan.type == .circular, let illumination = scan.illuminationTime.value {
                    let degrees = 360 * illumination.value / period.value
                    let relative = quadratureSum(illumination.standardUncertainty / illumination.value,
                                                 period.standardUncertainty / period.value)
                    result.append(DerivedRadarParameter(
                        name: "Horizontal beamwidth",
                        value: .measured(MeasuredValue(degrees, uncertainty: degrees * relative, unit: .degrees)),
                        basis: "360° × 3 dB illumination time / scan period; assumes a constant rotation speed and that the station is near the beam's plane"))
                    if let pri {
                        let hits = illumination.value / pri.value
                        result.append(DerivedRadarParameter(
                            name: "Pulses per beam dwell",
                            value: .measured(MeasuredValue(hits, uncertainty: hits * quadratureSum(relative, pri.standardUncertainty / pri.value),
                                                           unit: .count)),
                            basis: "3 dB illumination time / mean PRI: pulses the radar puts on a target each scan"))
                    }
                }
            }
        }
        return result
    }

    // MARK: Swept

    static func swept(_ report: SignalReport, c: Double) -> [DerivedRadarParameter] {
        guard let sweep = report.sweep else { return [] }
        var result: [DerivedRadarParameter] = []
        if let span = sweep.span.value, span.value > 0 {
            let resolution = c / (2 * span.value)
            result.append(DerivedRadarParameter(
                name: "Range resolution",
                value: .measured(MeasuredValue(resolution, uncertainty: resolution * span.standardUncertainty / span.value, unit: .meters,
                                               bound: flipped(span.bound))),
                basis: "c / (2 × sweep span)" + (span.bound == .estimate ? "" : "; the sweep runs past the band, so only a limit")))
        } else {
            result.append(DerivedRadarParameter(name: "Range resolution", value: .notMeasured(reason: sweep.span.reason ?? "needs the sweep span"),
                                                basis: "c / (2 × sweep span)"))
        }
        result.append(DerivedRadarParameter(
            name: "Maximum unambiguous range",
            value: scaled(sweep.repetitionInterval.value, by: c / 2, unit: .meters, missing: sweep.repetitionInterval.reason ?? "needs the sweep repetition"),
            basis: "c × sweep repetition interval / 2, as a group range (for a sky-wave radar the ground range is shorter)"))
        return result
    }

    // MARK: Helpers

    static func scaled(_ value: MeasuredValue?, by factor: Double, unit: ParameterUnit, missing: String) -> Parameter {
        guard let value else { return .notMeasured(reason: missing) }
        return .measured(MeasuredValue(value.value * factor, uncertainty: value.standardUncertainty * factor, unit: unit, bound: value.bound))
    }

    /// A bound on x becomes the opposite bound on 1/x.
    static func flipped(_ bound: MeasurementBound) -> MeasurementBound {
        switch bound {
        case .estimate: return .estimate
        case .atMost: return .atLeast
        case .atLeast: return .atMost
        }
    }
}
