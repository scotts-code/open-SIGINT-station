// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// Two-port network math for the signal chain: S-parameters, cascading with
// the reflections between parts, de-embedding, and the checks a measured
// file should pass. Written for this project from D. M. Pozar, "Microwave
// Engineering", 4th ed. (Wiley, 2012), sections 4.3 (S-parameters,
// reference-plane shifts), 4.4 (transmission or ABCD and T matrices),
// 11.1 (two-port power gains) and 12.1 (noise in two-ports). The results
// are checked against scikit-rf (BSD-3-Clause), run offline by
// Tools/network_oracle.py; no scikit-rf code is used.

extension Complex {
    public static let zero = Complex(re: 0, im: 0)
    public static let one = Complex(re: 1, im: 0)

    public var conjugate: Complex { Complex(re: re, im: -im) }
    public var magnitudeSquared: Double { re * re + im * im }

    public static func * (scale: Double, value: Complex) -> Complex {
        Complex(re: scale * value.re, im: scale * value.im)
    }

    public static prefix func - (value: Complex) -> Complex { Complex(re: -value.re, im: -value.im) }
}

/// The S-parameters of a two-port at one frequency. Port 1 faces the
/// antenna and port 2 the receiver, the way parts sit in a `SignalChain`.
public struct TwoPortS: Codable, Sendable, Hashable {
    public var s11: Complex
    public var s21: Complex
    public var s12: Complex
    public var s22: Complex

    public init(s11: Complex, s21: Complex, s12: Complex, s22: Complex) {
        self.s11 = s11
        self.s21 = s21
        self.s12 = s12
        self.s22 = s22
    }

    /// A straight connection: no loss, no reflection.
    public static let thru = TwoPortS(s11: .zero, s21: .one, s12: .one, s22: .zero)

    /// A part matched to 50 ohms at both ports with the given gain: how a
    /// part with datasheet figures only is modelled. `reverse` is the S12
    /// a passive part has (equal to S21); an amplifier's isolation is not
    /// on most datasheets and is taken as perfect (S12 = 0).
    public static func matched(gainDB: Double, phaseDegrees: Double = 0, reciprocal: Bool = true) -> TwoPortS {
        let forward = Complex(magnitude: Foundation.pow(10, gainDB / 20), degrees: phaseDegrees)
        return TwoPortS(s11: .zero, s21: forward, s12: reciprocal ? forward : .zero, s22: .zero)
    }

    /// S11 S22 - S12 S21.
    public var determinant: Complex { s11 * s22 - s12 * s21 }

    /// The same part turned round (port 1 and port 2 swapped).
    public var flipped: TwoPortS { TwoPortS(s11: s22, s21: s12, s12: s21, s22: s11) }

    /// This part followed by `next` (port 2 of this one to port 1 of the
    /// next), with every reflection between them counted:
    ///
    ///     d   = 1 - S22a S11b
    ///     S11 = S11a + S12a S21a S11b / d
    ///     S21 = S21a S21b / d
    ///     S12 = S12a S12b / d
    ///     S22 = S22b + S21b S12b S22a / d
    ///
    /// nil when the two reflect everything back and forth (d = 0).
    public func cascaded(with next: TwoPortS) -> TwoPortS? {
        let d = Complex.one - s22 * next.s11
        guard d.magnitudeSquared > 1e-24 else { return nil }
        return TwoPortS(s11: s11 + s12 * s21 * next.s11 / d,
                        s21: s21 * next.s21 / d,
                        s12: s12 * next.s12 / d,
                        s22: next.s22 + next.s21 * next.s12 * s22 / d)
    }

    /// The reflection seen at port 1 with `load` on port 2:
    /// S11 + S12 S21 GL / (1 - S22 GL).
    public func inputReflection(load: Complex) -> Complex {
        let d = Complex.one - s22 * load
        guard d.magnitudeSquared > 1e-24 else { return Complex(re: 1, im: 0) }
        return s11 + s12 * s21 * load / d
    }

    /// The reflection seen at port 2 with `source` on port 1.
    public func outputReflection(source: Complex) -> Complex { flipped.inputReflection(load: source) }

    /// De-embedding: the load on port 2 that makes port 1 reflect
    /// `measured`, the inverse of `inputReflection(load:)`:
    ///
    ///     GL = (Gm - S11) / (S12 S21 + S22 (Gm - S11))
    ///
    /// nil when the part passes nothing (S12 S21 = 0) or the result is not
    /// a finite number.
    public func loadReflection(fromInput measured: Complex) -> Complex? {
        let x = measured - s11
        let d = s12 * s21 + s22 * x
        guard (s12 * s21).magnitudeSquared > 1e-24, d.magnitudeSquared > 1e-24 else { return nil }
        let result = x / d
        return result.re.isFinite && result.im.isFinite ? result : nil
    }

    /// The network that undoes this one: `cascaded(with: inverse)` is a
    /// thru. From the T (transfer) matrix, T = [[-det/S21, S11/S21],
    /// [-S22/S21, 1/S21]], inverted and turned back into S. nil when the
    /// part passes nothing forward or backward.
    public var inverse: TwoPortS? {
        guard s21.magnitudeSquared > 1e-24, s12.magnitudeSquared > 1e-24 else { return nil }
        // The inverse network's T matrix is T^-1 (det T = S12 / S21, never
        // 0 here). Its S form needs its own T22 = -det(S) / S12 to be
        // non-zero: a part with S11 S22 = S12 S21 has no S-form inverse.
        let det = determinant
        let t11 = -det / s21, t12 = s11 / s21, t21 = -s22 / s21, t22 = Complex.one / s21
        let tDet = t11 * t22 - t12 * t21
        let i11 = t22 / tDet, i12 = -t12 / tDet, i21 = -t21 / tDet, i22 = t11 / tDet
        guard i22.magnitudeSquared > 1e-24 else { return nil }
        return TwoPortS(s11: i12 / i22,
                        s21: Complex.one / i22,
                        s12: i11 - i12 * i21 / i22,
                        s22: -i21 / i22)
    }

    /// Power reaching a receiver, as a fraction of the power the source
    /// could make available, counting the receiver's reflection the way a
    /// level calibration does: the receiver is calibrated with a 50-ohm
    /// generator, so it reads the wave arriving at it, and the share it
    /// reflects is already inside that calibration.
    ///
    ///     G = (1 - |Gs|^2) |S21|^2 / |(1 - S11 Gs)(1 - S22 GL) - S12 S21 Gs GL|^2
    ///
    /// (Pozar 11.1, the transducer gain without its 1 - |GL|^2 factor.)
    /// With Gs = GL = 0 it is |S21|^2. Returns 0 for a total reflection at
    /// the source.
    public func availableToIncidentGain(source: Complex, load: Complex) -> Double {
        let gs = min(source.magnitudeSquared, 1)
        let d = (Complex.one - s11 * source) * (Complex.one - s22 * load) - s12 * s21 * source * load
        guard d.magnitudeSquared > 1e-24 else { return 0 }
        return (1 - gs) * s21.magnitudeSquared / d.magnitudeSquared
    }

    /// The largest eigenvalue of S^H S: the most power, as a fraction, that
    /// can come out for one unit going in. A passive part keeps this at or
    /// below 1; above 1 means gain, which a cable or filter cannot have.
    public var largestPowerGain: Double {
        // S^H S = [[a, b], [conj(b), d]], Hermitian.
        let a = s11.magnitudeSquared + s21.magnitudeSquared
        let d = s12.magnitudeSquared + s22.magnitudeSquared
        let b = s11.conjugate * s12 + s21.conjugate * s22
        let half = (a - d) / 2
        return (a + d) / 2 + (half * half + b.magnitudeSquared).squareRoot()
    }
}

/// S-parameters at one frequency.
public struct TwoPortPoint: Codable, Sendable, Hashable {
    public var frequencyHz: Double
    public var s: TwoPortS

    public init(frequencyHz: Double, s: TwoPortS) {
        self.frequencyHz = frequencyHz
        self.s = s
    }
}

/// The four noise parameters of a two-port at one frequency, from the
/// noise block of a Touchstone `.s2p` file (Pozar 12.1):
///
///     F = Fmin + (4 Rn / Z0) |Gs - Gopt|^2 / ((1 - |Gs|^2) |1 + Gopt|^2)
public struct NoiseParameterPoint: Codable, Sendable, Hashable {
    public var frequencyHz: Double
    /// The lowest noise figure, reached with a source of `optimumSource`.
    public var minimumNoiseFigureDB: Double
    /// The source reflection coefficient that gives `minimumNoiseFigureDB`.
    public var optimumSource: Complex
    /// Equivalent noise resistance, in ohms: how fast the noise figure
    /// rises as the source moves away from the optimum.
    public var noiseResistanceOhms: Double

    public init(frequencyHz: Double, minimumNoiseFigureDB: Double, optimumSource: Complex, noiseResistanceOhms: Double) {
        self.frequencyHz = frequencyHz
        self.minimumNoiseFigureDB = minimumNoiseFigureDB
        self.optimumSource = optimumSource
        self.noiseResistanceOhms = noiseResistanceOhms
    }

    /// Noise figure, in dB, with a source of reflection `source` (0 is a
    /// 50-ohm source) in a `referenceOhms` system.
    public func noiseFigureDB(source: Complex = .zero, referenceOhms: Double = 50) -> Double {
        let fmin = Foundation.pow(10, minimumNoiseFigureDB / 10)
        let gs = min(source.magnitudeSquared, 0.999_999)
        let onePlus = (Complex.one + optimumSource).magnitudeSquared
        guard onePlus > 1e-24 else { return minimumNoiseFigureDB }
        let f = fmin + 4 * noiseResistanceOhms / referenceOhms * (source - optimumSource).magnitudeSquared / ((1 - gs) * onePlus)
        return 10 * Foundation.log10(f)
    }
}

extension Array where Element == TwoPortPoint {
    /// S-parameters at a frequency: each element's magnitude and phase
    /// interpolated linearly between the two nearest points (the phase
    /// along the shorter way round, so a sweep must turn less than 180
    /// degrees per step). nil outside the sweep; the data is never
    /// extrapolated.
    public func interpolated(atHz frequency: Double) -> TwoPortS? {
        guard let first, let last, frequency >= first.frequencyHz, frequency <= last.frequencyHz else { return nil }
        var low = 0
        var high = count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if self[mid].frequencyHz <= frequency { low = mid } else { high = mid }
        }
        let a = self[low]
        let b = self[high]
        let span = b.frequencyHz - a.frequencyHz
        guard span > 0 else { return a.s }
        let t = (frequency - a.frequencyHz) / span
        func mix(_ x: Complex, _ y: Complex) -> Complex {
            let magnitude = x.magnitude + (y.magnitude - x.magnitude) * t
            var step = y.phaseDegrees - x.phaseDegrees
            if step > 180 { step -= 360 } else if step < -180 { step += 360 }
            return Complex(magnitude: magnitude, degrees: x.phaseDegrees + step * t)
        }
        return TwoPortS(s11: mix(a.s.s11, b.s.s11), s21: mix(a.s.s21, b.s.s21),
                        s12: mix(a.s.s12, b.s.s12), s22: mix(a.s.s22, b.s.s22))
    }
}

/// A small dense complex matrix, for converting Touchstone Z and Y data to
/// S and for changing reference impedances.
struct ComplexMatrix: Equatable {
    var size: Int
    /// Row-major.
    var elements: [Complex]

    init(size: Int, elements: [Complex]) {
        self.size = size
        self.elements = elements
    }

    static func identity(_ size: Int) -> ComplexMatrix { diagonal(Array(repeating: 1, count: size)) }

    static func diagonal(_ values: [Double]) -> ComplexMatrix {
        var m = ComplexMatrix(size: values.count, elements: Array(repeating: .zero, count: values.count * values.count))
        for (i, v) in values.enumerated() { m[i, i] = Complex(re: v, im: 0) }
        return m
    }

    subscript(row: Int, column: Int) -> Complex {
        get { elements[row * size + column] }
        set { elements[row * size + column] = newValue }
    }

    static func + (a: ComplexMatrix, b: ComplexMatrix) -> ComplexMatrix {
        ComplexMatrix(size: a.size, elements: zip(a.elements, b.elements).map { $0 + $1 })
    }

    static func - (a: ComplexMatrix, b: ComplexMatrix) -> ComplexMatrix {
        ComplexMatrix(size: a.size, elements: zip(a.elements, b.elements).map { $0 - $1 })
    }

    static func * (a: ComplexMatrix, b: ComplexMatrix) -> ComplexMatrix {
        var result = ComplexMatrix(size: a.size, elements: Array(repeating: .zero, count: a.size * a.size))
        for i in 0..<a.size {
            for j in 0..<a.size {
                var sum = Complex.zero
                for k in 0..<a.size { sum = sum + a[i, k] * b[k, j] }
                result[i, j] = sum
            }
        }
        return result
    }

    /// Gauss-Jordan elimination with partial pivoting; nil if singular.
    var inverse: ComplexMatrix? {
        var a = self
        var b = ComplexMatrix.identity(size)
        for column in 0..<size {
            var pivot = column
            for row in column..<size where a[row, column].magnitudeSquared > a[pivot, column].magnitudeSquared { pivot = row }
            guard a[pivot, column].magnitudeSquared > 1e-30 else { return nil }
            if pivot != column {
                for k in 0..<size {
                    let t = a[column, k]; a[column, k] = a[pivot, k]; a[pivot, k] = t
                    let u = b[column, k]; b[column, k] = b[pivot, k]; b[pivot, k] = u
                }
            }
            let p = a[column, column]
            for k in 0..<size {
                a[column, k] = a[column, k] / p
                b[column, k] = b[column, k] / p
            }
            for row in 0..<size where row != column {
                let factor = a[row, column]
                guard factor.magnitudeSquared > 0 else { continue }
                for k in 0..<size {
                    a[row, k] = a[row, k] - factor * a[column, k]
                    b[row, k] = b[row, k] - factor * b[column, k]
                }
            }
        }
        return b
    }

    /// S from Z with real reference impedances R (one per port):
    /// S = R^-1/2 (Z - R)(Z + R)^-1 R^1/2.
    static func sFromZ(_ z: ComplexMatrix, reference: [Double]) -> ComplexMatrix? {
        let r = diagonal(reference)
        guard let inv = (z + r).inverse else { return nil }
        return diagonal(reference.map { 1 / $0.squareRoot() }) * (z - r) * inv * diagonal(reference.map { $0.squareRoot() })
    }

    /// Z from S with real reference impedances R:
    /// Z = (I - S')^-1 (I + S') R, with S' = R^1/2 S R^-1/2.
    static func zFromS(_ s: ComplexMatrix, reference: [Double]) -> ComplexMatrix? {
        let sPrime = diagonal(reference.map { $0.squareRoot() }) * s * diagonal(reference.map { 1 / $0.squareRoot() })
        let i = identity(s.size)
        guard let inv = (i - sPrime).inverse else { return nil }
        return inv * (i + sPrime) * diagonal(reference)
    }

    /// The same network's S-parameters in a new set of reference impedances.
    static func renormalized(_ s: ComplexMatrix, from old: [Double], to new: [Double]) -> ComplexMatrix? {
        guard let z = zFromS(s, reference: old) else { return nil }
        return sFromZ(z, reference: new)
    }
}
