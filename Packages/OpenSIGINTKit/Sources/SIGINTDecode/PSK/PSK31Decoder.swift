// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// PSK31 (two-phase, 31.25 bits a second) to text.
///
/// Finds narrow signals in the band, follows each one's phase, and reads
/// the bits as whether the phase turned over between two symbols.
public struct PSK31Decoder: SignalDecoder {
    public static let id = "psk31"
    /// Id of the decoder that gives one message a character, for live text.
    public static let liveID = "psk31-live"

    public let descriptor: DecoderDescriptor
    let byCharacter: Bool

    public static let baud = 31.25
    /// Most signals read at once, strongest first.
    static let maximumSignals = 12
    /// Fewest characters worth showing.
    static let fewest = 5
    /// Seconds a character needs after its start: the longest code, the
    /// zeros after it, and the phase around it.
    public static let tail = 1.0

    /// - Parameter byCharacter: one message for each character, its time
    ///   offset the character's start, following the strongest signal only.
    ///   Otherwise every signal is read, with one message for each line.
    public init(byCharacter: Bool = false) {
        self.byCharacter = byCharacter
        descriptor = DecoderDescriptor(
            id: byCharacter ? Self.liveID : Self.id, name: "PSK31", modes: ["psk31", "amateur"], minimumSampleRate: 250,
            summary: "PSK31 keyboard text, several signals at once"
        )
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        let lo = input.lowerHz - fc, hi = input.upperHz - fc, most = byCharacter ? 1 : Self.maximumSignals
        let found = TextStream.read(input.block, overlap: 3, tail: Self.tail, sameSignalHz: 8) { samples in
            Self.signals(samples, sampleRate: input.block.sampleRate, from: lo, to: hi, most: most)
        }
        return TextStream.messages(found, id: descriptor.id, byCharacter: byCharacter, centerHz: fc)
    }

    /// Every readable signal between two offsets, strongest first.
    static func signals(_ iq: [Float], sampleRate: Double, from lo: Double, to hi: Double, most: Int) -> [TextReading] {
        guard let spectrum = AveragedSpectrum(iq, sampleRate: sampleRate, from: lo, to: hi) else { return [] }
        var out: [TextReading] = []
        for peak in peaks(spectrum) {
            if out.contains(where: { abs($0.offsetHz - peak.offset) < 25 }) { continue }
            guard let reading = read(iq, sampleRate: sampleRate, near: peak.offset, noiseDensity: peak.noise),
                  !out.contains(where: { abs($0.offsetHz - reading.offsetHz) < 25 }) else { continue }
            out.append(reading)
            if out.count >= most { break }
        }
        return out
    }

    /// Places about as wide as a PSK31 signal with more power than the noise.
    static func peaks(_ spectrum: AveragedSpectrum) -> [(offset: Double, noise: Double)] {
        let density = spectrum.density, bin = spectrum.bin
        let half = max(1, Int(20 / bin)), apart = max(1, Int(25 / bin)), reach = Int(500 / bin)
        var sums = [0.0]
        for d in density { sums.append(sums[sums.count - 1] + d) }
        let smooth = density.indices.map { i -> Double in
            let a = max(0, i - half), b = min(density.count, i + half + 1)
            return (sums[b] - sums[a]) / Double(b - a)
        }
        let factor = 1.2 + 1.5 / Double(spectrum.pieces).squareRoot()
        var found: [(offset: Double, noise: Double, power: Double)] = []
        for i in smooth.indices {
            let near = max(0, i - apart) ... min(smooth.count - 1, i + apart)
            guard !near.contains(where: { smooth[$0] > smooth[i] || (smooth[$0] == smooth[i] && $0 < i) }) else { continue }
            let around = density[max(0, i - reach) ... min(density.count - 1, i + reach)].sorted()
            let floor = around[around.count / 4]
            if smooth[i] > factor * floor { found.append((Double(spectrum.first + i) * bin, floor, smooth[i])) }
        }
        return found.sorted { $0.power > $1.power }.prefix(40).map { ($0.offset, $0.noise) }
    }

    // MARK: Reading one signal

    /// Samples a symbol while reading.
    private static let perSymbol = 16

    /// - Parameter offset: where the signal is, to about 12 Hz.
    static func read(_ iq: [Float], sampleRate: Double, near offset: Double, noiseDensity: Double) -> TextReading? {
        let rate = baud * Double(perSymbol)
        var shift = offset
        var filtered = matched(Resampler.baseband(iq, sampleRate: sampleRate, shiftHz: shift, outputRate: rate))
        guard filtered.count / 2 > 40 * perSymbol, let error = frequencyError(filtered, sampleRate: rate) else { return nil }
        shift += error
        filtered = matched(Resampler.baseband(iq, sampleRate: sampleRate, shiftHz: shift, outputRate: rate))

        // The amplitude dips wherever the phase turns over, which gives the timing.
        var c = 0.0, s = 0.0, sum = 0.0
        for k in 0 ..< filtered.count / 2 {
            let p = Double(filtered[2 * k] * filtered[2 * k] + filtered[2 * k + 1] * filtered[2 * k + 1])
            let angle = 2 * Double.pi * Double(k % perSymbol) / Double(perSymbol)
            c += p * cos(angle)
            s += p * sin(angle)
            sum += p
        }
        guard sum > 0, 2 * (c * c + s * s).squareRoot() / sum > 0.02 else { return nil }
        var first = atan2(s, c) / (2 * Double.pi) * Double(perSymbol)
        if first < 0 { first += Double(perSymbol) }
        let count = (filtered.count / 2 - 1 - Int(first.rounded(.up))) / perSymbol
        guard count > 40 else { return nil }
        let symbols = (0 ..< count).map { k -> (re: Double, im: Double) in
            let at = first + Double(k * perSymbol), i = Int(at), part = at - Double(i)
            func value(_ j: Int) -> Double { Double(filtered[2 * i + j]) * (1 - part) + Double(filtered[2 * i + 2 + j]) * part }
            return (value(0), value(1))
        }
        let (bits, quality, power, amplitude) = demodulate(symbols)

        // The matched filter passes noise 1/(1.5 symbols) wide.
        let noise = noiseDensity * baud * 2 / 3
        let start = first / rate, symbol = 1 / baud
        var level = 0.0, known: [TextCharacter] = [], knownBits = 0, allBits = 0
        // Mean amplitude where the phase turned over, and where it stayed.
        var turned = (sum: 0.0, count: 0), stayed = turned
        for found in Varicode.psk31.read(bits) {
            let sure = found.bits.reduce(0.0) { $0 + quality[$1] } / Double(found.bits.count)
            func mean(_ reach: Int) -> Double {
                let part = power[max(0, found.bits.lowerBound - reach) ..< min(count, found.bits.upperBound + reach)]
                return part.reduce(0, +) / Double(part.count)
            }
            let strength = mean(2), own = power[max(0, found.bits.lowerBound - 1) ..< min(count, found.bits.upperBound + 1)]
            let heard = Double(own.filter { $0 > 1.1 * noise }.count) / Double(own.count)
            // Noise before and after a signal, or while it fades away, is no text.
            guard sure > 0.7, heard > 0.7, strength > 2.2 * noise, strength > 0.1 * mean(16) else { continue }
            // A transmission ends with a steady carrier, which is no character.
            if found.bits.count > Varicode.psk31.longest, found.bits.allSatisfy({ bits[$0] }) { continue }
            allBits += found.bits.count + 2
            guard let number = found.number else { continue }
            knownBits += found.bits.count + 2
            level += strength
            for k in max(1, found.bits.lowerBound - 1) ..< min(count, found.bits.upperBound + 1) {
                let mean = (amplitude[k - 1] + amplitude[k]) / 2
                if bits[k] { stayed = (stayed.sum + mean, stayed.count + 1) } else { turned = (turned.sum + mean, turned.count + 1) }
            }
            let from = start + (Double(found.bits.lowerBound) - 0.5) * symbol
            known.append(TextCharacter(number: number, start: from, end: from + (Double(found.bits.count) + 1) * symbol))
        }
        // Other two-phase signals give codes that are no characters.
        guard known.count >= fewest, Double(knownBits) > 0.85 * Double(allBits) else { return nil }
        // The phase turns over while the signal is there, not in the gaps of a
        // Morse signal: real text gives 0.9 and more, Morse about a half.
        let (atTurns, between) = (turned.sum / Double(max(1, turned.count)), stayed.sum / Double(max(1, stayed.count)))
        guard atTurns > 0.7 * between else { return nil }
        let snr = 10 * log10(max(level / Double(known.count) - noise, 1e-30) / max(noiseDensity * 2_500, 1e-30))
        return TextReading(offsetHz: shift, snrDB: snr, characters: known)
    }

    /// Passes a symbol's own shape: a raised cosine two symbols long, with a
    /// gain of 1 for a steady carrier.
    private static func matched(_ iq: [Float]) -> [Float] {
        let half = perSymbol
        let taps: [Float] = (-half ... half).map { (k: Int) -> Float in
            let shape: Double = (1 + cos(Double.pi * Double(k) / Double(half))) / 2
            return Float(shape / Double(half))
        }
        var out = [Float](repeating: 0, count: iq.count)
        dsp_text_filter(iq, Int32(iq.count / 2), taps, Int32(half), &out)
        return out
    }

    /// Hertz the carrier is off: squaring takes the turns of the phase away
    /// and leaves a line at twice the error. Nil when there is no such line.
    private static func frequencyError(_ iq: [Float], sampleRate: Double) -> Double? {
        let n = iq.count / 2
        var size = 4_096
        while size < 2 * n { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        var squared = [Float](repeating: 0, count: 2 * size), out = squared, sum: Float = 0
        for k in 0 ..< n {
            let re = iq[2 * k], im = iq[2 * k + 1]
            squared[2 * k] = re * re - im * im
            squared[2 * k + 1] = 2 * re * im
            sum += re * re + im * im
        }
        dsp_fft_forward(fft, squared, &out)
        let reach = Int(24 / sampleRate * Double(size))
        var best = 0, most: Float = 0
        for b in -reach ... reach {
            let i = (b + size) % size, p = out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1]
            if p > most { (best, most) = (b, p) }
        }
        guard most.squareRoot() > 0.08 * sum else { return nil }
        return Double(best) * sampleRate / Double(size) / 2
    }

    /// Bits, how surely each neighborhood holds a two-phase signal (about
    /// 0.3 for noise, 1 for a clean one), and the power of each symbol. Bit `k` is true when
    /// the phase stayed between symbols `k - 1` and `k`.
    static func demodulate(_ symbols: [(re: Double, im: Double)]) -> (bits: [Bool], quality: [Double], power: [Double], amplitude: [Double]) {
        let n = symbols.count, reach = 10
        let squares = symbols.map { ($0.re * $0.re - $0.im * $0.im, 2 * $0.re * $0.im) }
        // The phase at each symbol comes from its neighbors only, so that
        // noise does not look like signal.
        var along = [Double](repeating: 0, count: n), across = along, before = (1.0, 0.0)
        for k in 0 ..< n {
            var a = 0.0, b = 0.0
            for j in max(0, k - reach) ... min(n - 1, k + reach) where j != k {
                let w = 1 - Double(abs(j - k)) / Double(reach + 1)
                a += w * squares[j].0
                b += w * squares[j].1
            }
            let angle = atan2(b, a) / 2
            var turn = (cos(angle), sin(angle))
            // Half the angle leaves two choices: go on from the last one.
            if turn.0 * before.0 + turn.1 * before.1 < 0 { turn = (-turn.0, -turn.1) }
            before = turn
            along[k] = symbols[k].re * turn.0 + symbols[k].im * turn.1
            across[k] = symbols[k].im * turn.0 - symbols[k].re * turn.1
        }
        func smooth(_ x: (Int) -> Double, _ reach: Int) -> [Double] {
            var sums = [0.0]
            for k in 0 ..< n { sums.append(sums[k] + x(k)) }
            return (0 ..< n).map { k in
                let a = max(0, k - reach), b = min(n, k + reach + 1)
                return (sums[b] - sums[a]) / Double(b - a)
            }
        }
        let level = smooth({ abs(along[$0]) }, 6)
        // Each symbol leaks a sixth of itself into the next ones, so the
        // best whole sequence is chosen, not each symbol alone.
        let leak = 1.0 / 6
        var scores = (up: along[0], down: -along[0])
        var fromUp = [(up: Bool, down: Bool)](repeating: (true, true), count: n)
        for k in 1 ..< n {
            let cost = 2 * leak * level[k]
            let up = (scores.up - cost, scores.down + cost), down = (scores.up + cost, scores.down - cost)
            fromUp[k] = (up.0 >= up.1, down.0 >= down.1)
            scores = (max(up.0, up.1) + 2 * along[k], max(down.0, down.1) - 2 * along[k])
        }
        var signs = [Bool](repeating: false, count: n)
        signs[n - 1] = scores.up >= scores.down
        for k in stride(from: n - 1, to: 0, by: -1) { signs[k - 1] = signs[k] ? fromUp[k].up : fromUp[k].down }
        // What is left when the sequence, as it should have arrived, is taken away.
        func sign(_ k: Int) -> Double { k < 0 || k >= n ? 0 : signs[k] ? 1 : -1 }
        let rest = smooth({ k in
            let expected = level[k] * (sign(k) + leak * (sign(k - 1) + sign(k + 1)))
            return (along[k] - expected) * (along[k] - expected) + across[k] * across[k]
        }, 10)
        let all = smooth({ along[$0] * along[$0] + across[$0] * across[$0] }, 10)
        // Each symbol without the leak of its neighbors.
        let amplitude = (0 ..< n).map { k in along[k] * sign(k) / (1 + leak * sign(k) * (sign(k - 1) + sign(k + 1))) }
        return ((0 ..< n).map { $0 > 0 && signs[$0] == signs[$0 - 1] }, (0 ..< n).map { max(0, 1 - rest[$0] / max(all[$0], 1e-30)) },
                symbols.map { $0.re * $0.re + $0.im * $0.im }, amplitude)
    }
}

/// PSK31 waveforms, for test signals.
public enum PSK31Modulator {
    /// Adds a text to interleaved I/Q, with `idle` symbols of phase turns
    /// before it and half as many after, then a steady carrier.
    public static func add(_ text: String, to iq: inout [Float], sampleRate: Double, offsetHz: Double, startTime: Double, idle: Int = 32,
                           gain: (_ time: Double) -> Double) {
        let bits = [Bool](repeating: false, count: idle) + Varicode.psk31.bits(text) + [Bool](repeating: false, count: idle / 2)
            + [Bool](repeating: true, count: idle / 2)
        var signs = [1.0]
        for bit in bits { signs.append(bit ? signs[signs.count - 1] : -signs[signs.count - 1]) }
        for k in max(0, Int((startTime * sampleRate).rounded(.up))) ..< iq.count / 2 {
            let t = Double(k) / sampleRate, at = (t - startTime) * PSK31Decoder.baud, i = Int(at)
            guard i + 1 < signs.count else { return }
            let w = (1 + cos(Double.pi * (at - Double(i)))) / 2
            let a = gain(t) * (signs[i] * w + signs[i + 1] * (1 - w)), phase = 2 * Double.pi * offsetHz * t
            iq[2 * k] += Float(a * cos(phase))
            iq[2 * k + 1] += Float(a * sin(phase))
        }
    }
}
