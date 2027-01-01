// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Turns the received band, piece by piece, into tones at a fixed rate:
/// straight for sideband signals, through an FM demodulator for tones sent as
/// audio.
final class SSTVFrontEnd {
    /// Output samples per second.
    static let rate = 12_000.0
    /// Audio frequency that ends up at 0 Hz behind the FM demodulator.
    static let audioCenter = 1_750.0
    static let fmRate = 24_000.0
    /// Audio frequency that a demodulated value of 1 stands for.
    private static let fmLimit = 6_000.0

    /// One resampling step that goes on where the last piece ended.
    private struct Stage {
        let step: Double, radians: Double, cutoff: Double, half: Double
        /// Input samples still needed, and the index of the first of them.
        var held: [Float] = [], heldStart = 0
        /// Output samples made so far.
        var made = 0

        init(from input: Double, to output: Double, shiftHz: Double, passHz: Double) {
            step = input / output
            radians = 2 * Double.pi * shiftHz / input
            // Half a transition band beyond the edge that must pass.
            let transition = max(0.15 * passHz, 200)
            cutoff = min(0.5 * min(1, output / input), (passHz + transition / 2) / input)
            half = min(400, max(4, 2.8 * input / transition))
        }

        mutating func add(_ samples: [Float]) -> [Float] {
            held += samples
            let end = heldStart + held.count / 2
            // Outputs whose filter span is all there.
            let last = Int(((Double(end - 1) - half) / step).rounded(.down)) + 1
            let count = max(0, last - made)
            guard count > 0 else { return [] }
            var out = [Float](repeating: 0, count: 2 * count)
            let first = Double(made) * step - Double(heldStart)
            let phase = (Double(heldStart) * radians).truncatingRemainder(dividingBy: 2 * Double.pi)
            dsp_sstv_resample(held, Int32(held.count / 2), phase, radians, cutoff, half, first, step, &out, Int32(count))
            made += count
            let need = Int((Double(made) * step - half).rounded(.down)) - 1
            if need > heldStart {
                held.removeFirst(2 * min(need - heldStart, held.count / 2))
                heldStart = need
            }
            return out
        }
    }

    /// Keeps an FM signal in the middle of a filter just wide enough for it,
    /// while its frequency moves (Doppler).
    private struct Follower {
        static let half = 24, block = 4_800
        private var held = [Float](repeating: 0, count: 2 * 2 * half)
        private var waiting: [Float] = []
        private var offset = 0.0, phase = 0.0

        mutating func add(_ samples: [Float]) -> [Float] {
            waiting += samples
            var out: [Float] = [], used = 0
            while waiting.count / 2 - used >= Self.block {
                var turned = [Float](repeating: 0, count: 2 * Self.block)
                // Turns only: a filter of one sample.
                waiting.withUnsafeBufferPointer {
                    dsp_sstv_resample($0.baseAddress! + 2 * used, Int32(Self.block), phase, offset, 0.5, 1, 0, 1, &turned, Int32(Self.block))
                }
                phase = (phase + offset * Double(Self.block)).truncatingRemainder(dividingBy: 2 * Double.pi)
                let line = held + turned
                var clean = [Float](repeating: 0, count: 2 * Self.block)
                dsp_sstv_resample(line, Int32(line.count / 2), 0, 0, 7_300 / SSTVFrontEnd.fmRate, Double(Self.half), Double(Self.half), 1, &clean, Int32(Self.block))
                held = Array(line.suffix(2 * 2 * Self.half))
                out += clean
                used += Self.block
                // The mean turn from sample to sample is how far off the carrier is.
                var turn: Float = 0
                dsp_sstv_turns(turned, Int32(Self.block), Double(Self.block) / 2, 1, 1, Double(Self.block - 2), &turn)
                offset = min(max(offset + 0.4 * Double(turn), -1.3), 1.3)
            }
            waiting.removeFirst(2 * used)
            return out
        }
    }

    private var stage: Stage
    private var follower: Follower?
    private var audio: Stage?
    private var last: [Float] = [0, 0]

    /// - Parameters:
    ///   - centerHz: middle of the band from the samples' center.
    ///   - width: width of the band.
    init(sampleRate: Double, centerHz: Double, width: Double, fm: Bool) {
        if fm {
            stage = Stage(from: sampleRate, to: Self.fmRate, shiftHz: centerHz, passHz: min(11_000, width / 2))
            follower = Follower()
            audio = Stage(from: Self.fmRate, to: Self.rate, shiftHz: Self.audioCenter, passHz: 1_000)
        } else {
            stage = Stage(from: sampleRate, to: Self.rate, shiftHz: centerHz, passHz: min(5_000, width / 2))
        }
    }

    func add(_ samples: [Float]) -> [Float] {
        var out = stage.add(samples)
        guard audio != nil else { return out }
        out = follower?.add(out) ?? out
        var turns = [Float](repeating: 0, count: out.count)
        dsp_sstv_discriminate(out, Int32(out.count / 2), 2 * Double.pi * Self.fmLimit / Self.fmRate, &last, &turns)
        return audio?.add(turns) ?? []
    }
}
