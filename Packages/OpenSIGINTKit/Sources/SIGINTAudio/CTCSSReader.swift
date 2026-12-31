// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads the CTCSS ("PL") access tone under narrowband FM audio: the steady
/// low tone, 67 to 254.1 Hz, that repeaters and radios use to open their
/// squelch. It reports a standard tone only when it is sure (one tone
/// clearly strongest, in two windows running), and nothing otherwise.
///
/// Feed it demodulated FM audio, before any high-pass, at any rate. It
/// low-passes and decimates to about 3 kHz, then measures each standard tone
/// with a Goertzel filter over a 1 s window, every half second.
public final class CTCSSReader {
    /// The 50 standard CTCSS tones (EIA/TIA-603), Hz.
    public static let standardTones: [Double] = [
        67.0, 69.3, 71.9, 74.4, 77.0, 79.7, 82.5, 85.4, 88.5, 91.5,
        94.8, 97.4, 100.0, 103.5, 107.2, 110.9, 114.8, 118.8, 123.0, 127.3,
        131.8, 136.5, 141.3, 146.2, 151.4, 156.7, 159.8, 162.2, 165.5, 167.9,
        171.3, 173.8, 177.3, 179.9, 183.5, 186.2, 189.9, 192.8, 196.6, 199.5,
        203.5, 206.5, 210.7, 218.1, 225.7, 229.1, 233.6, 241.8, 250.3, 254.1,
    ]

    /// Share of the low band's energy the tone must hold.
    static let minimumShare = 0.2
    /// How many times stronger than any other tone (not next to it) it must be.
    static let minimumLead = 4.0
    /// How long a reading is kept after the tone stops being sure, seconds,
    /// so it doesn't flicker between words.
    static let holdSeconds = 2.0

    public let inputRate: Double
    private let decimation: Int
    private let rate: Double
    private let windowLength: Int
    private let hop: Int
    // Four one-pole low-passes in a row, about 300 Hz.
    private var poles = [Double](repeating: 0, count: 4)
    private let poleA: Double
    private var phase = 0
    private var accumulator = 0.0
    private var window: [Double] = []
    private let taper: [Double]
    private var candidate: Double?
    private var held: Double?
    private var heldAge = 0.0

    /// The tone it is sure of, Hz, or nil.
    public private(set) var tone: Double?

    public init(inputRate: Double) {
        self.inputRate = inputRate
        decimation = max(1, Int((inputRate / 3_000).rounded(.down)))
        rate = inputRate / Double(decimation)
        windowLength = Int(rate)
        hop = windowLength / 2
        poleA = 1 - exp(-2 * Double.pi * 300 / inputRate)
        window.reserveCapacity(windowLength)
        taper = Self.hann(windowLength)
    }

    /// Starts again: after a retune or a new signal.
    public func reset() {
        poles = [Double](repeating: 0, count: 4)
        phase = 0
        accumulator = 0
        window.removeAll(keepingCapacity: true)
        candidate = nil
        held = nil
        heldAge = 0
        tone = nil
    }

    /// Adds audio; returns the tone it is sure of after it, or nil.
    @discardableResult
    public func process(_ audio: [Float]) -> Double? {
        for sample in audio {
            var x = Double(sample)
            for k in 0 ..< 4 {
                poles[k] += poleA * (x - poles[k])
                x = poles[k]
            }
            accumulator += x
            phase += 1
            guard phase == decimation else { continue }
            let value = accumulator / Double(decimation)
            phase = 0
            accumulator = 0
            window.append(value)
            if window.count == windowLength {
                judge(Self.strongestTone(in: window, rate: rate, taper: taper))
                window.removeFirst(hop)
            }
        }
        return tone
    }

    private func judge(_ found: Double?) {
        let step = Double(hop) / rate
        if let found, found == candidate {
            held = found
            heldAge = 0
        } else {
            heldAge += step
            if heldAge > Self.holdSeconds { held = nil }
        }
        candidate = found
        tone = held
    }

    /// The standard tone that clearly dominates `samples`, or nil.
    static func hann(_ n: Int) -> [Double] {
        (0 ..< n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(max(n - 1, 1))) }
    }

    static func strongestTone(in samples: [Double], rate: Double, taper: [Double]? = nil) -> Double? {
        let n = samples.count
        guard n > 0 else { return nil }
        let mean = samples.reduce(0, +) / Double(n)
        let energy = samples.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        guard energy > 1e-12 else { return nil }
        let taper = taper ?? hann(n)
        let tapered = samples.indices.map { (samples[$0] - mean) * taper[$0] }
        let powers = standardTones.map { goertzelPower(tapered, frequency: $0, rate: rate) }
        guard let best = powers.indices.max(by: { powers[$0] < powers[$1] }) else { return nil }
        // A pure tone's power is about N·E/2, so this is its share of the energy.
        let share = 2 * powers[best] / (Double(n) * energy)
        guard share >= minimumShare else { return nil }
        let rival = powers.indices.filter { abs($0 - best) > 1 }.map { powers[$0] }.max() ?? 0
        guard powers[best] >= minimumLead * rival else { return nil }
        return standardTones[best]
    }

    /// |X(f)|² over a window already Hann-tapered (so a tone next door
    /// leaks less).
    static func goertzelPower(_ samples: [Double], frequency: Double, rate: Double) -> Double {
        let w = 2 * Double.pi * frequency / rate
        let coefficient = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for sample in samples {
            let s0 = sample + coefficient * s1 - s2
            s2 = s1
            s1 = s0
        }
        // A Hann taper halves a tone's amplitude: scale back to untapered.
        return (s1 * s1 + s2 * s2 - coefficient * s1 * s2) / 0.25
    }
}
