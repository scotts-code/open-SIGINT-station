// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Makes SELCAL calls for tests and examples.
public enum SELCALModulator {
    /// Lengths in seconds. The rules allow pairs of 0.75 to 1.25 s and a gap of 0.1 to 0.3 s.
    public struct Timing: Sendable {
        public var pair = 1.0
        public var gap = 0.2
        /// Carrier before and after the tones.
        public var lead = 0.3

        public init(pair: Double = 1, gap: Double = 0.2, lead: Double = 0.3) {
            (self.pair, self.gap, self.lead) = (pair, gap, lead)
        }
    }

    /// Adds a call to interleaved I/Q.
    /// - Parameters:
    ///   - carrierHz: the carrier, from the center of the samples.
    ///   - startTime: when the first pair starts, seconds.
    ///   - tone, carrier: amplitudes of each tone and of the carrier.
    ///   - bothSidebands: amplitude modulation, as on VHF; otherwise upper sideband with the carrier.
    ///   - error: the sender's tones are this much too high (0.001 is 0.1%).
    public static func add(_ code: String, to iq: inout [Float], sampleRate: Double, carrierHz: Double, startTime: Double,
                           tone: Double, carrier: Double, bothSidebands: Bool = false, error: Double = 0, timing: Timing = Timing()) {
        guard let hertz = SELCALCode.hertz(code) else { return }
        let second = startTime + timing.pair + timing.gap, end = second + timing.pair
        func line(_ hz: Double, _ amplitude: Double, _ from: Double, _ to: Double, _ phase: Double) {
            let a = max(0, Int(from * sampleRate)), b = min(iq.count / 2, Int(to * sampleRate))
            guard a < b else { return }
            for n in a ..< b {
                let turn = 2 * Double.pi * hz * Double(n) / sampleRate + phase
                iq[2 * n] += Float(amplitude * cos(turn))
                iq[2 * n + 1] += Float(amplitude * sin(turn))
            }
        }
        line(carrierHz, carrier, startTime - timing.lead, end + timing.lead, 0.4)
        for (i, f) in hertz.enumerated() {
            let (from, to) = i < 2 ? (startTime, startTime + timing.pair) : (second, end)
            line(carrierHz + f * (1 + error), tone, from, to, Double(i))
            if bothSidebands { line(carrierHz - f * (1 + error), tone, from, to, 0.8 - Double(i)) }
        }
    }
}
