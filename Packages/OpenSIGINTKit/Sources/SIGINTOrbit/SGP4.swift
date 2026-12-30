// open-SIGINT-station: SGP4 and SDP4 orbit propagation.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// A Swift port of the SGP4 code that accompanies
//   D. A. Vallado, P. Crawford, R. Hujsak, T. S. Kelso,
//   "Revisiting Spacetrack Report #3", AIAA 2006-6753 (sgp4unit.cpp, version
//   2020-07-13), https://celestrak.org/publications/AIAA/2006-6753/
// That code carries no licence: "you may use it for any purpose". The
// authors ask only that the source be cited, which this header does.
//
// The structure and variable names follow the original so the two can be
// compared line by line: dpper, dscom, dsinit, dspace, initl, sgp4init and
// sgp4. The tests check every case of the authors' verification set
// (SGP4-VER.TLE against tcppver.out).

import Foundation

/// Gravity constants. General perturbations elements are fitted with WGS-72,
/// so that is the default; the others are for comparison with other tools.
public enum GravityModel: String, Codable, Sendable {
    case wgs72old, wgs72, wgs84
}

/// The propagator's error codes, as in the original.
public enum SGP4Error: Int, Error, Sendable, CustomStringConvertible {
    case eccentricityOutOfRange = 1
    case meanMotionNotPositive = 2
    case perturbedEccentricityOutOfRange = 3
    case semilatusRectumNegative = 4
    case decayed = 6

    public var description: String {
        switch self {
        case .eccentricityOutOfRange: return "mean eccentricity is outside 0 to 1"
        case .meanMotionNotPositive: return "mean motion is not positive"
        case .perturbedEccentricityOutOfRange: return "perturbed eccentricity is outside 0 to 1"
        case .semilatusRectumNegative: return "semi-latus rectum is negative"
        case .decayed: return "the satellite has decayed (orbit radius below the Earth's)"
        }
    }
}

/// Position (km) and velocity (km/s) in the TEME frame (true equator, mean
/// equinox), the frame SGP4 works in.
public struct TEMEState: Sendable, Equatable {
    public var position: Vector3
    public var velocity: Vector3
}

/// One satellite set up for propagation. A value type: propagation keeps a
/// little integrator state for resonant deep-space orbits, so `propagate` is
/// mutating, and copies are independent.
public struct SGP4: Sendable {
    // Elements, in SGP4 units (radians, radians per minute).
    public private(set) var bstar = 0.0, ecco = 0.0, argpo = 0.0, inclo = 0.0, mo = 0.0
    public private(set) var noKozai = 0.0, noUnkozai = 0.0, nodeo = 0.0
    /// Epoch as a Julian date, split into a whole and a fraction for precision.
    public private(set) var jdEpoch = 0.0, jdEpochFraction = 0.0
    public let gravity: GravityModel
    /// "i" (improved, the default) or "a" (AFSPC compatibility mode).
    public let improvedMode: Bool

    // Near Earth.
    private var isimp = 0
    private var method: Character = "n"
    private var aycof = 0.0, con41 = 0.0, cc1 = 0.0, cc4 = 0.0, cc5 = 0.0, d2 = 0.0, d3 = 0.0, d4 = 0.0
    private var delmo = 0.0, eta = 0.0, argpdot = 0.0, omgcof = 0.0, sinmao = 0.0, t = 0.0
    private var t2cof = 0.0, t3cof = 0.0, t4cof = 0.0, t5cof = 0.0, x1mth2 = 0.0, x7thm1 = 0.0
    private var mdot = 0.0, nodedot = 0.0, xlcof = 0.0, xmcof = 0.0, nodecf = 0.0

    // Deep space.
    private var irez = 0
    private var d2201 = 0.0, d2211 = 0.0, d3210 = 0.0, d3222 = 0.0, d4410 = 0.0, d4422 = 0.0
    private var d5220 = 0.0, d5232 = 0.0, d5421 = 0.0, d5433 = 0.0, dedt = 0.0, del1 = 0.0
    private var del2 = 0.0, del3 = 0.0, didt = 0.0, dmdt = 0.0, dnodt = 0.0, domdt = 0.0
    private var e3 = 0.0, ee2 = 0.0, peo = 0.0, pgho = 0.0, pho = 0.0, pinco = 0.0, plo = 0.0
    private var se2 = 0.0, se3 = 0.0, sgh2 = 0.0, sgh3 = 0.0, sgh4 = 0.0, sh2 = 0.0, sh3 = 0.0
    private var si2 = 0.0, si3 = 0.0, sl2 = 0.0, sl3 = 0.0, sl4 = 0.0
    public private(set) var gsto = 0.0
    private var xfact = 0.0, xgh2 = 0.0, xgh3 = 0.0, xgh4 = 0.0, xh2 = 0.0, xh3 = 0.0
    private var xi2 = 0.0, xi3 = 0.0, xl2 = 0.0, xl3 = 0.0, xl4 = 0.0, xlamo = 0.0
    private var zmol = 0.0, zmos = 0.0, atime = 0.0, xli = 0.0, xni = 0.0

    // Gravity constants.
    public let radiusEarthKm: Double
    public let xke: Double
    private let tumin: Double, j2: Double, j3: Double, j4: Double, j3oj2: Double

    /// Semi-major axis in Earth radii, and apogee and perigee heights in
    /// Earth radii above the surface.
    public private(set) var a = 0.0, alta = 0.0, altp = 0.0

    /// True for orbits of 225 minutes or longer (SDP4, deep space).
    public var isDeepSpace: Bool { method == "d" }

    /// Sets up the propagator from mean elements.
    /// - Parameters:
    ///   - elements: the satellite's general perturbations elements.
    ///   - gravity: WGS-72 unless comparing with another tool.
    ///   - improvedMode: true for Vallado's improved mode (the default), false
    ///     for AFSPC compatibility mode.
    public init(elements: OrbitalElements, gravity: GravityModel = .wgs72, improvedMode: Bool = true) throws {
        self.gravity = gravity
        self.improvedMode = improvedMode
        let g = SGP4.gravityConstants(gravity)
        tumin = g.tumin; radiusEarthKm = g.radiusearthkm; xke = g.xke
        j2 = g.j2; j3 = g.j3; j4 = g.j4; j3oj2 = g.j3oj2

        let xpdotp = 1440.0 / (2.0 * Double.pi)
        let deg2rad = Double.pi / 180.0
        jdEpoch = elements.epochJulian.whole
        jdEpochFraction = elements.epochJulian.fraction
        try sgp4init(epoch: jdEpoch + jdEpochFraction - 2433281.5,
                     xbstar: elements.bstar,
                     xecco: elements.eccentricity,
                     xargpo: elements.argumentOfPericenterDegrees * deg2rad,
                     xinclo: elements.inclinationDegrees * deg2rad,
                     xmo: elements.meanAnomalyDegrees * deg2rad,
                     xnoKozai: elements.meanMotionRevsPerDay / xpdotp,
                     xnodeo: elements.raanDegrees * deg2rad)
    }

    /// Position and velocity at a number of minutes from the epoch.
    public mutating func propagate(minutesSinceEpoch tsince: Double) throws -> TEMEState {
        try sgp4(tsince)
    }

    /// Position and velocity at a Julian date (whole plus fraction).
    public mutating func propagate(julian: JulianDate) throws -> TEMEState {
        let minutes = (julian.whole - jdEpoch) * 1440.0 + (julian.fraction - jdEpochFraction) * 1440.0
        return try sgp4(minutes)
    }

    /// Position and velocity at a date.
    public mutating func propagate(at date: Date) throws -> TEMEState {
        try propagate(julian: JulianDate(date))
    }

    // MARK: - Gravity constants

    static func gravityConstants(_ model: GravityModel)
        -> (tumin: Double, mus: Double, radiusearthkm: Double, xke: Double, j2: Double, j3: Double, j4: Double, j3oj2: Double) {
        switch model {
        case .wgs72old:
            let mus = 398600.79964, radius = 6378.135, xke = 0.0743669161
            let j2 = 0.001082616, j3 = -0.00000253881, j4 = -0.00000165597
            return (1.0 / xke, mus, radius, xke, j2, j3, j4, j3 / j2)
        case .wgs72:
            let mus = 398600.8, radius = 6378.135
            let xke = 60.0 / (radius * radius * radius / mus).squareRoot()
            let j2 = 0.001082616, j3 = -0.00000253881, j4 = -0.00000165597
            return (1.0 / xke, mus, radius, xke, j2, j3, j4, j3 / j2)
        case .wgs84:
            let mus = 398600.5, radius = 6378.137
            let xke = 60.0 / (radius * radius * radius / mus).squareRoot()
            let j2 = 0.00108262998905, j3 = -0.00000253215306, j4 = -0.00000161098761
            return (1.0 / xke, mus, radius, xke, j2, j3, j4, j3 / j2)
        }
    }

    // MARK: - dpper: deep-space long-period periodic terms

    private struct Periodics {
        var ep: Double, inclp: Double, nodep: Double, argpp: Double, mp: Double
    }

    private func dpper(t: Double, initializing: Bool, _ p: inout Periodics) {
        let twopi = 2.0 * Double.pi
        let zns = 1.19459e-5, zes = 0.01675, znl = 1.5835218e-4, zel = 0.05490

        var zm = zmos + zns * t
        if initializing { zm = zmos }
        var zf = zm + 2.0 * zes * sin(zm)
        var sinzf = sin(zf)
        var f2 = 0.5 * sinzf * sinzf - 0.25
        var f3 = -0.5 * sinzf * cos(zf)
        let ses = se2 * f2 + se3 * f3
        let sis = si2 * f2 + si3 * f3
        let sls = sl2 * f2 + sl3 * f3 + sl4 * sinzf
        let sghs = sgh2 * f2 + sgh3 * f3 + sgh4 * sinzf
        let shs = sh2 * f2 + sh3 * f3

        zm = zmol + znl * t
        if initializing { zm = zmol }
        zf = zm + 2.0 * zel * sin(zm)
        sinzf = sin(zf)
        f2 = 0.5 * sinzf * sinzf - 0.25
        f3 = -0.5 * sinzf * cos(zf)
        let sel = ee2 * f2 + e3 * f3
        let sil = xi2 * f2 + xi3 * f3
        let sll = xl2 * f2 + xl3 * f3 + xl4 * sinzf
        let sghl = xgh2 * f2 + xgh3 * f3 + xgh4 * sinzf
        let shll = xh2 * f2 + xh3 * f3

        var pe = ses + sel
        var pinc = sis + sil
        var pl = sls + sll
        var pgh = sghs + sghl
        var ph = shs + shll

        guard !initializing else { return }
        pe -= peo
        pinc -= pinco
        pl -= plo
        pgh -= pgho
        ph -= pho
        p.inclp += pinc
        p.ep += pe
        let sinip = sin(p.inclp)
        let cosip = cos(p.inclp)

        if p.inclp >= 0.2 {
            ph /= sinip
            pgh -= cosip * ph
            p.argpp += pgh
            p.nodep += ph
            p.mp += pl
        } else {
            // Lyddane modification for low inclinations.
            let sinop = sin(p.nodep)
            let cosop = cos(p.nodep)
            var alfdp = sinip * sinop
            var betdp = sinip * cosop
            let dalf = ph * cosop + pinc * cosip * sinop
            let dbet = -ph * sinop + pinc * cosip * cosop
            alfdp += dalf
            betdp += dbet
            p.nodep = fmod(p.nodep, twopi)
            if p.nodep < 0.0 && !improvedMode { p.nodep += twopi }
            var xls = p.mp + p.argpp + cosip * p.nodep
            let dls = pl + pgh - pinc * p.nodep * sinip
            xls += dls
            let xnoh = p.nodep
            p.nodep = atan2(alfdp, betdp)
            if p.nodep < 0.0 && !improvedMode { p.nodep += twopi }
            if abs(xnoh - p.nodep) > Double.pi {
                if p.nodep < xnoh { p.nodep += twopi } else { p.nodep -= twopi }
            }
            p.mp += pl
            p.argpp = xls - p.mp - cosip * p.nodep
        }
    }

    // MARK: - dscom: deep-space common terms

    private struct Common {
        var snodm = 0.0, cnodm = 0.0, sinim = 0.0, cosim = 0.0, sinomm = 0.0, cosomm = 0.0
        var day = 0.0, em = 0.0, emsq = 0.0, gam = 0.0, rtemsq = 0.0
        var s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0, s5 = 0.0, s6 = 0.0, s7 = 0.0
        var ss1 = 0.0, ss2 = 0.0, ss3 = 0.0, ss4 = 0.0, ss5 = 0.0, ss6 = 0.0, ss7 = 0.0
        var sz1 = 0.0, sz2 = 0.0, sz3 = 0.0, sz11 = 0.0, sz12 = 0.0, sz13 = 0.0
        var sz21 = 0.0, sz22 = 0.0, sz23 = 0.0, sz31 = 0.0, sz32 = 0.0, sz33 = 0.0
        var nm = 0.0
        var z1 = 0.0, z2 = 0.0, z3 = 0.0, z11 = 0.0, z12 = 0.0, z13 = 0.0
        var z21 = 0.0, z22 = 0.0, z23 = 0.0, z31 = 0.0, z32 = 0.0, z33 = 0.0
    }

    /// Fills the lunar-solar terms kept on the propagator and returns the
    /// rest for dsinit.
    private mutating func dscom(epoch: Double, ep: Double, argpp: Double, tc: Double, inclp: Double,
                                nodep: Double, np: Double) -> Common {
        let zes = 0.01675, zel = 0.05490, c1ss = 2.9864797e-6, c1l = 4.7968065e-7
        let zsinis = 0.39785416, zcosis = 0.91744867, zcosgs = 0.1945905, zsings = -0.98088458
        let twopi = 2.0 * Double.pi
        var c = Common()

        c.nm = np
        c.em = ep
        c.snodm = sin(nodep)
        c.cnodm = cos(nodep)
        c.sinomm = sin(argpp)
        c.cosomm = cos(argpp)
        c.sinim = sin(inclp)
        c.cosim = cos(inclp)
        c.emsq = c.em * c.em
        let betasq = 1.0 - c.emsq
        c.rtemsq = betasq.squareRoot()

        peo = 0.0; pinco = 0.0; plo = 0.0; pgho = 0.0; pho = 0.0
        c.day = epoch + 18261.5 + tc / 1440.0
        let xnodce = fmod(4.5236020 - 9.2422029e-4 * c.day, twopi)
        let stem = sin(xnodce)
        let ctem = cos(xnodce)
        let zcosil = 0.91375164 - 0.03568096 * ctem
        let zsinil = (1.0 - zcosil * zcosil).squareRoot()
        let zsinhl = 0.089683511 * stem / zsinil
        let zcoshl = (1.0 - zsinhl * zsinhl).squareRoot()
        c.gam = 5.8351514 + 0.0019443680 * c.day
        var zx = 0.39785416 * stem / zsinil
        let zy = zcoshl * ctem + 0.91744867 * zsinhl * stem
        zx = atan2(zx, zy)
        zx = c.gam + zx - xnodce
        let zcosgl = cos(zx)
        let zsingl = sin(zx)

        var zcosg = zcosgs, zsing = zsings, zcosi = zcosis, zsini = zsinis
        var zcosh = c.cnodm, zsinh = c.snodm
        var cc = c1ss
        let xnoi = 1.0 / c.nm

        for lsflg in 1...2 {
            let a1 = zcosg * zcosh + zsing * zcosi * zsinh
            let a3 = -zsing * zcosh + zcosg * zcosi * zsinh
            let a7 = -zcosg * zsinh + zsing * zcosi * zcosh
            let a8 = zsing * zsini
            let a9 = zsing * zsinh + zcosg * zcosi * zcosh
            let a10 = zcosg * zsini
            let a2 = c.cosim * a7 + c.sinim * a8
            let a4 = c.cosim * a9 + c.sinim * a10
            let a5 = -c.sinim * a7 + c.cosim * a8
            let a6 = -c.sinim * a9 + c.cosim * a10

            let x1 = a1 * c.cosomm + a2 * c.sinomm
            let x2 = a3 * c.cosomm + a4 * c.sinomm
            let x3 = -a1 * c.sinomm + a2 * c.cosomm
            let x4 = -a3 * c.sinomm + a4 * c.cosomm
            let x5 = a5 * c.sinomm
            let x6 = a6 * c.sinomm
            let x7 = a5 * c.cosomm
            let x8 = a6 * c.cosomm

            c.z31 = 12.0 * x1 * x1 - 3.0 * x3 * x3
            c.z32 = 24.0 * x1 * x2 - 6.0 * x3 * x4
            c.z33 = 12.0 * x2 * x2 - 3.0 * x4 * x4
            c.z1 = 3.0 * (a1 * a1 + a2 * a2) + c.z31 * c.emsq
            c.z2 = 6.0 * (a1 * a3 + a2 * a4) + c.z32 * c.emsq
            c.z3 = 3.0 * (a3 * a3 + a4 * a4) + c.z33 * c.emsq
            c.z11 = -6.0 * a1 * a5 + c.emsq * (-24.0 * x1 * x7 - 6.0 * x3 * x5)
            let z12a = -6.0 * (a1 * a6 + a3 * a5)
            let z12b = -24.0 * (x2 * x7 + x1 * x8) - 6.0 * (x3 * x6 + x4 * x5)
            c.z12 = z12a + c.emsq * z12b
            c.z13 = -6.0 * a3 * a6 + c.emsq * (-24.0 * x2 * x8 - 6.0 * x4 * x6)
            c.z21 = 6.0 * a2 * a5 + c.emsq * (24.0 * x1 * x5 - 6.0 * x3 * x7)
            let z22a = 6.0 * (a4 * a5 + a2 * a6)
            let z22b = 24.0 * (x2 * x5 + x1 * x6) - 6.0 * (x4 * x7 + x3 * x8)
            c.z22 = z22a + c.emsq * z22b
            c.z23 = 6.0 * a4 * a6 + c.emsq * (24.0 * x2 * x6 - 6.0 * x4 * x8)
            c.z1 = c.z1 + c.z1 + betasq * c.z31
            c.z2 = c.z2 + c.z2 + betasq * c.z32
            c.z3 = c.z3 + c.z3 + betasq * c.z33
            c.s3 = cc * xnoi
            c.s2 = -0.5 * c.s3 / c.rtemsq
            c.s4 = c.s3 * c.rtemsq
            c.s1 = -15.0 * c.em * c.s4
            c.s5 = x1 * x3 + x2 * x4
            c.s6 = x2 * x3 + x1 * x4
            c.s7 = x2 * x4 - x1 * x3

            if lsflg == 1 {
                // Solar terms done; save them and set up the lunar terms.
                c.ss1 = c.s1; c.ss2 = c.s2; c.ss3 = c.s3; c.ss4 = c.s4
                c.ss5 = c.s5; c.ss6 = c.s6; c.ss7 = c.s7
                c.sz1 = c.z1; c.sz2 = c.z2; c.sz3 = c.z3
                c.sz11 = c.z11; c.sz12 = c.z12; c.sz13 = c.z13
                c.sz21 = c.z21; c.sz22 = c.z22; c.sz23 = c.z23
                c.sz31 = c.z31; c.sz32 = c.z32; c.sz33 = c.z33
                zcosg = zcosgl
                zsing = zsingl
                zcosi = zcosil
                zsini = zsinil
                zcosh = zcoshl * c.cnodm + zsinhl * c.snodm
                zsinh = c.snodm * zcoshl - c.cnodm * zsinhl
                cc = c1l
            }
        }

        zmol = fmod(4.7199672 + 0.22997150 * c.day - c.gam, twopi)
        zmos = fmod(6.2565837 + 0.017201977 * c.day, twopi)

        // Solar terms.
        se2 = 2.0 * c.ss1 * c.ss6
        se3 = 2.0 * c.ss1 * c.ss7
        si2 = 2.0 * c.ss2 * c.sz12
        si3 = 2.0 * c.ss2 * (c.sz13 - c.sz11)
        sl2 = -2.0 * c.ss3 * c.sz2
        sl3 = -2.0 * c.ss3 * (c.sz3 - c.sz1)
        sl4 = -2.0 * c.ss3 * (-21.0 - 9.0 * c.emsq) * zes
        sgh2 = 2.0 * c.ss4 * c.sz32
        sgh3 = 2.0 * c.ss4 * (c.sz33 - c.sz31)
        sgh4 = -18.0 * c.ss4 * zes
        sh2 = -2.0 * c.ss2 * c.sz22
        sh3 = -2.0 * c.ss2 * (c.sz23 - c.sz21)

        // Lunar terms.
        ee2 = 2.0 * c.s1 * c.s6
        e3 = 2.0 * c.s1 * c.s7
        xi2 = 2.0 * c.s2 * c.z12
        xi3 = 2.0 * c.s2 * (c.z13 - c.z11)
        xl2 = -2.0 * c.s3 * c.z2
        xl3 = -2.0 * c.s3 * (c.z3 - c.z1)
        xl4 = -2.0 * c.s3 * (-21.0 - 9.0 * c.emsq) * zel
        xgh2 = 2.0 * c.s4 * c.z32
        xgh3 = 2.0 * c.s4 * (c.z33 - c.z31)
        xgh4 = -18.0 * c.s4 * zel
        xh2 = -2.0 * c.s2 * c.z22
        xh3 = -2.0 * c.s2 * (c.z23 - c.z21)
        return c
    }

    // MARK: - dsinit: deep-space resonance setup

    private struct Mean {
        var em: Double, argpm: Double, inclm: Double, mm: Double, nm: Double, nodem: Double
    }

    private mutating func dsinit(c: Common, t: Double, tc: Double, mdotIn: Double, xpidot: Double,
                                 eccsq: Double, m: inout Mean) -> Double {
        let twopi = 2.0 * Double.pi
        let q22 = 1.7891679e-6, q31 = 2.1460748e-6, q33 = 2.2123015e-7
        let root22 = 1.7891679e-6, root44 = 7.3636953e-9, root54 = 2.1765803e-9
        let rptim = 4.37526908801129966e-3
        let root32 = 3.7393792e-7, root52 = 1.1428639e-7
        let x2o3 = 2.0 / 3.0, znl = 1.5835218e-4, zns = 1.19459e-5
        var emsq = c.emsq
        let cosim = c.cosim, sinim = c.sinim

        // Is the orbit resonant?
        irez = 0
        if m.nm < 0.0052359877 && m.nm > 0.0034906585 { irez = 1 }
        if m.nm >= 8.26e-3 && m.nm <= 9.24e-3 && m.em >= 0.5 { irez = 2 }

        // Solar terms.
        let ses = c.ss1 * zns * c.ss5
        let sis = c.ss2 * zns * (c.sz11 + c.sz13)
        let sls = -zns * c.ss3 * (c.sz1 + c.sz3 - 14.0 - 6.0 * emsq)
        let sghs = c.ss4 * zns * (c.sz31 + c.sz33 - 6.0)
        var shs = -zns * c.ss2 * (c.sz21 + c.sz23)
        if m.inclm < 5.2359877e-2 || m.inclm > Double.pi - 5.2359877e-2 { shs = 0.0 }
        if sinim != 0.0 { shs /= sinim }
        let sgs = sghs - cosim * shs

        // Lunar terms.
        dedt = ses + c.s1 * znl * c.s5
        didt = sis + c.s2 * znl * (c.z11 + c.z13)
        dmdt = sls - znl * c.s3 * (c.z1 + c.z3 - 14.0 - 6.0 * emsq)
        let sghl = c.s4 * znl * (c.z31 + c.z33 - 6.0)
        var shll = -znl * c.s2 * (c.z21 + c.z23)
        if m.inclm < 5.2359877e-2 || m.inclm > Double.pi - 5.2359877e-2 { shll = 0.0 }
        domdt = sgs + sghl
        dnodt = shs
        if sinim != 0.0 {
            domdt -= cosim / sinim * shll
            dnodt += shll / sinim
        }

        // Deep-space resonance effects.
        var dndt = 0.0
        let theta = fmod(gsto + tc * rptim, twopi)
        m.em += dedt * t
        m.inclm += didt * t
        m.argpm += domdt * t
        m.nodem += dnodt * t
        m.mm += dmdt * t

        guard irez != 0 else { return dndt }
        let aonv = pow(m.nm / xke, x2o3)

        if irez == 2 {
            // Geopotential resonance for 12-hour orbits.
            let cosisq = cosim * cosim
            let emo = m.em
            m.em = ecco
            let emsqo = emsq
            emsq = eccsq
            let em = m.em
            let eoc = em * emsq
            let g201 = -0.306 - (em - 0.64) * 0.440
            var g211: Double, g310: Double, g322: Double, g410: Double, g422: Double, g520: Double
            if em <= 0.65 {
                g211 = 3.616 - 13.2470 * em + 16.2900 * emsq
                g310 = -19.302 + 117.3900 * em - 228.4190 * emsq + 156.5910 * eoc
                g322 = -18.9068 + 109.7927 * em - 214.6334 * emsq + 146.5816 * eoc
                g410 = -41.122 + 242.6940 * em - 471.0940 * emsq + 313.9530 * eoc
                g422 = -146.407 + 841.8800 * em - 1629.014 * emsq + 1083.4350 * eoc
                g520 = -532.114 + 3017.977 * em - 5740.032 * emsq + 3708.2760 * eoc
            } else {
                g211 = -72.099 + 331.819 * em - 508.738 * emsq + 266.724 * eoc
                g310 = -346.844 + 1582.851 * em - 2415.925 * emsq + 1246.113 * eoc
                g322 = -342.585 + 1554.908 * em - 2366.899 * emsq + 1215.972 * eoc
                g410 = -1052.797 + 4758.686 * em - 7193.992 * emsq + 3651.957 * eoc
                g422 = -3581.690 + 16178.110 * em - 24462.770 * emsq + 12422.520 * eoc
                if em > 0.715 {
                    g520 = -5149.66 + 29936.92 * em - 54087.36 * emsq + 31324.56 * eoc
                } else {
                    g520 = 1464.74 - 4664.75 * em + 3763.64 * emsq
                }
            }
            var g533: Double, g521: Double, g532: Double
            if em < 0.7 {
                g533 = -919.22770 + 4988.6100 * em - 9064.7700 * emsq + 5542.21 * eoc
                g521 = -822.71072 + 4568.6173 * em - 8491.4146 * emsq + 5337.524 * eoc
                g532 = -853.66600 + 4690.2500 * em - 8624.7700 * emsq + 5341.4 * eoc
            } else {
                g533 = -37995.780 + 161616.52 * em - 229838.20 * emsq + 109377.94 * eoc
                g521 = -51752.104 + 218913.95 * em - 309468.16 * emsq + 146349.42 * eoc
                g532 = -40023.880 + 170470.89 * em - 242699.48 * emsq + 115605.82 * eoc
            }

            let sini2 = sinim * sinim
            let f220 = 0.75 * (1.0 + 2.0 * cosim + cosisq)
            let f221 = 1.5 * sini2
            let f321 = 1.875 * sinim * (1.0 - 2.0 * cosim - 3.0 * cosisq)
            let f322 = -1.875 * sinim * (1.0 + 2.0 * cosim - 3.0 * cosisq)
            let f441 = 35.0 * sini2 * f220
            let f442 = 39.3750 * sini2 * sini2
            let f522a = sini2 * (1.0 - 2.0 * cosim - 5.0 * cosisq)
            let f522b = 0.33333333 * (-2.0 + 4.0 * cosim + 6.0 * cosisq)
            let f522 = 9.84375 * sinim * (f522a + f522b)
            let f523a = 4.92187512 * sini2 * (-2.0 - 4.0 * cosim + 10.0 * cosisq)
            let f523b = 6.56250012 * (1.0 + 2.0 * cosim - 3.0 * cosisq)
            let f523 = sinim * (f523a + f523b)
            let f542 = 29.53125 * sinim * (2.0 - 8.0 * cosim + cosisq * (-12.0 + 8.0 * cosim + 10.0 * cosisq))
            let f543 = 29.53125 * sinim * (-2.0 - 8.0 * cosim + cosisq * (12.0 + 8.0 * cosim - 10.0 * cosisq))

            let xno2 = m.nm * m.nm
            let ainv2 = aonv * aonv
            var temp1 = 3.0 * xno2 * ainv2
            var temp = temp1 * root22
            d2201 = temp * f220 * g201
            d2211 = temp * f221 * g211
            temp1 *= aonv
            temp = temp1 * root32
            d3210 = temp * f321 * g310
            d3222 = temp * f322 * g322
            temp1 *= aonv
            temp = 2.0 * temp1 * root44
            d4410 = temp * f441 * g410
            d4422 = temp * f442 * g422
            temp1 *= aonv
            temp = temp1 * root52
            d5220 = temp * f522 * g520
            d5232 = temp * f523 * g532
            temp = 2.0 * temp1 * root54
            d5421 = temp * f542 * g521
            d5433 = temp * f543 * g533
            xlamo = fmod(mo + nodeo + nodeo - theta - theta, twopi)
            xfact = mdotIn + dmdt + 2.0 * (nodedot + dnodt - rptim) - noUnkozai
            m.em = emo
            emsq = emsqo
        }

        if irez == 1 {
            // Synchronous resonance (one-day orbits).
            let g200 = 1.0 + emsq * (-2.5 + 0.8125 * emsq)
            let g310 = 1.0 + 2.0 * emsq
            let g300 = 1.0 + emsq * (-6.0 + 6.60937 * emsq)
            let f220 = 0.75 * (1.0 + cosim) * (1.0 + cosim)
            let f311 = 0.9375 * sinim * sinim * (1.0 + 3.0 * cosim) - 0.75 * (1.0 + cosim)
            var f330 = 1.0 + cosim
            f330 = 1.875 * f330 * f330 * f330
            del1 = 3.0 * m.nm * m.nm * aonv * aonv
            del2 = 2.0 * del1 * f220 * g200 * q22
            del3 = 3.0 * del1 * f330 * g300 * q33 * aonv
            del1 = del1 * f311 * g310 * q31 * aonv
            xlamo = fmod(mo + nodeo + argpo - theta, twopi)
            xfact = mdotIn + xpidot - rptim + dmdt + domdt + dnodt - noUnkozai
        }

        // Initialize the integrator.
        xli = xlamo
        xni = noUnkozai
        atime = 0.0
        m.nm = noUnkozai + dndt
        dndt = 0.0
        return dndt
    }

    // MARK: - dspace: deep-space secular and resonance terms

    private mutating func dspace(t: Double, tc: Double, m: inout Mean) {
        let twopi = 2.0 * Double.pi
        let fasx2 = 0.13130908, fasx4 = 2.8843198, fasx6 = 0.37448087
        let g22 = 5.7686396, g32 = 0.95240898, g44 = 1.8014998, g52 = 1.0508330, g54 = 4.4108898
        let rptim = 4.37526908801129966e-3
        let stepp = 720.0, stepn = -720.0, step2 = 259200.0

        var dndt = 0.0
        let theta = fmod(gsto + tc * rptim, twopi)
        m.em += dedt * t
        m.inclm += didt * t
        m.argpm += domdt * t
        m.nodem += dnodt * t
        m.mm += dmdt * t

        guard irez != 0 else { return }
        var ft = 0.0
        // Restart the integrator from the epoch when going the other way, or
        // to a time nearer the epoch than the last one.
        if atime == 0.0 || t * atime <= 0.0 || abs(t) < abs(atime) {
            atime = 0.0
            xni = noUnkozai
            xli = xlamo
        }
        let delt = t > 0.0 ? stepp : stepn

        var xndt = 0.0, xldot = 0.0, xnddt = 0.0
        while true {
            if irez != 2 {
                // Near-synchronous resonance terms.
                xndt = del1 * sin(xli - fasx2) + del2 * sin(2.0 * (xli - fasx4)) + del3 * sin(3.0 * (xli - fasx6))
                xldot = xni + xfact
                xnddt = del1 * cos(xli - fasx2) + 2.0 * del2 * cos(2.0 * (xli - fasx4))
                    + 3.0 * del3 * cos(3.0 * (xli - fasx6))
                xnddt *= xldot
            } else {
                // Near half-day resonance terms.
                let xomi = argpo + argpdot * atime
                let x2omi = xomi + xomi
                let x2li = xli + xli
                var n = d2201 * sin(x2omi + xli - g22)
                n += d2211 * sin(xli - g22)
                n += d3210 * sin(xomi + xli - g32)
                n += d3222 * sin(-xomi + xli - g32)
                n += d4410 * sin(x2omi + x2li - g44)
                n += d4422 * sin(x2li - g44)
                n += d5220 * sin(xomi + xli - g52)
                n += d5232 * sin(-xomi + xli - g52)
                n += d5421 * sin(xomi + x2li - g54)
                n += d5433 * sin(-xomi + x2li - g54)
                xndt = n
                xldot = xni + xfact
                var dd = d2201 * cos(x2omi + xli - g22)
                dd += d2211 * cos(xli - g22)
                dd += d3210 * cos(xomi + xli - g32)
                dd += d3222 * cos(-xomi + xli - g32)
                dd += d5220 * cos(xomi + xli - g52)
                dd += d5232 * cos(-xomi + xli - g52)
                var d4 = d4410 * cos(x2omi + x2li - g44)
                d4 += d4422 * cos(x2li - g44)
                d4 += d5421 * cos(xomi + x2li - g54)
                d4 += d5433 * cos(-xomi + x2li - g54)
                dd += 2.0 * d4
                xnddt = dd * xldot
            }
            if abs(t - atime) >= stepp {
                xli = xli + xldot * delt + xndt * step2
                xni = xni + xndt * delt + xnddt * step2
                atime += delt
            } else {
                ft = t - atime
                break
            }
        }

        m.nm = xni + xndt * ft + xnddt * ft * ft * 0.5
        let xl = xli + xldot * ft + xndt * ft * ft * 0.5
        if irez != 1 {
            m.mm = xl - 2.0 * m.nodem + 2.0 * theta
            dndt = m.nm - noUnkozai
        } else {
            m.mm = xl - m.nodem - m.argpm + theta
            dndt = m.nm - noUnkozai
        }
        m.nm = noUnkozai + dndt
    }

    // MARK: - initl and sgp4init

    private struct Initl {
        var ainv = 0.0, ao = 0.0, con42 = 0.0, cosio = 0.0, cosio2 = 0.0, eccsq = 0.0
        var omeosq = 0.0, posq = 0.0, rp = 0.0, rteosq = 0.0, sinio = 0.0
    }

    private mutating func initl(epoch: Double) -> Initl {
        var r = Initl()
        let x2o3 = 2.0 / 3.0
        r.eccsq = ecco * ecco
        r.omeosq = 1.0 - r.eccsq
        r.rteosq = r.omeosq.squareRoot()
        r.cosio = cos(inclo)
        r.cosio2 = r.cosio * r.cosio

        // Un-Kozai the mean motion.
        let ak = pow(xke / noKozai, x2o3)
        let d1 = 0.75 * j2 * (3.0 * r.cosio2 - 1.0) / (r.rteosq * r.omeosq)
        var del = d1 / (ak * ak)
        let adel = ak * (1.0 - del * del - del * (1.0 / 3.0 + 134.0 * del * del / 81.0))
        del = d1 / (adel * adel)
        noUnkozai = noKozai / (1.0 + del)

        r.ao = pow(xke / noUnkozai, x2o3)
        r.sinio = sin(inclo)
        let po = r.ao * r.omeosq
        r.con42 = 1.0 - 5.0 * r.cosio2
        con41 = -r.con42 - r.cosio2 - r.cosio2
        r.ainv = 1.0 / r.ao
        r.posq = po * po
        r.rp = r.ao * (1.0 - ecco)
        method = "n"
        gsto = SiderealTime.gmst(julianUT1: epoch + 2433281.5)
        return r
    }

    private mutating func sgp4init(epoch: Double, xbstar: Double, xecco: Double, xargpo: Double,
                                   xinclo: Double, xmo: Double, xnoKozai: Double, xnodeo: Double) throws {
        let temp4 = 1.5e-12
        bstar = xbstar
        ecco = xecco
        argpo = xargpo
        inclo = xinclo
        mo = xmo
        noKozai = xnoKozai
        nodeo = xnodeo

        let ss = 78.0 / radiusEarthKm + 1.0
        let qzms2ttemp = (120.0 - 78.0) / radiusEarthKm
        let qzms2t = qzms2ttemp * qzms2ttemp * qzms2ttemp * qzms2ttemp
        let x2o3 = 2.0 / 3.0
        t = 0.0

        let il = initl(epoch: epoch)
        a = pow(noUnkozai * tumin, -2.0 / 3.0)
        alta = a * (1.0 + ecco) - 1.0
        altp = a * (1.0 - ecco) - 1.0

        // The original's test is always true; kept for the same structure.
        if il.omeosq >= 0.0 || noUnkozai >= 0.0 {
            isimp = 0
            if il.rp < 220.0 / radiusEarthKm + 1.0 { isimp = 1 }
            var sfour = ss
            var qzms24 = qzms2t
            let perige = (il.rp - 1.0) * radiusEarthKm

            // For perigees below 156 km, s and qoms2t are altered.
            if perige < 156.0 {
                sfour = perige - 78.0
                if perige < 98.0 { sfour = 20.0 }
                let qzms24temp = (120.0 - sfour) / radiusEarthKm
                qzms24 = qzms24temp * qzms24temp * qzms24temp * qzms24temp
                sfour = sfour / radiusEarthKm + 1.0
            }
            let pinvsq = 1.0 / il.posq
            let tsi = 1.0 / (il.ao - sfour)
            eta = il.ao * ecco * tsi
            let etasq = eta * eta
            let eeta = ecco * eta
            let psisq = abs(1.0 - etasq)
            let coef = qzms24 * pow(tsi, 4.0)
            let coef1 = coef / pow(psisq, 3.5)
            let cc2a = il.ao * (1.0 + 1.5 * etasq + eeta * (4.0 + etasq))
            let cc2b = 0.375 * j2 * tsi / psisq * con41 * (8.0 + 3.0 * etasq * (8.0 + etasq))
            let cc2 = coef1 * noUnkozai * (cc2a + cc2b)
            cc1 = bstar * cc2
            var cc3 = 0.0
            if ecco > 1.0e-4 { cc3 = -2.0 * coef * tsi * j3oj2 * noUnkozai * il.sinio / ecco }
            x1mth2 = 1.0 - il.cosio2
            let cc4a = eta * (2.0 + 0.5 * etasq) + ecco * (0.5 + 2.0 * etasq)
            let cc4b = -3.0 * con41 * (1.0 - 2.0 * eeta + etasq * (1.5 - 0.5 * eeta))
            let cc4c = 0.75 * x1mth2 * (2.0 * etasq - eeta * (1.0 + etasq)) * cos(2.0 * argpo)
            cc4 = 2.0 * noUnkozai * coef1 * il.ao * il.omeosq * (cc4a - j2 * tsi / (il.ao * psisq) * (cc4b + cc4c))
            cc5 = 2.0 * coef1 * il.ao * il.omeosq * (1.0 + 2.75 * (etasq + eeta) + eeta * etasq)
            let cosio4 = il.cosio2 * il.cosio2
            let temp1 = 1.5 * j2 * pinvsq * noUnkozai
            let temp2 = 0.5 * temp1 * j2 * pinvsq
            let temp3 = -0.46875 * j4 * pinvsq * pinvsq * noUnkozai
            mdot = noUnkozai + 0.5 * temp1 * il.rteosq * con41
                + 0.0625 * temp2 * il.rteosq * (13.0 - 78.0 * il.cosio2 + 137.0 * cosio4)
            argpdot = -0.5 * temp1 * il.con42 + 0.0625 * temp2 * (7.0 - 114.0 * il.cosio2 + 395.0 * cosio4)
                + temp3 * (3.0 - 36.0 * il.cosio2 + 49.0 * cosio4)
            let xhdot1 = -temp1 * il.cosio
            nodedot = xhdot1 + (0.5 * temp2 * (4.0 - 19.0 * il.cosio2) + 2.0 * temp3 * (3.0 - 7.0 * il.cosio2)) * il.cosio
            let xpidot = argpdot + nodedot
            omgcof = bstar * cc3 * cos(argpo)
            xmcof = 0.0
            if ecco > 1.0e-4 { xmcof = -x2o3 * coef * bstar / eeta }
            nodecf = 3.5 * il.omeosq * xhdot1 * cc1
            t2cof = 1.5 * cc1
            if abs(il.cosio + 1.0) > 1.5e-12 {
                xlcof = -0.25 * j3oj2 * il.sinio * (3.0 + 5.0 * il.cosio) / (1.0 + il.cosio)
            } else {
                xlcof = -0.25 * j3oj2 * il.sinio * (3.0 + 5.0 * il.cosio) / temp4
            }
            aycof = -0.5 * j3oj2 * il.sinio
            let delmotemp = 1.0 + eta * cos(mo)
            delmo = delmotemp * delmotemp * delmotemp
            sinmao = sin(mo)
            x7thm1 = 7.0 * il.cosio2 - 1.0

            // Deep-space initialization.
            if 2.0 * Double.pi / noUnkozai >= 225.0 {
                method = "d"
                isimp = 1
                let tc = 0.0
                let c = dscom(epoch: epoch, ep: ecco, argpp: argpo, tc: tc, inclp: inclo, nodep: nodeo, np: noUnkozai)
                var p = Periodics(ep: ecco, inclp: inclo, nodep: nodeo, argpp: argpo, mp: mo)
                dpper(t: t, initializing: true, &p)
                ecco = p.ep; inclo = p.inclp; nodeo = p.nodep; argpo = p.argpp; mo = p.mp
                var mean = Mean(em: c.em, argpm: 0.0, inclm: inclo, mm: 0.0, nm: c.nm, nodem: 0.0)
                _ = dsinit(c: c, t: t, tc: tc, mdotIn: mdot, xpidot: xpidot, eccsq: il.eccsq, m: &mean)
            }

            // Set variables if not deep space.
            if isimp != 1 {
                let cc1sq = cc1 * cc1
                d2 = 4.0 * il.ao * tsi * cc1sq
                let temp = d2 * tsi * cc1 / 3.0
                d3 = (17.0 * il.ao + sfour) * temp
                d4 = 0.5 * temp * il.ao * tsi * (221.0 * il.ao + 31.0 * sfour) * cc1
                t3cof = d2 + 2.0 * cc1sq
                t4cof = 0.25 * (3.0 * d3 + cc1 * (12.0 * d2 + 10.0 * cc1sq))
                t5cof = 0.2 * (3.0 * d4 + 12.0 * cc1 * d3 + 6.0 * d2 * d2 + 15.0 * cc1sq * (2.0 * d2 + cc1sq))
            }
        }

        // The original propagates once to zero here and keeps going whatever
        // the result; so does this, so the error shows on the first real call.
        _ = try? sgp4(0.0)
    }

    // MARK: - sgp4

    private mutating func sgp4(_ tsince: Double) throws -> TEMEState {
        let temp4 = 1.5e-12
        let twopi = 2.0 * Double.pi
        let x2o3 = 2.0 / 3.0
        let vkmpersec = radiusEarthKm * xke / 60.0

        t = tsince

        // Secular gravity and atmospheric drag.
        let xmdf = mo + mdot * t
        let argpdf = argpo + argpdot * t
        let nodedf = nodeo + nodedot * t
        var argpm = argpdf
        var mm = xmdf
        let t2 = t * t
        var nodem = nodedf + nodecf * t2
        var tempa = 1.0 - cc1 * t
        var tempe = bstar * cc4 * t
        var templ = t2cof * t2

        if isimp != 1 {
            let delomg = omgcof * t
            let delmtemp = 1.0 + eta * cos(xmdf)
            let delm = xmcof * (delmtemp * delmtemp * delmtemp - delmo)
            let temp = delomg + delm
            mm = xmdf + temp
            argpm = argpdf - temp
            let t3 = t2 * t
            let t4 = t3 * t
            tempa = tempa - d2 * t2 - d3 * t3 - d4 * t4
            tempe += bstar * cc5 * (sin(mm) - sinmao)
            templ = templ + t3cof * t3 + t4 * (t4cof + t * t5cof)
        }

        var nm = noUnkozai
        var em = ecco
        var inclm = inclo
        if method == "d" {
            var mean = Mean(em: em, argpm: argpm, inclm: inclm, mm: mm, nm: nm, nodem: nodem)
            dspace(t: t, tc: t, m: &mean)
            em = mean.em; argpm = mean.argpm; inclm = mean.inclm; mm = mean.mm; nm = mean.nm; nodem = mean.nodem
        }

        if nm <= 0.0 { throw SGP4Error.meanMotionNotPositive }
        let am = pow(xke / nm, x2o3) * tempa * tempa
        nm = xke / pow(am, 1.5)
        em -= tempe

        if em >= 1.0 || em < -0.001 { throw SGP4Error.eccentricityOutOfRange }
        if em < 1.0e-6 { em = 1.0e-6 }
        mm += noUnkozai * templ
        var xlm = mm + argpm + nodem
        nodem = fmod(nodem, twopi)
        argpm = fmod(argpm, twopi)
        xlm = fmod(xlm, twopi)
        mm = fmod(xlm - argpm - nodem, twopi)

        // Lunar-solar periodics.
        let sinim = sin(inclm)
        let cosim = cos(inclm)
        var ep = em
        var xincp = inclm
        var argpp = argpm
        var nodep = nodem
        var mp = mm
        var sinip = sinim
        var cosip = cosim
        if method == "d" {
            var p = Periodics(ep: ep, inclp: xincp, nodep: nodep, argpp: argpp, mp: mp)
            dpper(t: t, initializing: false, &p)
            ep = p.ep; xincp = p.inclp; nodep = p.nodep; argpp = p.argpp; mp = p.mp
            if xincp < 0.0 {
                xincp = -xincp
                nodep += Double.pi
                argpp -= Double.pi
            }
            if ep < 0.0 || ep > 1.0 { throw SGP4Error.perturbedEccentricityOutOfRange }
        }

        // Long-period periodics.
        if method == "d" {
            sinip = sin(xincp)
            cosip = cos(xincp)
            aycof = -0.5 * j3oj2 * sinip
            if abs(cosip + 1.0) > 1.5e-12 {
                xlcof = -0.25 * j3oj2 * sinip * (3.0 + 5.0 * cosip) / (1.0 + cosip)
            } else {
                xlcof = -0.25 * j3oj2 * sinip * (3.0 + 5.0 * cosip) / temp4
            }
        }
        let axnl = ep * cos(argpp)
        var temp = 1.0 / (am * (1.0 - ep * ep))
        let aynl = ep * sin(argpp) + temp * aycof
        let xl = mp + argpp + nodep + temp * xlcof * axnl

        // Solve Kepler's equation.
        let u = fmod(xl - nodep, twopi)
        var eo1 = u
        var tem5 = 9999.9
        var ktr = 1
        var sineo1 = 0.0, coseo1 = 0.0
        while abs(tem5) >= 1.0e-12 && ktr <= 10 {
            sineo1 = sin(eo1)
            coseo1 = cos(eo1)
            tem5 = 1.0 - coseo1 * axnl - sineo1 * aynl
            tem5 = (u - aynl * coseo1 + axnl * sineo1 - eo1) / tem5
            if abs(tem5) >= 0.95 { tem5 = tem5 > 0.0 ? 0.95 : -0.95 }
            eo1 += tem5
            ktr += 1
        }

        // Short-period preliminary quantities.
        let ecose = axnl * coseo1 + aynl * sineo1
        let esine = axnl * sineo1 - aynl * coseo1
        let el2 = axnl * axnl + aynl * aynl
        let pl = am * (1.0 - el2)
        if pl < 0.0 { throw SGP4Error.semilatusRectumNegative }

        let rl = am * (1.0 - ecose)
        let rdotl = am.squareRoot() * esine / rl
        let rvdotl = pl.squareRoot() / rl
        let betal = (1.0 - el2).squareRoot()
        temp = esine / (1.0 + betal)
        let sinu = am / rl * (sineo1 - aynl - axnl * temp)
        let cosu = am / rl * (coseo1 - axnl + aynl * temp)
        var su = atan2(sinu, cosu)
        let sin2u = (cosu + cosu) * sinu
        let cos2u = 1.0 - 2.0 * sinu * sinu
        temp = 1.0 / pl
        let temp1 = 0.5 * j2 * temp
        let temp2 = temp1 * temp

        if method == "d" {
            let cosisq = cosip * cosip
            con41 = 3.0 * cosisq - 1.0
            x1mth2 = 1.0 - cosisq
            x7thm1 = 7.0 * cosisq - 1.0
        }
        let mrt = rl * (1.0 - 1.5 * temp2 * betal * con41) + 0.5 * temp1 * x1mth2 * cos2u
        su -= 0.25 * temp2 * x7thm1 * sin2u
        let xnode = nodep + 1.5 * temp2 * cosip * sin2u
        let xinc = xincp + 1.5 * temp2 * cosip * sinip * cos2u
        let mvt = rdotl - nm * temp1 * x1mth2 * sin2u / xke
        let rvdot = rvdotl + nm * temp1 * (x1mth2 * cos2u + 1.5 * con41) / xke

        // Orientation vectors.
        let sinsu = sin(su), cossu = cos(su)
        let snod = sin(xnode), cnod = cos(xnode)
        let sini = sin(xinc), cosi = cos(xinc)
        let xmx = -snod * cosi
        let xmy = cnod * cosi
        let ux = xmx * sinsu + cnod * cossu
        let uy = xmy * sinsu + snod * cossu
        let uz = sini * sinsu
        let vx = xmx * cossu - cnod * sinsu
        let vy = xmy * cossu - snod * sinsu
        let vz = sini * cossu

        let position = Vector3(mrt * ux * radiusEarthKm, mrt * uy * radiusEarthKm, mrt * uz * radiusEarthKm)
        let velocity = Vector3((mvt * ux + rvdot * vx) * vkmpersec,
                               (mvt * uy + rvdot * vy) * vkmpersec,
                               (mvt * uz + rvdot * vz) * vkmpersec)
        if mrt < 1.0 { throw SGP4Error.decayed }
        return TEMEState(position: position, velocity: velocity)
    }
}
