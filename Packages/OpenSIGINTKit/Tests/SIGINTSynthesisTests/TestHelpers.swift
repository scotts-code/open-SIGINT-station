// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTSynthesis

/// Complex sample n of an interleaved buffer.
func sample(_ samples: [Float], _ n: Int) -> (re: Double, im: Double) {
    (Double(samples[2 * n]), Double(samples[2 * n + 1]))
}

func magnitude(_ samples: [Float], _ n: Int) -> Double {
    let s = sample(samples, n)
    return (s.re * s.re + s.im * s.im).squareRoot()
}

/// Instantaneous frequency between samples n and n + 1, from the phase of
/// x[n+1] * conj(x[n]).
func instantaneousFrequency(_ samples: [Float], _ n: Int, sampleRate: Double) -> Double {
    let a = sample(samples, n)
    let b = sample(samples, n + 1)
    let re = b.re * a.re + b.im * a.im
    let im = b.im * a.re - b.re * a.im
    return atan2(im, re) * sampleRate / (2 * Double.pi)
}

/// Mean power of samples in a range.
func meanPower(_ samples: [Float], _ range: Range<Int>) -> Double {
    var total = 0.0
    for n in range {
        let s = sample(samples, n)
        total += s.re * s.re + s.im * s.im
    }
    return total / Double(range.count)
}

/// A scene with no noise around 0 Hz, for exact checks.
func quietScene(sampleRate: Double = 1_000_000, duration: Double = 0.01, emitters: [EmitterSpec]) -> SynthScene {
    SynthScene(sampleRate: sampleRate, centerFrequencyHz: 0, duration: duration, seed: 7, noisePowerDBFS: nil, emitters: emitters)
}
