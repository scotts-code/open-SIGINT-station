// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A minimal synthetic IQ scene with known truth, for this module's tests.
/// The project's full generator (with ground-truth export and receiver
/// models) lives in the synthesis module; this one only has to be simple and
/// exact.
struct IQFixture {
    let sampleRate: Double
    let count: Int
    private(set) var i: [Double]
    private(set) var q: [Double]
    private var rng: FixtureRandom

    /// Complex white Gaussian noise of total power `noiseDBFS` (0 for none).
    init(sampleRate: Double, duration: Double, noiseDBFS: Double?, seed: UInt64 = 1) {
        self.sampleRate = sampleRate
        count = Int(duration * sampleRate)
        i = [Double](repeating: 0, count: count)
        q = [Double](repeating: 0, count: count)
        rng = FixtureRandom(seed: seed)
        if let n = noiseDBFS {
            let sigma = (pow(10, n / 10) / 2).squareRoot()
            for k in 0 ..< count {
                i[k] = sigma * rng.gaussian()
                q[k] = sigma * rng.gaussian()
            }
        }
    }

    var samples: [Float] {
        var out = [Float](repeating: 0, count: 2 * count)
        for k in 0 ..< count {
            out[2 * k] = Float(i[k])
            out[2 * k + 1] = Float(q[k])
        }
        return out
    }

    /// Noise power in dBFS a full-band receiver sees, per hertz.
    static func density(noiseDBFS: Double, sampleRate: Double) -> Double { pow(10, noiseDBFS / 10) / sampleRate }

    mutating func addTone(frequency: Double, powerDBFS: Double, phase: Double = 0.3, from: Double = 0, to: Double? = nil) {
        let a = pow(10, powerDBFS / 20)
        let k0 = Int(from * sampleRate), k1 = min(count, Int((to ?? Double(count) / sampleRate) * sampleRate))
        for k in k0 ..< k1 {
            let p = 2 * Double.pi * frequency * Double(k) / sampleRate + phase
            i[k] += a * cos(p)
            q[k] += a * sin(p)
        }
    }

    /// A pulse whose leading 50% point is at `toa` and trailing 50% point at
    /// `toa + width`, with raised-cosine edges whose 10-90% time is `rise`,
    /// optionally chirped (Hz/s, centered on the pulse).
    mutating func addPulse(toa: Double, width: Double, frequency: Double, powerDBFS: Double, rise: Double,
                           chirp: Double = 0, phase: Double = 0) {
        let a = pow(10, powerDBFS / 20)
        // A raised-cosine ramp over T has its 10-90% points 0.5903 T apart.
        let ramp = rise / 0.5903
        let start = toa - ramp / 2, end = toa + width + ramp / 2
        let k0 = max(0, Int((start * sampleRate).rounded(.down))), k1 = min(count - 1, Int((end * sampleRate).rounded(.up)))
        guard k0 <= k1 else { return }
        let mid = toa + width / 2
        for k in k0 ... k1 {
            let t = Double(k) / sampleRate
            var env = 1.0
            if t < toa + ramp / 2 { env = 0.5 * (1 - cos(Double.pi * max(0, t - start) / ramp)) }
            if t > toa + width - ramp / 2 { env = min(env, 0.5 * (1 - cos(Double.pi * max(0, end - t) / ramp))) }
            if t < start || t > end { env = 0 }
            let tau = t - mid
            let p = 2 * Double.pi * (frequency * t + 0.5 * chirp * tau * tau) + phase
            i[k] += a * env * cos(p)
            q[k] += a * env * sin(p)
        }
    }

    /// A sawtooth linear FM sweep: from `start` at `rate` Hz/s for
    /// `sweepDuration`, repeating every `period`, beginning at `t0`.
    mutating func addSweeps(start: Double, rate: Double, sweepDuration: Double, period: Double, t0: Double, powerDBFS: Double) {
        let a = pow(10, powerDBFS / 20)
        var ts = t0
        while ts < Double(count) / sampleRate {
            let k0 = Int(ts * sampleRate), k1 = min(count, Int((ts + sweepDuration) * sampleRate))
            if k0 < k1 {
                for k in k0 ..< k1 {
                    let tau = Double(k) / sampleRate - ts
                    let p = 2 * Double.pi * (start * tau + 0.5 * rate * tau * tau)
                    i[k] += a * cos(p)
                    q[k] += a * sin(p)
                }
            }
            ts += period
        }
    }
}

/// SplitMix64 with Box-Muller, deterministic on every platform.
struct FixtureRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-300), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}
