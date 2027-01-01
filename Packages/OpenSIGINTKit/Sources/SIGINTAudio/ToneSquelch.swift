// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Tone squelch on narrowband FM: silence until one chosen access tone
/// (CTCSS) is under the sound. It looks for that tone alone, so it opens in
/// about half a second, where `CTCSSReader`, which has to tell all fifty
/// apart, takes up to two.
///
/// It compares the tone's phase in the two halves of its window, which
/// gives the frequency finely enough to keep out the tone next door.
public final class ToneSquelch {
    static let windowSeconds = 0.4
    static let hopSeconds = 0.1
    /// Share of the energy below about 300 Hz the tone must hold to open,
    /// and to stay open.
    static let openShare = 0.25, holdShare = 0.1
    /// The nearest standard tones are 2.3 Hz apart.
    static let largestOffsetHz = 1.0
    /// Hops in a row it takes to open and to close.
    static let hopsToOpen = 2, hopsToClose = 3
    /// The sound fades in and out this long, so opening doesn't click.
    static let fadeSeconds = 0.005

    public let tone: Double
    public let inputRate: Double
    public private(set) var isOpen = false

    private let decimation: Int
    private let rate: Double
    private let hop: Int
    private let taper: [Double]
    // Four one-pole low-passes in a row, about 300 Hz, as in CTCSSReader.
    private var poles = [Double](repeating: 0, count: 4)
    private let poleA: Double
    private var phase = 0
    private var accumulator = 0.0
    private var window: [Double] = []
    private var agreeing = 0
    private var gain: Float = 0

    public init(tone: Double, inputRate: Double) {
        self.tone = tone
        self.inputRate = inputRate
        decimation = max(1, Int((inputRate / 3_000).rounded(.down)))
        rate = inputRate / Double(decimation)
        let half = Int(rate * Self.windowSeconds / 2)
        hop = Int(rate * Self.hopSeconds)
        taper = CTCSSReader.hann(2 * half)
        poleA = 1 - exp(-2 * Double.pi * 300 / inputRate)
    }

    /// Starts again, closed: after a retune.
    public func reset() {
        poles = [Double](repeating: 0, count: 4)
        phase = 0
        accumulator = 0
        window.removeAll(keepingCapacity: true)
        agreeing = 0
        gain = 0
        isOpen = false
    }

    /// The sound with everything without the tone silenced.
    public func process(_ audio: [Float]) -> [Float] {
        let step = Float(1 / (Self.fadeSeconds * inputRate))
        var out = audio
        for index in out.indices {
            var x = Double(audio[index])
            for k in 0 ..< 4 {
                poles[k] += poleA * (x - poles[k])
                x = poles[k]
            }
            accumulator += x
            phase += 1
            if phase == decimation {
                window.append(accumulator / Double(decimation))
                phase = 0
                accumulator = 0
                if window.count == taper.count {
                    judge()
                    window.removeFirst(hop)
                }
            }
            gain = isOpen ? min(gain + step, 1) : max(gain - step, 0)
            out[index] = gain == 0 ? 0 : audio[index] * gain
        }
        return out
    }

    private func judge() {
        let (share, offset) = measure()
        let isThere = share >= (isOpen ? Self.holdShare : Self.openShare) && abs(offset) <= Self.largestOffsetHz
        // `agreeing` counts the hops that speak for a change.
        agreeing = isThere == isOpen ? 0 : agreeing + 1
        if agreeing >= (isOpen ? Self.hopsToClose : Self.hopsToOpen) {
            isOpen.toggle()
            agreeing = 0
        }
    }

    /// The tone's share of the window's energy, and how far off it is, Hz.
    private func measure() -> (share: Double, offset: Double) {
        let n = window.count, half = n / 2
        let mean = window.reduce(0, +) / Double(n)
        var energy = 0.0
        var whole = (re: 0.0, im: 0.0), first = whole, second = whole
        let w = 2 * Double.pi * tone / rate
        for index in 0 ..< n {
            let x = window[index] - mean
            energy += x * x
            let c = cos(w * Double(index)), s = -sin(w * Double(index))
            whole.re += x * taper[index] * c
            whole.im += x * taper[index] * s
            // Half a taper each, so both halves are weighed alike.
            let place = index < half ? index : index - half
            let y = x * taper[min(2 * place, n - 1)]
            if index < half {
                first.re += y * c
                first.im += y * s
            } else {
                second.re += y * c
                second.im += y * s
            }
        }
        guard energy > 1e-12 else { return (0, .infinity) }
        // A Hann taper halves the amplitude; a pure tone's power is N·E/2.
        let share = 2 * (whole.re * whole.re + whole.im * whole.im) / 0.25 / (Double(n) * energy)
        let turn = atan2(second.im * first.re - second.re * first.im, second.re * first.re + second.im * first.im)
        return (share, turn / (2 * Double.pi) * rate / Double(half))
    }
}
