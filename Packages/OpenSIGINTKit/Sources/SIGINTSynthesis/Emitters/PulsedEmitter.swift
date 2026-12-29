// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// A pulsed radar: a train of pulses with a PRI pattern, optional
/// intrapulse modulation and optional scan modulation.
///
/// Pulse shape: the envelope rises and falls linearly. `riseTime` and
/// `fallTime` are 10% to 90% times, so each linear edge lasts 1.25 times as
/// long. TOA is the 50% amplitude point of the leading edge and the pulse
/// width is measured between the 50% amplitude points, as in the
/// requirements' pulse descriptor table. With zero rise and fall times the
/// pulse is rectangular and a sample at time t is on when TOA <= t < TOA + PW.
///
/// The carrier is coherent from pulse to pulse (its phase follows absolute
/// time), as in a coherent pulse-Doppler radar.
public struct PulsedSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var offsetHz: Double
    /// In-pulse power before scan modulation.
    public var level: SignalLevel
    public var pulseWidth: Double
    public var riseTime: Double?
    public var fallTime: Double?
    public var pri: PRIPattern
    /// TOA of the first pulse (default: half the first PRI after the start).
    public var firstPulseTime: Double?
    public var intrapulse: IntrapulseModulation?
    public var scan: ScanSpec?
    public var startTime: Double?
    public var endTime: Double?

    public init(
        id: String, label: String? = nil, offsetHz: Double, level: SignalLevel,
        pulseWidth: Double, riseTime: Double? = nil, fallTime: Double? = nil,
        pri: PRIPattern, firstPulseTime: Double? = nil,
        intrapulse: IntrapulseModulation? = nil, scan: ScanSpec? = nil,
        startTime: Double? = nil, endTime: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.pulseWidth = pulseWidth
        self.riseTime = riseTime
        self.fallTime = fallTime
        self.pri = pri
        self.firstPulseTime = firstPulseTime
        self.intrapulse = intrapulse
        self.scan = scan
        self.startTime = startTime
        self.endTime = endTime
    }
}

/// How the interval between pulses varies.
public enum PRIPattern: Codable, Sendable, Equatable {
    /// Every interval the same.
    case constant(pri: Double)
    /// Each interval drawn uniformly from mean * (1 - fraction) to
    /// mean * (1 + fraction); fraction 0.05 is "5% jitter".
    case jitter(meanPRI: Double, fraction: Double)
    /// Intervals cycle through a list of levels (a stagger of that many
    /// positions); the frame period is their sum.
    case stagger(levels: [Double])
    /// Dwell-and-switch: each dwell repeats one PRI for a number of pulses,
    /// then the next dwell starts; the list repeats.
    case dwellSwitch(dwells: [PRIDwell])
    /// The interval slides linearly from start to end over a number of
    /// pulses, then jumps back to start.
    case sliding(startPRI: Double, endPRI: Double, pulsesPerCycle: Int)

    /// The mean interval over one cycle of the pattern.
    public var meanPRI: Double {
        switch self {
        case .constant(let pri): return pri
        case .jitter(let mean, _): return mean
        case .stagger(let levels): return levels.reduce(0, +) / Double(max(levels.count, 1))
        case .dwellSwitch(let dwells):
            let pulses = dwells.reduce(0) { $0 + $1.pulseCount }
            let time = dwells.reduce(0.0) { $0 + $1.pri * Double($1.pulseCount) }
            return pulses > 0 ? time / Double(pulses) : 0
        case .sliding(let start, let end, _): return (start + end) / 2
        }
    }

    /// The shortest interval the pattern can produce.
    public var minimumPRI: Double {
        switch self {
        case .constant(let pri): return pri
        case .jitter(let mean, let fraction): return mean * (1 - fraction)
        case .stagger(let levels): return levels.min() ?? 0
        case .dwellSwitch(let dwells): return dwells.map(\.pri).min() ?? 0
        case .sliding(let start, let end, _): return min(start, end)
        }
    }

    func validate(id: String) throws {
        func fail(_ reason: String) -> SynthError { .invalidEmitter(id: id, reason: reason) }
        switch self {
        case .constant(let pri):
            guard pri > 0 else { throw fail("PRI must be positive") }
        case .jitter(let mean, let fraction):
            guard mean > 0, (0..<1).contains(fraction) else { throw fail("jitter needs a positive mean PRI and a fraction from 0 to below 1") }
        case .stagger(let levels):
            guard levels.count >= 2, levels.allSatisfy({ $0 > 0 }) else { throw fail("a stagger needs at least two positive PRI levels") }
        case .dwellSwitch(let dwells):
            guard !dwells.isEmpty, dwells.allSatisfy({ $0.pri > 0 && $0.pulseCount > 0 }) else {
                throw fail("dwell-and-switch needs dwells with a positive PRI and pulse count")
            }
        case .sliding(let start, let end, let pulses):
            guard start > 0, end > 0, pulses >= 2 else { throw fail("a sliding PRI needs positive start and end PRIs and at least two pulses per cycle") }
        }
    }

    /// The interval after pulse number `index` (from 0).
    func interval(after index: Int, random: inout SeededRandom) -> Double {
        switch self {
        case .constant(let pri):
            return pri
        case .jitter(let mean, let fraction):
            return mean * (1 + fraction * random.uniform(-1, 1))
        case .stagger(let levels):
            return levels[index % levels.count]
        case .dwellSwitch(let dwells):
            let cycle = dwells.reduce(0) { $0 + $1.pulseCount }
            var position = index % cycle
            for dwell in dwells {
                if position < dwell.pulseCount { return dwell.pri }
                position -= dwell.pulseCount
            }
            return dwells[dwells.count - 1].pri
        case .sliding(let start, let end, let pulses):
            let step = index % pulses
            return start + (end - start) * Double(step) / Double(pulses - 1)
        }
    }

    // Codable as {"type": "constant", "pri": 0.001} and so on.
    private enum CodingKeys: String, CodingKey {
        case type, pri, meanPRI, fraction, levels, dwells, startPRI, endPRI, pulsesPerCycle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "constant": self = .constant(pri: try c.decode(Double.self, forKey: .pri))
        case "jitter": self = .jitter(meanPRI: try c.decode(Double.self, forKey: .meanPRI), fraction: try c.decode(Double.self, forKey: .fraction))
        case "stagger": self = .stagger(levels: try c.decode([Double].self, forKey: .levels))
        case "dwellSwitch": self = .dwellSwitch(dwells: try c.decode([PRIDwell].self, forKey: .dwells))
        case "sliding":
            self = .sliding(
                startPRI: try c.decode(Double.self, forKey: .startPRI),
                endPRI: try c.decode(Double.self, forKey: .endPRI),
                pulsesPerCycle: try c.decode(Int.self, forKey: .pulsesPerCycle)
            )
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown PRI pattern \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .constant(let pri):
            try c.encode("constant", forKey: .type)
            try c.encode(pri, forKey: .pri)
        case .jitter(let mean, let fraction):
            try c.encode("jitter", forKey: .type)
            try c.encode(mean, forKey: .meanPRI)
            try c.encode(fraction, forKey: .fraction)
        case .stagger(let levels):
            try c.encode("stagger", forKey: .type)
            try c.encode(levels, forKey: .levels)
        case .dwellSwitch(let dwells):
            try c.encode("dwellSwitch", forKey: .type)
            try c.encode(dwells, forKey: .dwells)
        case .sliding(let start, let end, let pulses):
            try c.encode("sliding", forKey: .type)
            try c.encode(start, forKey: .startPRI)
            try c.encode(end, forKey: .endPRI)
            try c.encode(pulses, forKey: .pulsesPerCycle)
        }
    }
}

/// One dwell of a dwell-and-switch PRI pattern.
public struct PRIDwell: Codable, Sendable, Equatable {
    public var pri: Double
    public var pulseCount: Int

    public init(pri: Double, pulseCount: Int) {
        self.pri = pri
        self.pulseCount = pulseCount
    }
}

/// Modulation within each pulse (MOP, modulation on pulse).
public enum IntrapulseModulation: Codable, Sendable, Equatable {
    case none
    /// Linear FM chirp across `bandwidthHz`, centered on the carrier;
    /// negative bandwidth chirps downwards.
    case linearFM(bandwidthHz: Double)
    /// Barker-13 binary phase code (0 or pi per chip); chip length PW / 13.
    /// The same as `.phaseCode(PhaseCode(.barker, order: 13))`, kept for
    /// older scene files.
    case barker13
    /// A phase code from `PhaseCode`: Barker, Frank, P1, P2, P3 or P4. The
    /// pulse is split into equal chips, each at its own phase.
    case phaseCode(PhaseCode)
    /// Costas frequency hopping: the pulse is split into `sequence.count`
    /// equal sub-pulses, sub-pulse k at frequency
    /// (sequence[k] - (n - 1) / 2) * frequencyStepHz from the carrier. The
    /// phase runs on across hops (no jumps). Any permutation of 0..<n is
    /// accepted; the truth says whether it is a true Costas array.
    case costas(sequence: [Int], frequencyStepHz: Double)

    /// The 13-chip Barker sequence (R. H. Barker, 1953).
    public static let barker13Chips: [Double] = [1, 1, 1, 1, 1, -1, -1, 1, 1, -1, 1, -1, 1]

    /// The phase code, for both Barker-13 spellings.
    public var phaseCode: PhaseCode? {
        switch self {
        case .barker13: return PhaseCode(.barker, order: 13)
        case .phaseCode(let code): return code
        default: return nil
        }
    }

    /// Chips (phase codes) or hops (Costas) per pulse; nil otherwise.
    public var chipCount: Int? {
        if let code = phaseCode { return code.chipCount }
        if case .costas(let sequence, _) = self { return sequence.count }
        return nil
    }

    /// Short name: "none", "LFM", "Barker-13", "P4 64", "Costas 7".
    public var name: String {
        switch self {
        case .none: return "none"
        case .linearFM: return "LFM"
        case .barker13, .phaseCode: return phaseCode?.name ?? "phase code"
        case .costas(let sequence, _): return "Costas \(sequence.count)"
        }
    }

    /// Span of frequencies the modulation sweeps or hops across, hertz (0
    /// for none and phase codes).
    public var frequencySpanHz: Double {
        switch self {
        case .linearFM(let bandwidth): return abs(bandwidth)
        case .costas(let sequence, let step): return Double(max(sequence.count - 1, 0)) * abs(step)
        default: return 0
        }
    }

    func validate(id: String, pulseWidth: Double, sampleRate: Double) throws {
        func fail(_ reason: String) -> SynthError { .invalidEmitter(id: id, reason: reason) }
        switch self {
        case .phaseCode(let code):
            guard code.isValid else {
                throw fail("\(code.family.displayName) has no code of order \(code.order) (Barker: 2, 3, 4, 5, 7, 11, 13; P2: even N)")
            }
            guard pulseWidth / Double(code.chipCount) * sampleRate >= 1 else {
                throw fail("\(code.name) chips would be shorter than one sample")
            }
        case .costas(let sequence, let step):
            guard sequence.count >= 2, CostasArray.isPermutation(sequence) else {
                throw fail("a Costas sequence must hold each of 0 to n-1 once")
            }
            guard step > 0, pulseWidth / Double(sequence.count) * sampleRate >= 2 else {
                throw fail("Costas needs a positive frequency step and hops of at least two samples")
            }
        default:
            break
        }
    }

    private enum CodingKeys: String, CodingKey { case type, bandwidthHz, family, order, sequence, frequencyStepHz }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "none": self = .none
        case "linearFM": self = .linearFM(bandwidthHz: try c.decode(Double.self, forKey: .bandwidthHz))
        case "barker13": self = .barker13
        case "phaseCode":
            self = .phaseCode(PhaseCode(try c.decode(PhaseCodeFamily.self, forKey: .family), order: try c.decode(Int.self, forKey: .order)))
        case "costas":
            self = .costas(sequence: try c.decode([Int].self, forKey: .sequence), frequencyStepHz: try c.decode(Double.self, forKey: .frequencyStepHz))
        case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown intrapulse modulation \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none: try c.encode("none", forKey: .type)
        case .linearFM(let bandwidth):
            try c.encode("linearFM", forKey: .type)
            try c.encode(bandwidth, forKey: .bandwidthHz)
        case .barker13: try c.encode("barker13", forKey: .type)
        case .phaseCode(let code):
            try c.encode("phaseCode", forKey: .type)
            try c.encode(code.family, forKey: .family)
            try c.encode(code.order, forKey: .order)
        case .costas(let sequence, let step):
            try c.encode("costas", forKey: .type)
            try c.encode(sequence, forKey: .sequence)
            try c.encode(step, forKey: .frequencyStepHz)
        }
    }
}

/// Amplitude modulation of the pulse train by the radar's antenna scan, as
/// seen by a fixed receiver.
public enum ScanSpec: Codable, Sendable, Equatable {
    /// A rotating antenna. The main beam is modeled as a Gaussian in time,
    /// gain(dB) = -12 (dt / illuminationTime)^2, so it is 3 dB down at
    /// +/- illuminationTime / 2 (the usual parabolic-in-dB beam
    /// approximation), floored at `sidelobeLevelDB`. dt is the time from the
    /// nearest beam peak.
    case circular(period: Double, illuminationTime: Double, sidelobeLevelDB: Double, firstPeakTime: Double)
    /// Conical scan: sinusoidal amplitude modulation,
    /// gain(dB) = -(depthDB / 2) (1 - cos(2 pi (t - firstPeakTime) / period)).
    case conical(period: Double, depthDB: Double, firstPeakTime: Double)
    /// A volume scan, as weather radars make: whole rotations at one
    /// elevation after another, then the volume starts again after
    /// `volumeGap` seconds. Each rotation is a circular scan whose main
    /// beam passes the receiver at `bearingFraction` of the way through it,
    /// with an illumination time of beamwidth / 360 of the rotation period;
    /// each cut adds its own `levelDB`, because the receiver sits lower in
    /// the elevation pattern as the beam climbs. Between volumes the gain
    /// stays at the last cut's sidelobe level.
    case elevationCuts(cuts: [ElevationCut], beamwidthDegrees: Double, sidelobeLevelDB: Double,
                       bearingFraction: Double, volumeStartTime: Double, volumeGap: Double)

    /// The rotation period (the first cut's, for elevation cuts) or the
    /// conical modulation period.
    public var period: Double {
        switch self {
        case .circular(let period, _, _, _): return period
        case .conical(let period, _, _): return period
        case .elevationCuts(let cuts, _, _, _, _, _): return cuts.first?.rotationPeriod ?? 0
        }
    }

    var firstPeakTime: Double {
        switch self {
        case .circular(_, _, _, let first): return first
        case .conical(_, _, let first): return first
        case .elevationCuts(let cuts, _, _, let bearing, let start, _):
            return start + bearing * (cuts.first?.rotationPeriod ?? 0)
        }
    }

    /// The time one whole volume takes, gap included (elevation cuts only).
    public var volumePeriod: Double? {
        guard case .elevationCuts(let cuts, _, _, _, _, let gap) = self else { return nil }
        return cuts.reduce(0.0) { $0 + $1.duration } + gap
    }

    /// Where a time falls in a volume scan: the cut (nil in the gap
    /// between volumes) and the start time of that cut.
    func locateCut(at t: Double) -> (cut: Int?, cutStart: Double) {
        guard case .elevationCuts(let cuts, _, _, _, let start, _) = self, let volume = volumePeriod, volume > 0 else {
            return (nil, 0)
        }
        let volumes = ((t - start) / volume).rounded(.down)
        var cutStart = start + volumes * volume
        for (i, cut) in cuts.enumerated() {
            if t < cutStart + cut.duration { return (i, cutStart) }
            cutStart += cut.duration
        }
        return (nil, cutStart)
    }

    /// Scan gain in dB at time t (0 dB at a beam peak).
    public func gainDB(at t: Double) -> Double {
        switch self {
        case .circular(let period, let illumination, let sidelobe, let first):
            var dt = (t - first).truncatingRemainder(dividingBy: period)
            if dt > period / 2 { dt -= period }
            if dt < -period / 2 { dt += period }
            return max(-12 * (dt / illumination) * (dt / illumination), sidelobe)
        case .conical(let period, let depth, let first):
            return -(depth / 2) * (1 - Foundation.cos(2 * Double.pi * (t - first) / period))
        case .elevationCuts(let cuts, let beamwidth, let sidelobe, let bearing, _, _):
            let (index, cutStart) = locateCut(at: t)
            guard let index else { return sidelobe + (cuts.last?.levelDB ?? 0) }
            let cut = cuts[index]
            let period = cut.rotationPeriod
            let illumination = beamwidth / 360 * period
            let v = t - cutStart
            var dt = v - ((v / period).rounded(.down) + bearing) * period
            if dt > period / 2 { dt -= period }
            if dt < -period / 2 { dt += period }
            return max(-12 * (dt / illumination) * (dt / illumination), sidelobe) + cut.levelDB
        }
    }

    func validate(id: String) throws {
        switch self {
        case .circular(let period, let illumination, let sidelobe, _):
            guard period > 0, illumination > 0, illumination < period, sidelobe <= 0 else {
                throw SynthError.invalidEmitter(id: id, reason: "a circular scan needs period > illumination time > 0 and a sidelobe level of 0 dB or less")
            }
        case .conical(let period, let depth, _):
            guard period > 0, depth >= 0 else { throw SynthError.invalidEmitter(id: id, reason: "a conical scan needs a positive period and a depth of 0 dB or more") }
        case .elevationCuts(let cuts, let beamwidth, let sidelobe, let bearing, let start, let gap):
            guard !cuts.isEmpty, cuts.allSatisfy({ $0.rotationPeriod > 0 && $0.rotations > 0 && $0.levelDB.isFinite }) else {
                throw SynthError.invalidEmitter(id: id, reason: "a volume scan needs at least one cut, each with a positive rotation period and rotation count")
            }
            guard beamwidth > 0, beamwidth < 360, sidelobe <= 0, (0 ..< 1).contains(bearing), gap >= 0, start.isFinite else {
                throw SynthError.invalidEmitter(id: id, reason: "a volume scan needs a beamwidth from 0 to 360 degrees, a sidelobe level of 0 dB or less, a bearing fraction from 0 to below 1 and a gap of 0 or more")
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, period, illuminationTime, sidelobeLevelDB, firstPeakTime, depthDB
        case cuts, beamwidthDegrees, bearingFraction, volumeStartTime, volumeGap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decode(String.self, forKey: .type) == "elevationCuts" {
            self = .elevationCuts(
                cuts: try c.decode([ElevationCut].self, forKey: .cuts),
                beamwidthDegrees: try c.decode(Double.self, forKey: .beamwidthDegrees),
                sidelobeLevelDB: try c.decodeIfPresent(Double.self, forKey: .sidelobeLevelDB) ?? -30,
                bearingFraction: try c.decodeIfPresent(Double.self, forKey: .bearingFraction) ?? 0.5,
                volumeStartTime: try c.decodeIfPresent(Double.self, forKey: .volumeStartTime) ?? 0,
                volumeGap: try c.decodeIfPresent(Double.self, forKey: .volumeGap) ?? 0
            )
            return
        }
        let period = try c.decode(Double.self, forKey: .period)
        let first = try c.decodeIfPresent(Double.self, forKey: .firstPeakTime) ?? period / 2
        switch try c.decode(String.self, forKey: .type) {
        case "circular":
            self = .circular(
                period: period,
                illuminationTime: try c.decode(Double.self, forKey: .illuminationTime),
                sidelobeLevelDB: try c.decodeIfPresent(Double.self, forKey: .sidelobeLevelDB) ?? -30,
                firstPeakTime: first
            )
        case "conical":
            self = .conical(period: period, depthDB: try c.decode(Double.self, forKey: .depthDB), firstPeakTime: first)
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown scan type \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .circular(let period, let illumination, let sidelobe, let first):
            try c.encode("circular", forKey: .type)
            try c.encode(period, forKey: .period)
            try c.encode(illumination, forKey: .illuminationTime)
            try c.encode(sidelobe, forKey: .sidelobeLevelDB)
            try c.encode(first, forKey: .firstPeakTime)
        case .conical(let period, let depth, let first):
            try c.encode("conical", forKey: .type)
            try c.encode(period, forKey: .period)
            try c.encode(depth, forKey: .depthDB)
            try c.encode(first, forKey: .firstPeakTime)
        case .elevationCuts(let cuts, let beamwidth, let sidelobe, let bearing, let start, let gap):
            try c.encode("elevationCuts", forKey: .type)
            try c.encode(cuts, forKey: .cuts)
            try c.encode(beamwidth, forKey: .beamwidthDegrees)
            try c.encode(sidelobe, forKey: .sidelobeLevelDB)
            try c.encode(bearing, forKey: .bearingFraction)
            try c.encode(start, forKey: .volumeStartTime)
            try c.encode(gap, forKey: .volumeGap)
        }
    }
}

/// One elevation cut of a volume scan.
public struct ElevationCut: Codable, Sendable, Equatable {
    /// Seconds per rotation at this elevation.
    public var rotationPeriod: Double
    /// Whole rotations made at this elevation.
    public var rotations: Int
    /// Received main-beam level at this elevation, in dB relative to the
    /// pulsed emitter's level (0 for the lowest cut, falling as it climbs).
    public var levelDB: Double
    /// Free text, such as "0.5 deg, surveillance".
    public var label: String?

    public init(rotationPeriod: Double, rotations: Int = 1, levelDB: Double, label: String? = nil) {
        self.rotationPeriod = rotationPeriod
        self.rotations = rotations
        self.levelDB = levelDB
        self.label = label
    }

    /// Time spent at this elevation.
    public var duration: Double { rotationPeriod * Double(rotations) }

    private enum CodingKeys: String, CodingKey { case rotationPeriod, rotations, levelDB, label }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationPeriod = try c.decode(Double.self, forKey: .rotationPeriod)
        rotations = try c.decodeIfPresent(Int.self, forKey: .rotations) ?? 1
        levelDB = try c.decodeIfPresent(Double.self, forKey: .levelDB) ?? 0
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }
}

// MARK: - Planning

extension PulsedSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        let rise = riseTime ?? 0
        let fall = fallTime ?? 0
        // Full linear edge lengths from 10-90% times.
        let riseLength = rise / 0.8
        let fallLength = fall / 0.8
        guard pulseWidth > 0, rise >= 0, fall >= 0 else {
            throw SynthError.invalidEmitter(id: id, reason: "pulse width must be positive and edge times not negative")
        }
        guard pulseWidth >= (riseLength + fallLength) / 2 else {
            throw SynthError.invalidEmitter(id: id, reason: "pulse width must be at least the mean of the two full edge lengths (1.25 x the 10-90% times)")
        }
        try pri.validate(id: id)
        guard pri.minimumPRI > pulseWidth + (riseLength + fallLength) / 2 else {
            throw SynthError.invalidEmitter(id: id, reason: "pulses would overlap: the shortest PRI must exceed the pulse width plus its edges")
        }
        try scan?.validate(id: id)
        let modulation = intrapulse ?? IntrapulseModulation.none
        try modulation.validate(id: id, pulseWidth: pulseWidth, sampleRate: context.sampleRate)
        let chirpBandwidth = modulation.frequencySpanHz
        // Nominal occupied bandwidth: the chirp or hop span (plus one hop's
        // main lobe for Costas), or the main lobe of the pulse spectrum
        // (2 / PW for a plain pulse; 2 / chip for a phase code).
        let bandwidth: Double
        switch modulation {
        case .linearFM: bandwidth = chirpBandwidth
        case .costas(let sequence, _): bandwidth = chirpBandwidth + 2 * Double(sequence.count) / pulseWidth
        case .barker13, .phaseCode: bandwidth = 2 * Double(modulation.chipCount ?? 1) / pulseWidth
        case .none: bandwidth = 2 / pulseWidth
        }
        // The carrier and any chirp must be representable. The sinc
        // sidelobes of short pulses always spill past any band, so the main
        // lobe is not required to fit.
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz - chirpBandwidth / 2, upperOffsetHz: offsetHz + chirpBandwidth / 2)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)

        // Pulse schedule. A pulse is kept only if its whole envelope lies
        // inside the emitter's on-time, so the truth never lists a cut pulse.
        var pulses: [PulseTruth] = []
        var toa = firstPulseTime ?? (interval.start + max(pri.interval(after: 0, random: &random) / 2, riseLength / 2))
        var index = 0
        var previous: Double?
        let carrier = context.centerFrequencyHz + offsetHz
        while toa + pulseWidth + fallLength / 2 <= interval.end {
            if toa - riseLength / 2 >= interval.start {
                let gain = scan?.gainDB(at: toa) ?? 0
                var pulse = PulseTruth(
                    index: pulses.count, toa: toa, toaSample: toa * context.sampleRate, width: pulseWidth,
                    carrierHz: carrier, amplitudeDBFS: power + gain, priBefore: previous.map { toa - $0 }
                )
                pulse.clipped = context.clips(amplitude: Decibels.amplitude(dBFS: power + gain))
                if case .elevationCuts? = scan { pulse.cut = scan?.locateCut(at: toa).cut }
                pulses.append(pulse)
                previous = toa
            }
            toa += pri.interval(after: index, random: &random)
            index += 1
        }

        var truth = EmitterTruth(
            id: id, label: label ?? "pulsed radar", kind: .pulsed, family: .pulsed,
            carrierHz: carrier, carrierOffsetHz: offsetHz, bandwidthHz: bandwidth,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.pulseWidth = pulseWidth
        truth.riseTime = rise
        truth.fallTime = fall
        truth.intrapulse = modulation
        if case .costas(let sequence, _) = modulation { truth.isCostasArray = CostasArray.isCostas(sequence) }
        truth.priPattern = pri
        truth.pulses = pulses
        if let scan {
            if case .elevationCuts(let cuts, let beamwidth, _, let bearing, let start, _) = scan {
                truth.scan = Self.volumeTruth(cuts: cuts, beamwidth: beamwidth, bearing: bearing, start: start,
                                              volume: scan.volumePeriod ?? 0, interval: interval)
            } else {
                var peaks: [Double] = []
                var peak = scan.firstPeakTime
                while peak < interval.start { peak += scan.period }
                while peak <= interval.end {
                    peaks.append(peak)
                    peak += scan.period
                }
                let illumination: Double?
                let kind: ScanKind
                switch scan {
                case .circular(_, let time, _, _): (kind, illumination) = (.circular, time)
                case .conical, .elevationCuts: (kind, illumination) = (.conical, nil)
                }
                truth.scan = ScanTruth(kind: kind, period: scan.period, illuminationTime: illumination, peakTimes: peaks)
            }
        }

        let renderer = PulsedRenderer(
            sampleRate: context.sampleRate, offsetHz: offsetHz,
            pulseWidth: pulseWidth, riseLength: riseLength, fallLength: fallLength,
            modulation: modulation,
            pulses: pulses.map { .init(toa: $0.toa, amplitude: amplitude * Decibels.amplitude(dBFS: $0.amplitudeDBFS - power)) }
        )
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

extension PulsedSpec {
    /// Peaks, peak levels and cuts of a volume scan within an interval.
    static func volumeTruth(cuts: [ElevationCut], beamwidth: Double, bearing: Double, start: Double,
                            volume: Double, interval: (start: Double, end: Double)) -> ScanTruth {
        var peaks: [Double] = []
        var levels: [Double] = []
        var cutTruths: [ScanCutTruth] = []
        var volumeStart = start + ((interval.start - start) / volume).rounded(.down) * volume
        while volumeStart <= interval.end {
            var cutStart = volumeStart
            for (i, cut) in cuts.enumerated() {
                let cutEnd = cutStart + cut.duration
                if cutEnd > interval.start, cutStart < interval.end {
                    cutTruths.append(ScanCutTruth(index: i, startTime: cutStart, endTime: cutEnd,
                                                  rotationPeriod: cut.rotationPeriod, levelDB: cut.levelDB, label: cut.label))
                }
                for k in 0 ..< cut.rotations {
                    let peak = cutStart + (Double(k) + bearing) * cut.rotationPeriod
                    if peak >= interval.start, peak <= interval.end {
                        peaks.append(peak)
                        levels.append(cut.levelDB)
                    }
                }
                cutStart = cutEnd
            }
            volumeStart += volume
        }
        var truth = ScanTruth(kind: .elevationCuts, period: cuts[0].rotationPeriod,
                              illuminationTime: beamwidth / 360 * cuts[0].rotationPeriod, peakTimes: peaks)
        truth.peakLevelsDB = levels
        truth.cuts = cutTruths
        return truth
    }
}

// MARK: - Rendering

struct PulsedRenderer: EmitterRenderer {
    struct Pulse: Sendable {
        let toa: Double
        let amplitude: Double
    }

    let sampleRate: Double
    let offsetHz: Double
    let pulseWidth: Double
    let riseLength: Double
    let fallLength: Double
    let modulation: IntrapulseModulation
    let pulses: [Pulse]
    /// Chip phases in cycles, for phase codes.
    let chipCycles: [Double]
    /// Costas hop frequencies (hertz from the carrier) and the phase, in
    /// cycles, that each hop starts at.
    let hopFrequencies: [Double]
    let hopStartCycles: [Double]

    init(sampleRate: Double, offsetHz: Double, pulseWidth: Double, riseLength: Double, fallLength: Double,
         modulation: IntrapulseModulation, pulses: [Pulse]) {
        self.sampleRate = sampleRate
        self.offsetHz = offsetHz
        self.pulseWidth = pulseWidth
        self.riseLength = riseLength
        self.fallLength = fallLength
        self.modulation = modulation
        self.pulses = pulses
        chipCycles = modulation.phaseCode.map { $0.phases().map { $0 / (2 * Double.pi) } } ?? []
        if case .costas(let sequence, let step) = modulation {
            let n = sequence.count
            let hop = pulseWidth / Double(n)
            let frequencies = sequence.map { (Double($0) - Double(n - 1) / 2) * step }
            var starts: [Double] = []
            var cycles = 0.0
            for f in frequencies {
                starts.append(cycles)
                cycles += f * hop
            }
            hopFrequencies = frequencies
            hopStartCycles = starts
        } else {
            hopFrequencies = []
            hopStartCycles = []
        }
    }

    /// Tolerance for hard edges and chip boundaries: a millionth of a
    /// sample, so that a TOA that falls exactly on a sample is not lost to
    /// floating-point rounding of n / fs - TOA.
    var epsilon: Double { 1e-6 / sampleRate }

    /// Envelope (0 to 1) at time tau after the TOA.
    @inline(__always)
    func envelope(_ tau: Double) -> Double {
        // Leading edge: linear from tau = -riseLength/2 to +riseLength/2.
        let lead: Double
        if riseLength > 0 {
            lead = min(max((tau + riseLength / 2) / riseLength, 0), 1)
        } else {
            lead = tau >= -epsilon ? 1 : 0
        }
        let fromEnd = tau - pulseWidth
        let trail: Double
        if fallLength > 0 {
            trail = min(max((fallLength / 2 - fromEnd) / fallLength, 0), 1)
        } else {
            trail = fromEnd < -epsilon ? 1 : 0
        }
        return min(lead, trail)
    }

    func add(startSample: Int, re: inout [Double], im: inout [Double]) {
        let blockStart = Double(startSample) / sampleRate
        let blockEnd = Double(startSample + re.count) / sampleRate
        // First pulse whose envelope can reach this block.
        var low = 0
        var high = pulses.count
        while low < high {
            let mid = (low + high) / 2
            if pulses[mid].toa + pulseWidth + fallLength / 2 < blockStart { low = mid + 1 } else { high = mid }
        }
        var index = low
        while index < pulses.count, pulses[index].toa - riseLength / 2 < blockEnd {
            let pulse = pulses[index]
            let first = max(startSample, Int(((pulse.toa - riseLength / 2) * sampleRate).rounded(.down)))
            let last = min(startSample + re.count - 1, Int(((pulse.toa + pulseWidth + fallLength / 2) * sampleRate).rounded(.up)))
            if first <= last {
                for n in first...last {
                    let tau = Double(n) / sampleRate - pulse.toa
                    let e = envelope(tau)
                    if e <= 0 { continue }
                    var cycles = Phase.fraction(offsetHz * Double(n) / sampleRate)
                    switch modulation {
                    case .none:
                        break
                    case .linearFM(let bandwidth):
                        // Instantaneous frequency -B/2 + (B / PW) tau, integrated.
                        cycles += -bandwidth / 2 * tau + bandwidth / (2 * pulseWidth) * tau * tau
                    case .barker13, .phaseCode:
                        let count = chipCycles.count
                        let chip = min(max(Int(((tau + epsilon) / pulseWidth * Double(count)).rounded(.down)), 0), count - 1)
                        cycles += chipCycles[chip]
                    case .costas:
                        let count = hopFrequencies.count
                        let hop = pulseWidth / Double(count)
                        let k = min(max(Int(((tau + epsilon) / hop).rounded(.down)), 0), count - 1)
                        let local = max(tau, 0) - Double(k) * hop
                        cycles += hopStartCycles[k] + hopFrequencies[k] * local
                    }
                    Phase.add(amplitude: pulse.amplitude * e, cycles: cycles, at: n - startSample, re: &re, im: &im)
                }
            }
            index += 1
        }
    }
}
