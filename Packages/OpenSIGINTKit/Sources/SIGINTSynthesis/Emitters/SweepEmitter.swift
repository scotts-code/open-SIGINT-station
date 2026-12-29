// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A continuous frequency sweep: an FMCW or over-the-horizon radar, or an
/// ionosonde-like chirp sounder.
///
/// A sawtooth sweeps from start to stop in each period and jumps back; a
/// triangle sweeps start to stop in the first half period and back in the
/// second. Phase is continuous throughout.
public struct SweepSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var startOffsetHz: Double
    public var stopOffsetHz: Double
    /// Sweeps per second (for example 43 or 86 Hz for some OTH radars).
    public var repetitionHz: Double
    public var shape: SweepShape?
    public var level: SignalLevel
    public var startTime: Double?
    public var endTime: Double?

    public init(
        id: String, label: String? = nil, startOffsetHz: Double, stopOffsetHz: Double,
        repetitionHz: Double, shape: SweepShape? = nil, level: SignalLevel,
        startTime: Double? = nil, endTime: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.startOffsetHz = startOffsetHz
        self.stopOffsetHz = stopOffsetHz
        self.repetitionHz = repetitionHz
        self.shape = shape
        self.level = level
        self.startTime = startTime
        self.endTime = endTime
    }
}

public enum SweepShape: String, Codable, Sendable {
    case sawtooth
    case triangle
}

extension SweepSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        guard repetitionHz > 0, startOffsetHz != stopOffsetHz else {
            throw SynthError.invalidEmitter(id: id, reason: "a sweep needs a positive repetition rate and different start and stop frequencies")
        }
        // With a receiver passband, a sweep may run past the band: only the
        // part inside the passband is rendered, as the receiver's filter
        // would pass it. Without one it must fit the sample band.
        let passband = context.passbandHalfWidth
        if passband == nil {
            try context.requireInBand(id: id, lowerOffsetHz: startOffsetHz, upperOffsetHz: stopOffsetHz)
        }
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)
        let shape = self.shape ?? .sawtooth
        let period = 1 / repetitionHz
        let span = stopOffsetHz - startOffsetHz
        let rate = shape == .sawtooth ? span / period : span / (period / 2)

        var starts: [Double] = []
        var t = interval.start
        while t < interval.end - 1e-12 {
            starts.append(t)
            t = interval.start + Double(starts.count) * period
        }
        let center = context.centerFrequencyHz
        var truth = EmitterTruth(
            id: id, label: label ?? "sweep", kind: .sweep, family: .swept,
            carrierHz: center + (startOffsetHz + stopOffsetHz) / 2, carrierOffsetHz: (startOffsetHz + stopOffsetHz) / 2,
            bandwidthHz: abs(span), powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.sweep = SweepTruth(
            startHz: center + startOffsetHz, stopHz: center + stopOffsetHz, bandwidthHz: abs(span),
            rateHzPerSecond: rate, repetitionHz: repetitionHz, period: period, shape: shape, sweepStartTimes: starts
        )
        let low = min(startOffsetHz, stopOffsetHz), high = max(startOffsetHz, stopOffsetHz)
        if let passband, low < -passband || high > passband {
            // Observed edges at the filter skirt's 50% amplitude points.
            let skirt = 0.05 * passband
            let seenLow = max(low, -passband + skirt / 2), seenHigh = min(high, passband - skirt / 2)
            guard seenLow < seenHigh else {
                throw SynthError.invalidEmitter(id: id, reason: "the sweep never enters the receiver's passband")
            }
            truth.sweep?.observedLowerHz = center + seenLow
            truth.sweep?.observedUpperHz = center + seenHigh
            truth.sweep?.crossingDuration = (seenHigh - seenLow) / abs(rate)
        }
        let renderer = SweepRenderer(
            sampleRate: context.sampleRate,
            firstSample: context.sample(atOrAfter: interval.start), endSample: context.sample(atOrAfter: interval.end),
            startTime: interval.start, amplitude: amplitude, f0: startOffsetHz, f1: stopOffsetHz, period: period, shape: shape,
            passbandHalfWidth: passband
        )
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

struct SweepRenderer: EmitterRenderer {
    let sampleRate: Double
    let firstSample: Int
    let endSample: Int
    let startTime: Double
    let amplitude: Double
    let f0: Double
    let f1: Double
    let period: Double
    let shape: SweepShape
    /// Half the receiver passband, if any: outside it the sweep is not
    /// rendered, and over its outer 5% the amplitude tapers linearly to 0
    /// (a filter skirt, so the sweep doesn't switch on as a hard step).
    var passbandHalfWidth: Double? = nil

    /// Instantaneous frequency at time tau into the sweep sequence.
    func frequency(at tau: Double) -> Double {
        let u = tau - (tau / period).rounded(.down) * period
        switch shape {
        case .sawtooth:
            return f0 + (f1 - f0) * u / period
        case .triangle:
            let half = period / 2
            return u < half ? f0 + (f1 - f0) * u / half : f1 - (f1 - f0) * (u - half) / half
        }
    }

    /// Amplitude factor of the receiver's passband at a frequency.
    func passbandGain(_ f: Double) -> Double {
        guard let edge = passbandHalfWidth else { return 1 }
        let skirt = 0.05 * edge
        let inside = edge - abs(f)
        if inside <= 0 { return 0 }
        return inside >= skirt ? 1 : inside / skirt
    }

    /// Phase in cycles at time tau into the sweep sequence.
    ///
    /// Within one sawtooth period the instantaneous frequency is
    /// f0 + k tau with k = (f1 - f0) / T, so the phase is f0 tau + k tau^2 / 2;
    /// each whole period adds T (f0 + f1) / 2 cycles, of which only the
    /// fractional part matters. The triangle is two such ramps per period.
    func cycles(at tau: Double) -> Double {
        let periods = (tau / period).rounded(.down)
        let perPeriod = Phase.fraction(period * (f0 + f1) / 2)
        let base = Phase.fraction(perPeriod * periods)
        let u = tau - periods * period
        switch shape {
        case .sawtooth:
            let k = (f1 - f0) / period
            return base + f0 * u + k * u * u / 2
        case .triangle:
            let half = period / 2
            let k = (f1 - f0) / half
            if u < half {
                return base + f0 * u + k * u * u / 2
            }
            let up = half * (f0 + f1) / 2
            let v = u - half
            return base + up + f1 * v - k * v * v / 2
        }
    }

    func add(startSample: Int, re: inout [Double], im: inout [Double]) {
        let lower = max(startSample, firstSample)
        let upper = min(startSample + re.count, endSample)
        guard lower < upper else { return }
        for n in lower..<upper {
            let tau = Double(n) / sampleRate - startTime
            var a = amplitude
            if passbandHalfWidth != nil {
                a *= passbandGain(frequency(at: tau))
                if a == 0 { continue }
            }
            Phase.add(amplitude: a, cycles: cycles(at: tau), at: n - startSample, re: &re, im: &im)
        }
    }
}
