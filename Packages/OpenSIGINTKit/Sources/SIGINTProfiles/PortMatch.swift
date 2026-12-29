// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A complex number, just enough for reflection coefficients.
public struct Complex: Codable, Sendable, Hashable {
    public var re: Double
    public var im: Double

    public init(re: Double, im: Double) {
        self.re = re
        self.im = im
    }

    public init(magnitude: Double, degrees: Double) {
        let radians = degrees * .pi / 180
        self.init(re: magnitude * Foundation.cos(radians), im: magnitude * Foundation.sin(radians))
    }

    public var magnitude: Double { (re * re + im * im).squareRoot() }
    public var decibels: Double { 20 * Foundation.log10(max(magnitude, 1e-15)) }
    public var phaseDegrees: Double { Foundation.atan2(im, re) * 180 / .pi }

    public static func + (a: Complex, b: Complex) -> Complex { Complex(re: a.re + b.re, im: a.im + b.im) }
    public static func - (a: Complex, b: Complex) -> Complex { Complex(re: a.re - b.re, im: a.im - b.im) }
    public static func * (a: Complex, b: Complex) -> Complex {
        Complex(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re)
    }
    public static func / (a: Complex, b: Complex) -> Complex {
        let d = b.re * b.re + b.im * b.im
        return Complex(re: (a.re * b.re + a.im * b.im) / d, im: (a.im * b.re - a.re * b.im) / d)
    }
}

/// One point of a reflection-coefficient sweep.
public struct ReflectionPoint: Codable, Sendable, Hashable {
    public var frequencyHz: Double
    /// The reflection coefficient Gamma (S11) as real and imaginary parts.
    public var real: Double
    public var imaginary: Double

    public init(frequencyHz: Double, real: Double, imaginary: Double) {
        self.frequencyHz = frequencyHz
        self.real = real
        self.imaginary = imaginary
    }

    public var gamma: Complex { Complex(re: real, im: imaginary) }
}

/// How well a port is matched to 50 ohms, against frequency: a one-port
/// (`.s1p`) sweep from a NanoVNA or other vector network analyzer.
///
/// Used in two places: the antenna's match (measured at the antenna's
/// feed, or at the end of its feedline), and the chain's input match (what
/// the antenna sees looking into the feedline towards the receiver). From
/// them comes the mismatch loss, the share of the antenna's available power
/// that bounces back instead of reaching the receiver.
public struct PortMatch: Codable, Sendable, Equatable {
    /// The file it came from, name only (never a path).
    public var fileName: String?
    public var points: [ReflectionPoint]
    /// Reference impedance of the data, in ohms.
    public var referenceOhms: Double
    /// Standard uncertainty of the mismatch loss from this data, in dB. A
    /// NanoVNA with a fresh SOL calibration measures |Gamma| to about 0.01
    /// to 0.02 for a fair match, which moves the mismatch loss by a few
    /// hundredths of a dB; a badly matched antenna (|Gamma| near 1) makes
    /// the loss itself very sensitive, so 0.3 dB is the planning figure.
    public var uncertaintyDB: Double?
    public var date: Date?
    public var notes: String?
    /// The name of the part (usually the feedline) removed from the sweep
    /// by de-embedding, so the points are the match at the far side of it;
    /// nil if the sweep is used as measured.
    public var deembeddedThrough: String?

    public init(fileName: String? = nil, points: [ReflectionPoint], referenceOhms: Double = 50,
                uncertaintyDB: Double? = nil, date: Date? = nil, notes: String? = nil) {
        self.fileName = fileName.map { URL(fileURLWithPath: $0).lastPathComponent }
        self.points = points.sorted { $0.frequencyHz < $1.frequencyHz }
        self.referenceOhms = referenceOhms
        self.uncertaintyDB = uncertaintyDB
        self.date = date
        self.notes = notes
    }

    public static let planningUncertaintyDB = 0.3

    /// The frequencies the sweep covers.
    public var span: FrequencyRange? {
        guard let first = points.first, let last = points.last else { return nil }
        return FrequencyRange(lowerHz: first.frequencyHz, upperHz: last.frequencyHz)
    }

    /// Gamma at a frequency, interpolated in real and imaginary parts; nil
    /// outside the sweep (a match is never extrapolated).
    public func gamma(atHz frequency: Double) -> Complex? {
        guard let span, span.contains(frequency) else { return nil }
        guard let upper = points.firstIndex(where: { $0.frequencyHz >= frequency }) else { return nil }
        let b = points[upper]
        guard upper > 0, b.frequencyHz != frequency else { return b.gamma }
        let a = points[upper - 1]
        let t = (frequency - a.frequencyHz) / (b.frequencyHz - a.frequencyHz)
        return Complex(re: a.real + (b.real - a.real) * t, im: a.imaginary + (b.imaginary - a.imaginary) * t)
    }

    /// Return loss, in dB (positive: 20 dB is a good match, 0 dB a total
    /// reflection).
    public func returnLossDB(atHz frequency: Double) -> Double? {
        gamma(atHz: frequency).map { -$0.decibels }
    }

    /// Voltage standing wave ratio, (1 + |Gamma|) / (1 - |Gamma|); nil for
    /// a total reflection.
    public func vswr(atHz frequency: Double) -> Double? {
        guard let g = gamma(atHz: frequency)?.magnitude, g < 1 else { return nil }
        return (1 + g) / (1 - g)
    }

    /// The port's impedance, Z = Z0 (1 + Gamma) / (1 - Gamma), as
    /// resistance (real) and reactance (imaginary) in ohms.
    public func impedance(atHz frequency: Double) -> Complex? {
        guard let g = gamma(atHz: frequency) else { return nil }
        let one = Complex(re: 1, im: 0)
        let denominator = one - g
        guard denominator.magnitude > 1e-12 else { return nil }
        let z = (one + g) / denominator
        return Complex(re: z.re * referenceOhms, im: z.im * referenceOhms)
    }

    /// Mismatch loss into a perfect 50-ohm load, -10 log10(1 - |Gamma|^2),
    /// in dB (positive).
    public func mismatchLossDB(atHz frequency: Double) -> Double? {
        gamma(atHz: frequency).map { Self.mismatchLossDB(source: $0, load: nil) }
    }

    /// Mismatch loss between a source and a load, in dB (positive): the
    /// power delivered to the load over the power the source could deliver
    /// into a conjugate match,
    ///
    ///     M = (1 - |Gs|^2) (1 - |Gl|^2) / |1 - Gs Gl|^2
    ///
    /// (Pozar, "Microwave Engineering", 4th ed., section 2.6 / 11.1). With
    /// no load data the load is taken as a perfect 50 ohms (Gl = 0), which
    /// gives 1 - |Gs|^2. Capped at 60 dB for a total reflection.
    public static func mismatchLossDB(source: Complex, load: Complex?) -> Double {
        let gs = min(source.magnitude, 1)
        var m = 1 - gs * gs
        if let load {
            let gl = min(load.magnitude, 1)
            let denominator = (Complex(re: 1, im: 0) - source * load).magnitude
            m = denominator > 1e-12 ? m * (1 - gl * gl) / (denominator * denominator) : 0
        }
        return min(-10 * Foundation.log10(max(m, 1e-6)), 60)
    }

    /// De-embedding: the match on the far side of `part` (port 1, the
    /// antenna side in a chain), from this sweep made looking into its port
    /// 2 (the receiver end). Removes a feedline the analyzer was not
    /// calibrated through, so the result is the antenna's match at its
    /// feed point (Pozar 4.3):
    ///
    ///     Gm = S22 + S21 S12 Ga / (1 - S11 Ga)   solved for Ga
    ///
    /// Points where the part's phase is unknown (outside its sweep, or a
    /// cable without a velocity factor) are dropped. Throws if none are left.
    public func deembedded(through part: ChainComponent) throws -> PortMatch {
        var result = self
        result.points = points.compactMap { point in
            guard let s = part.knownTwoPort(atHz: point.frequencyHz),
                  let g = s.flipped.loadReflection(fromInput: point.gamma) else { return nil }
            return ReflectionPoint(frequencyHz: point.frequencyHz, real: g.re, imaginary: g.im)
        }
        guard !result.points.isEmpty else { throw DeembeddingError.noOverlap(part.name) }
        result.deembeddedThrough = part.name
        return result
    }

    /// The reverse: the match seen at the receiver end of `part` when this
    /// sweep is on its antenna side. Points where the part's phase is
    /// unknown are dropped.
    public func embedded(through part: ChainComponent) -> PortMatch {
        var result = self
        result.points = points.compactMap { point in
            guard let s = part.knownTwoPort(atHz: point.frequencyHz) else { return nil }
            let g = s.outputReflection(source: point.gamma)
            return ReflectionPoint(frequencyHz: point.frequencyHz, real: g.re, imaginary: g.im)
        }
        result.deembeddedThrough = nil
        return result
    }

    public enum DeembeddingError: LocalizedError, Equatable {
        case noOverlap(String)

        public var errorDescription: String? {
            switch self {
            case .noOverlap(let name):
                return "\(name) has no phase data across this sweep. Import a NanoVNA .s2p sweep of it covering the same frequencies, or set the cable's length and velocity factor."
            }
        }
    }

    /// The frequency in the sweep with the best match (lowest |Gamma|):
    /// an antenna's resonance.
    public var bestMatch: ReflectionPoint? {
        points.min { $0.gamma.magnitude < $1.gamma.magnitude }
    }
}

/// Mismatch between the antenna and what it feeds, from the antenna's
/// match and, if known, the chain's input match.
public enum AntennaMismatch {
    /// Mismatch loss in dB at a frequency, nil without antenna data there.
    /// See `lossDB(antenna:chainInput:)` for the formula.
    public static func lossDB(antenna: PortMatch?, chainInput: PortMatch?, atHz frequency: Double) -> Double? {
        guard let source = antenna?.gamma(atHz: frequency) else { return nil }
        return lossDB(antenna: source, chainInput: chainInput?.gamma(atHz: frequency))
    }

    /// How much less reaches the receiver from an antenna with reflection
    /// `antenna` than from a 50-ohm source of the same available power, in
    /// dB, when the chain's input reflects `chainInput` (nil: 50 ohms):
    ///
    ///     -10 log10[(1 - |Ga|^2) / |1 - Ga Gin|^2]
    ///
    /// Levels are referred to the antenna through the chain's 50-ohm gain,
    /// and a 50-ohm gain (|S21|^2, a datasheet or VNA figure) already
    /// holds the chain's own input reflection; this is the part that
    /// depends on the antenna. Negative when the two mismatches partly
    /// cancel. Capped at 60 dB for a total reflection.
    public static func lossDB(antenna: Complex, chainInput: Complex?) -> Double {
        let ga = min(antenna.magnitudeSquared, 1)
        let input = chainInput ?? .zero
        let d = (Complex.one - antenna * input).magnitudeSquared
        guard d > 1e-24 else { return 60 }
        return min(-10 * Foundation.log10(max((1 - ga) / d, 1e-6)), 60)
    }

    /// Standard uncertainty of that loss, in dB.
    public static func uncertaintyDB(antenna: PortMatch?, chainInput: PortMatch?) -> Double {
        let a = antenna?.uncertaintyDB ?? PortMatch.planningUncertaintyDB
        let b = chainInput == nil ? 0.2 : (chainInput?.uncertaintyDB ?? PortMatch.planningUncertaintyDB)
        // Without the chain's own match, a 50-ohm input is assumed; a typical
        // receiver input (VSWR under 2) adds up to about 0.5 dB, so 0.2 dB (1σ).
        return (a * a + b * b).squareRoot()
    }
}
