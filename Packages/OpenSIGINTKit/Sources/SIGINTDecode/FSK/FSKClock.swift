// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// A two-tone signal as a value over time: above zero while the upper tone
/// is sent, below zero for the lower one, and near zero where that is not
/// clear. Each value is taken over one bit at a guessed speed.
struct FSKTrack {
    var values: [Double]
    /// Values a second.
    var rate: Double

    /// Share of the time one tone is clearly the one sent.
    var clarity: Double { values.isEmpty ? 0 : values.reduce(0) { $0 + abs($1) } / Double(values.count) }
}

/// Finds the speed of a two-tone signal from the moments it changes tone.
enum FSKClock {
    struct Line: Equatable {
        /// Bits a second.
        var baud: Double
        /// Power of the line over the mean of the lines around it.
        var strength: Double
    }

    /// Least strength of a line that is not chance: among thousands of lines
    /// of noise the strongest reaches about 10.
    static let clear = 20.0

    /// Spectrum of the changes of tone.
    private struct Spectrum {
        var power: [Double]
        /// Hertz from one value to the next, and values a true line is wide.
        var step: Double
        var width: Double

        init?(_ track: FSKTrack) {
            // A change as a pulse: how far the value moves over half a guessed bit.
            let reach = RTTYReader.steps / 2
            let n = track.values.count - reach
            guard n > 64 else { return nil }
            var size = 1_024
            while size < 2 * n, size < 1 << 20 { size *= 2 }
            let used = min(n, size)
            guard let fft = dsp_fft_create(Int32(size)) else { return nil }
            defer { dsp_fft_destroy(fft) }
            power = [Double](repeating: 0, count: size / 2)
            guard dsp_twotone_changes(fft, track.values, Int32(track.values.count), Int32(reach), Int32(size), &power) == 0 else { return nil }
            step = track.rate / Double(size)
            width = Double(size) / Double(used)
        }

        /// The strongest value at a frequency or close beside it, over the
        /// usual one from a third of `baud` to three times it.
        func strength(at hertz: Double, for baud: Double) -> Double {
            guard let range = range(baud / 3, 3 * baud) else { return 0 }
            let usual = max(power[range].reduce(0, +) / Double(range.count), 1e-30)
            let middle = hertz / step, reach = max(1, 0.7 * width)
            guard middle + reach + 2 < Double(power.count) else { return 0 }
            return (power[max(0, Int(middle - reach)) ... Int(middle + reach) + 1].max() ?? 0) / usual
        }

        /// The values between two frequencies.
        func range(_ lo: Double, _ hi: Double) -> ClosedRange<Int>? {
            let a = max(2, Int(lo / step)), b = min(power.count - 2, Int(hi / step))
            return b - a > 4 ? a ... b : nil
        }
    }

    /// Lines at which the changes of tone repeat, the strongest first.
    /// Changes that fall on a steady clock give a line at its speed and at
    /// each multiple of it.
    static func lines(_ track: FSKTrack, from lowest: Double, to highest: Double) -> [Line] {
        guard let spectrum = Spectrum(track), let range = spectrum.range(lowest, highest) else { return [] }
        let all = Array(spectrum.power[range])
        let usual = max(all.reduce(0, +) / Double(all.count), 1e-30), most = all.max() ?? 0
        let apart = max(2, Int(3 * spectrum.width))
        var found: [Line] = []
        for i in all.indices.dropFirst().dropLast() where all[i] > 0.1 * most && all[i] >= all[i - 1] && all[i] > all[i + 1] {
            let near = max(0, i - apart) ... min(all.count - 1, i + apart)
            guard !near.contains(where: { all[$0] > all[i] }) else { continue }
            // Between the values, from the amplitudes beside the peak.
            let (a, b, c) = (all[i - 1].squareRoot(), all[i].squareRoot(), all[i + 1].squareRoot())
            let curve = a - 2 * b + c, shift = curve == 0 ? 0 : 0.5 * (a - c) / curve
            found.append(Line(baud: (Double(range.lowerBound + i) + shift) * spectrum.step, strength: all[i] / usual))
        }
        return Array(found.sorted { $0.strength > $1.strength }.prefix(6))
    }

    /// Speeds that are in common use, bits a second.
    static let usual = [45.45, 50, 75, 100, 110, 150, 200, 300, 512, 600, 1_200, 1_600, 2_400, 3_200, 4_800, 9_600, 19_200]

    /// The speed of a signal read at about that speed, and the strength of its
    /// line. Fading moves the line of a weak signal a little; then a usual
    /// speed close by is taken, if the changes of tone fit it too.
    static func refine(_ track: FSKTrack, near baud: Double) -> Line? {
        guard let spectrum = Spectrum(track), let found = lines(track, from: 0.9 * baud, to: 1.1 * baud).first, abs(found.baud - baud) < 0.012 * baud else { return nil }
        let strength = spectrum.strength(at: found.baud, for: baud)
        if let usual = usual.first(where: { abs($0 - found.baud) < 0.01 * $0 }) {
            let there = spectrum.strength(at: usual, for: baud)
            if there > clear / 2, there > 0.3 * strength, abs(usual - found.baud) > spectrum.step * spectrum.width * 0.3 { return Line(baud: usual, strength: strength) }
        }
        return Line(baud: found.baud, strength: strength)
    }

    /// Whether changes that seem to come at `baud` really come at three times
    /// that, as with two bits of data in three of the clock: then the line at
    /// three times the speed stands above the ones either side of it.
    static func isThird(_ track: FSKTrack, baud: Double) -> Bool {
        guard let spectrum = Spectrum(track) else { return false }
        let (two, three, four) = (spectrum.strength(at: 2 * baud, for: 3 * baud), spectrum.strength(at: 3 * baud, for: 3 * baud),
                                  spectrum.strength(at: 4 * baud, for: 3 * baud))
        return three > 15 && three > 1.5 * max(two, four)
    }

    /// Whether three bits of this clock carry two bits of data: a 50 baud
    /// signal sent by a 75 baud modem. The changes then favor two of every
    /// three places, which gives lines at a third and two thirds of the
    /// speed. Frames whose length is a multiple of three bits give those
    /// too, but among others.
    static func carriesTwoInThree(_ track: FSKTrack, baud: Double) -> Bool {
        guard let spectrum = Spectrum(track) else { return false }
        func strength(_ part: Double) -> Double { spectrum.strength(at: part * baud, for: baud / 2) }
        let third = max(strength(1.0 / 3), strength(2.0 / 3))
        guard third > clear else { return false }
        for frame in [6, 9, 12, 15] {
            for k in 1 ..< frame where k * 3 % frame != 0 && Double(k) / Double(frame) > 0.2 && Double(k) / Double(frame) < 0.9 {
                if strength(Double(k) / Double(frame)) > 0.4 * third { return false }
            }
        }
        return true
    }
}
