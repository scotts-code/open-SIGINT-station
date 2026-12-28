// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import CDSPCore
import Foundation

/// Morse code (CW) to text, 5 to 60 words a minute.
///
/// Finds the keyed carriers in the band and reads each one, so a box may
/// hold several signals. See `MorseReader` for how the keying is read.
public struct CWDecoder: SignalDecoder {
    public static let id = "cw"
    /// Id of the decoder that gives one message a character, for live text.
    public static let liveID = "cw-live"

    public let descriptor: DecoderDescriptor
    let byCharacter: Bool

    /// Most signals read at once, strongest first.
    static let maximumSignals = 12

    /// - Parameter byCharacter: one message for each character, its time
    ///   offset the character's start, so overlapping windows of a live
    ///   signal can be joined without losing or repeating any. It follows
    ///   the strongest signal only. Otherwise every signal is read, with
    ///   one message for each stretch between long pauses.
    public init(byCharacter: Bool = false) {
        self.byCharacter = byCharacter
        descriptor = DecoderDescriptor(
            id: byCharacter ? Self.liveID : Self.id, name: "CW (Morse)", modes: ["cw", "amateur"], minimumSampleRate: 500,
            summary: "Morse code to text, 5 to 60 words a minute, several signals at once"
        )
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        var found: [(carrier: Carrier, line: MorseLine)] = []
        for carrier in Self.carriers(input.block.samples, sampleRate: input.block.sampleRate,
                                     from: input.lowerHz - fc, to: input.upperHz - fc).prefix(byCharacter ? 1 : Self.maximumSignals) {
            let iq = Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: carrier.offsetHz,
                                        outputRate: MorseReader.sampleRate)
            for line in MorseReader(iq: iq, noiseDensity: carrier.noiseDensity).lines() where line.isPlausible {
                found.append((carrier, line))
            }
        }
        return found.flatMap { messages($0.line, frequencyHz: fc + $0.carrier.offsetHz) }.sorted { $0.timeOffset < $1.timeOffset }
    }

    private func messages(_ line: MorseLine, frequencyHz: Double) -> [DecodedMessage] {
        // Reported as FT8 and WSPR do, in 2500 Hz, for the key-down level.
        let snr = 10 * log10(max(line.signalToDensity / 2_500, 1e-9))
        let speed = String(Int(line.wordsPerMinute.rounded()))
        guard byCharacter else {
            return [DecodedMessage(decoderID: Self.id, timeOffset: line.symbols[0].start, frequencyHz: frequencyHz, snrDB: snr,
                                   text: line.text, fields: ["wpm": speed])]
        }
        return line.symbols.map { s in
            DecodedMessage(decoderID: Self.liveID, timeOffset: s.start, frequencyHz: frequencyHz, snrDB: snr, text: s.text,
                           fields: ["wpm": speed, "end": String(format: "%.3f", s.end - s.start), "word": s.startsWord ? "true" : "false"])
        }
    }

    // MARK: Finding carriers

    struct Carrier: Equatable {
        /// From the center of the samples, hertz.
        var offsetHz: Double
        /// Power in one spectrum bin, for comparing carriers.
        var power: Double
        /// Noise power per hertz beside it.
        var noiseDensity: Double
    }

    /// Peaks of the averaged spectrum between two offsets, strongest first.
    static func carriers(_ iq: [Float], sampleRate: Double, from lo: Double, to hi: Double) -> [Carrier] {
        let count = iq.count / 2
        // Bins of 2.5 to 5 Hz, or as fine as the samples allow.
        var size = 64
        while sampleRate / Double(size) > 5, size * 2 <= count { size *= 2 }
        guard size <= count, let fft = dsp_fft_create(Int32(size)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        let window = (0 ..< size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 0.5) / Double(size))) }
        let windowPower = window.reduce(0.0) { $0 + Double($1 * $1) }
        var spectrum = [Double](repeating: 0, count: size)
        var buffer = [Float](repeating: 0, count: 2 * size), out = buffer
        var pieces = 0, start = 0
        while start + size <= count {
            for i in 0 ..< size {
                buffer[2 * i] = iq[2 * (start + i)] * window[i]
                buffer[2 * i + 1] = iq[2 * (start + i) + 1] * window[i]
            }
            dsp_fft_forward(fft, buffer, &out)
            for i in 0 ..< size { spectrum[i] += Double(out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1]) }
            pieces += 1
            start += size / 2
        }
        // Power per hertz.
        let scale = 1 / (Double(pieces) * windowPower * sampleRate)
        let bin = sampleRate / Double(size)
        let first = max(-size / 2, Int((lo / bin).rounded(.up))), last = min(size / 2 - 1, Int((hi / bin).rounded(.down)))
        guard last - first >= 4 else { return [] }
        let density = (first ... last).map { spectrum[($0 + size) % size] * scale }

        func noise(near i: Int) -> Double {
            let reach = Int(500 / bin)
            let near = density[max(0, i - reach) ... min(density.count - 1, i + reach)].sorted()
            return near[near.count * 3 / 10]
        }
        // An average of few pieces is uneven: ask for more above the noise.
        let factor = 1.6 + 6 / Double(pieces).squareRoot()
        var peaks: [Carrier] = []
        for i in density.indices where i > 0 && i < density.count - 1 && density[i] >= density[i - 1] && density[i] > density[i + 1] {
            let (a, b, c) = (density[i - 1], density[i], density[i + 1])
            let bend = a - 2 * b + c
            let shift = bend < 0 ? 0.5 * (a - c) / bend : 0
            peaks.append(Carrier(offsetHz: (Double(first + i) + min(0.5, max(-0.5, shift))) * bin, power: b, noiseDensity: 0))
        }
        peaks.sort { $0.power > $1.power }
        var out2: [Carrier] = []
        for var peak in peaks where out2.count < maximumSignals {
            // Keying spreads a signal: weaker peaks close to a strong one belong to it.
            if out2.contains(where: { belongs(peak, to: $0) }) { continue }
            peak.noiseDensity = noise(near: Int((peak.offsetHz / bin).rounded()) - first)
            guard peak.power > factor * peak.noiseDensity else { continue }
            out2.append(peak)
        }
        return out2
    }

    private static func belongs(_ weak: Carrier, to strong: Carrier) -> Bool {
        let apart = abs(weak.offsetHz - strong.offsetHz)
        let down = 10 * log10(strong.power / max(weak.power, 1e-30))
        return apart < 40 || (apart < 100 && down > 12) || (apart < 400 && down > 20)
    }
}
