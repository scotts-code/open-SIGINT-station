// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// An unmodulated carrier, optionally switched on and off once.
public struct CWSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    /// Offset from the scene center frequency.
    public var offsetHz: Double
    public var level: SignalLevel
    /// Starting phase in radians (default 0).
    public var phaseRadians: Double?
    /// On time (default: the whole scene).
    public var startTime: Double?
    public var endTime: Double?

    public init(id: String, label: String? = nil, offsetHz: Double, level: SignalLevel, phaseRadians: Double? = nil, startTime: Double? = nil, endTime: Double? = nil) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.phaseRadians = phaseRadians
        self.startTime = startTime
        self.endTime = endTime
    }
}

/// Double-sideband AM with full carrier, modulated by one tone:
/// s(t) = A (1 + m cos(2 pi fm t)) exp(j 2 pi fc t).
public struct AMSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var offsetHz: Double
    /// Carrier power.
    public var level: SignalLevel
    /// Modulation index m, 0 to 1.
    public var modulationIndex: Double
    public var modulatingHz: Double
    public var startTime: Double?
    public var endTime: Double?

    public init(id: String, label: String? = nil, offsetHz: Double, level: SignalLevel, modulationIndex: Double, modulatingHz: Double, startTime: Double? = nil, endTime: Double? = nil) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.modulationIndex = modulationIndex
        self.modulatingHz = modulatingHz
        self.startTime = startTime
        self.endTime = endTime
    }
}

/// FM by one tone:
/// s(t) = A exp(j (2 pi fc t + (deviation / fm) sin(2 pi fm t))).
public struct FMSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var offsetHz: Double
    public var level: SignalLevel
    /// Peak frequency deviation.
    public var deviationHz: Double
    public var modulatingHz: Double
    public var startTime: Double?
    public var endTime: Double?

    public init(id: String, label: String? = nil, offsetHz: Double, level: SignalLevel, deviationHz: Double, modulatingHz: Double, startTime: Double? = nil, endTime: Double? = nil) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.deviationHz = deviationHz
        self.modulatingHz = modulatingHz
        self.startTime = startTime
        self.endTime = endTime
    }
}

// MARK: - Planning

extension CWSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz, upperOffsetHz: offsetHz)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)
        let truth = EmitterTruth(
            id: id, label: label ?? "CW", kind: .cw, family: .continuous,
            carrierHz: context.centerFrequencyHz + offsetHz, carrierOffsetHz: offsetHz, bandwidthHz: 0,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        let renderer = ContinuousRenderer(
            sampleRate: context.sampleRate,
            firstSample: context.sample(atOrAfter: interval.start),
            endSample: context.sample(atOrAfter: interval.end),
            amplitude: amplitude, offsetHz: offsetHz,
            phaseCycles: (phaseRadians ?? 0) / (2 * Double.pi),
            modulation: .none
        )
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

extension AMSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        guard (0...1).contains(modulationIndex) else {
            throw SynthError.invalidEmitter(id: id, reason: "AM modulation index must be between 0 and 1")
        }
        guard modulatingHz > 0 else { throw SynthError.invalidEmitter(id: id, reason: "modulating frequency must be positive") }
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz - modulatingHz, upperOffsetHz: offsetHz + modulatingHz)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)
        var truth = EmitterTruth(
            id: id, label: label ?? "AM", kind: .am, family: .continuous,
            carrierHz: context.centerFrequencyHz + offsetHz, carrierOffsetHz: offsetHz, bandwidthHz: 2 * modulatingHz,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.modulationIndex = modulationIndex
        truth.modulatingHz = modulatingHz
        let renderer = ContinuousRenderer(
            sampleRate: context.sampleRate,
            firstSample: context.sample(atOrAfter: interval.start),
            endSample: context.sample(atOrAfter: interval.end),
            amplitude: amplitude, offsetHz: offsetHz, phaseCycles: 0,
            modulation: .am(index: modulationIndex, modulatingHz: modulatingHz)
        )
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

extension FMSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        guard modulatingHz > 0, deviationHz >= 0 else {
            throw SynthError.invalidEmitter(id: id, reason: "modulating frequency must be positive and deviation not negative")
        }
        // Carson's rule: about 98% of the power lies within 2 (deviation + fm).
        let carson = 2 * (deviationHz + modulatingHz)
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz - carson / 2, upperOffsetHz: offsetHz + carson / 2)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)
        var truth = EmitterTruth(
            id: id, label: label ?? "FM", kind: .fm, family: .continuous,
            carrierHz: context.centerFrequencyHz + offsetHz, carrierOffsetHz: offsetHz, bandwidthHz: carson,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.deviationHz = deviationHz
        truth.modulatingHz = modulatingHz
        let renderer = ContinuousRenderer(
            sampleRate: context.sampleRate,
            firstSample: context.sample(atOrAfter: interval.start),
            endSample: context.sample(atOrAfter: interval.end),
            amplitude: amplitude, offsetHz: offsetHz, phaseCycles: 0,
            modulation: .fm(deviationHz: deviationHz, modulatingHz: modulatingHz)
        )
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

// MARK: - Rendering

struct ContinuousRenderer: EmitterRenderer {
    enum Modulation: Sendable {
        case none
        case am(index: Double, modulatingHz: Double)
        case fm(deviationHz: Double, modulatingHz: Double)
    }

    let sampleRate: Double
    let firstSample: Int
    let endSample: Int
    let amplitude: Double
    let offsetHz: Double
    let phaseCycles: Double
    let modulation: Modulation

    func add(startSample: Int, re: inout [Double], im: inout [Double]) {
        let lower = max(startSample, firstSample)
        let upper = min(startSample + re.count, endSample)
        guard lower < upper else { return }
        for n in lower..<upper {
            let t = Double(n) / sampleRate
            // Carrier cycles, computed as offset * n / fs and reduced before
            // use, so long scenes keep full precision.
            var cycles = phaseCycles + Phase.fraction(offsetHz * Double(n) / sampleRate)
            var envelope = amplitude
            switch modulation {
            case .none:
                break
            case .am(let index, let fm):
                envelope *= 1 + index * Foundation.cos(2 * Double.pi * Phase.fraction(fm * t))
            case .fm(let deviation, let fm):
                cycles += (deviation / fm) * Foundation.sin(2 * Double.pi * Phase.fraction(fm * t)) / (2 * Double.pi)
            }
            Phase.add(amplitude: envelope, cycles: cycles, at: n - startSample, re: &re, im: &im)
        }
    }
}
