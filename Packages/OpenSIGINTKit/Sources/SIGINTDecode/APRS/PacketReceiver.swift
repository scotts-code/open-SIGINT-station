// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// One frame found in a channel.
struct ReceivedFrame {
    var frame: AX25Frame
    /// Sample of the frame's first bit, and just past its last.
    var samples: Range<Int>
    /// Read only by following the carrier's phase.
    var weak: Bool
}

/// Reads 1200 baud packets (Bell 202 or V.23 tones on FM) from a channel's I/Q.
struct PacketReceiver {
    static let baud = 1_200.0
    /// Samples a bit.
    static let perBit = 24
    static let rate = baud * Double(perBit)

    /// How many times stronger the 2200 Hz tone is taken to be than it
    /// arrives. Stations differ, by up to 10 dB: some raise the high
    /// tones before sending and some do not.
    static let twists: [Float] = [0.35, 0.6, 1, 1.7, 2.8]
    /// Bit timings tried, spread over a bit.
    static let timings = 8

    let iq: [Float]
    let count: Int

    /// - Parameter iq: the channel at `rate`, its middle at 0 Hz.
    init(iq: [Float]) {
        self.iq = Self.lowPass(iq, cutoff: 7_000)
        count = iq.count / 2
    }

    /// A signal already filtered, with its carrier made steady.
    private init(steady: [Float]) {
        iq = steady
        count = steady.count / 2
    }

    static func lowPass(_ iq: [Float], cutoff: Double) -> [Float] {
        let half = 24
        let taps = (-half ... half).map { Float(Resampler.kernel(Double($0), cutoff: cutoff / rate, halfWidth: Double(half + 1))) }
        var out = [Float](repeating: 0, count: iq.count)
        guard iq.count / 2 > 2 * half else { return out }
        dsp_text_filter(iq, Int32(iq.count / 2), taps, Int32(half), &out)
        return out
    }

    /// - Parameter part: see `byPhase`.
    func run(in part: Range<Int>? = nil) -> [ReceivedFrame] {
        guard count > 200 * Self.perBit else { return [] }
        let strong = fromFrequency()
        return Self.unique(strong + byPhase(besides: strong, in: part))
    }

    /// The same frame read several ways is one frame.
    static func unique(_ found: [ReceivedFrame]) -> [ReceivedFrame] {
        var out: [ReceivedFrame] = []
        for f in found.sorted(by: { $0.samples.lowerBound < $1.samples.lowerBound })
            where !out.contains(where: { $0.frame == f.frame && abs($0.samples.lowerBound - f.samples.lowerBound) < 10 * perBit }) {
            out.append(f)
        }
        return out
    }

    // MARK: Signals above the FM threshold

    /// The usual way: the tones' levels in the signal's frequency.
    func fromFrequency() -> [ReceivedFrame] {
        var hertz = [Float](repeating: 0, count: count)
        dsp_packet_frequency(iq, Int32(count), Self.rate, &hertz)
        // Without the carrier offset: less the mean over 3 bits, which holds whole turns of the tones.
        let span = 3 * Self.perBit
        var audio = [Float](repeating: 0, count: count), sum: Float = 0
        for n in 0 ..< count {
            hertz[n] = max(-9_000, min(9_000, hertz[n]))
            sum += hertz[n] - (n >= span ? hertz[n - span] : 0)
            if n >= span / 2 { audio[n - span / 2] = hertz[n - span / 2] - sum / Float(min(n + 1, span)) }
        }
        let steps = count - Self.perBit + 1
        var low = [Float](repeating: 0, count: steps), high = low
        dsp_packet_tone(audio, Int32(count), 2 * Double.pi * 1_200 / Self.rate, Int32(Self.perBit), &low)
        dsp_packet_tone(audio, Int32(count), 2 * Double.pi * 2_200 / Self.rate, Int32(Self.perBit), &high)
        var out: [ReceivedFrame] = []
        for twist in Self.twists {
            for timing in 0 ..< Self.timings {
                let first = timing * Self.perBit / Self.timings
                var reader = HDLCReader(), before = false
                for k in 0 ..< (steps - first) / Self.perBit {
                    let n = first + k * Self.perBit
                    let now = high[n] * twist > low[n]
                    if let (frame, bits) = reader.next(now == before) {
                        out.append(ReceivedFrame(frame: frame, samples: first + bits.lowerBound * Self.perBit ..< first + bits.upperBound * Self.perBit, weak: false))
                    }
                    before = now
                }
            }
            // And following the sender's clock, for one that is well off.
            follow(low: low, high: high, twist: twist, into: &out)
        }
        return Self.unique(out)
    }

    private func follow(low: [Float], high: [Float], twist: Float, into out: inout [ReceivedFrame]) {
        var reader = HDLCReader(), before = false, last = false
        var at = Double(Self.perBit) / 2, n = 0
        let size = Double(Self.perBit)
        var starts: [Int] = [0]
        while n < low.count {
            let now = high[n] * twist > low[n]
            if now != last {
                // A change belongs half a bit from the middle of a bit.
                var error = at - size / 2
                error = max(-size / 2, min(size / 2, error))
                at -= 0.2 * error
                last = now
            }
            at -= 1
            if at <= 0 {
                at += size
                starts.append(n)
                if let (frame, bits) = reader.next(now == before) {
                    out.append(ReceivedFrame(frame: frame, samples: starts[min(bits.lowerBound + 1, starts.count - 1)] ..< n, weak: false))
                }
                before = now
            }
            n += 1
        }
    }

    // MARK: Weaker signals

    /// How quickly the tones' phase is corrected, turns a bit.
    static let follow = 0.02
    /// How a carrier is followed: see `dsp_packet_follow`.
    typealias Tracker = (hold: Double, pull: Double)
    /// Tried in turn: for a steady carrier, and for transmitters whose frequency swings while they send.
    static let trackers: [Tracker] = [(0.85, 0), (0.5, 0.05), (0.35, 0.05)]
    /// For a carrier whose swings are taken out, and how many times that is done.
    static let steadyTracker: Tracker = (0.7, 0), rounds = 2
    /// `hold` while the swings are measured.
    static let steadyHold = 0.5
    /// `hold` while a signal's shape is measured.
    static let fitHold = 0.5
    /// Bits the shape of a signal is found from.
    static let lookBits = 48
    /// Bits every shape is tried on first, and how many shapes are tried on more.
    static let firstBits = 16, finalists = 40
    /// Least fit for a stretch to be a packet signal. Noise gives up to about 0.45.
    static let leastFit = 0.5

    /// Follows the carrier's phase through the tones, which works several dB
    /// below the level where the signal's frequency still tells anything.
    /// Stretches that hold a frame of `strong` are left out.
    /// - Parameter part: only bursts that touch these samples, for a window
    ///   that overlaps others; nil for a box, which may hold nothing but a packet.
    func byPhase(besides strong: [ReceivedFrame], in part: Range<Int>? = nil) -> [ReceivedFrame] {
        var out: [ReceivedFrame] = []
        var bursts = bursts()
        if let part {
            bursts.removeAll { !$0.range.overlaps(part) }
        } else if bursts.isEmpty, count < Int(20 * Self.rate) {
            bursts = [Burst(range: 0 ..< count, signalShare: 0)]
        }
        for (burst, share) in bursts.map({ ($0.range, $0.signalShare) }) {
            var at = burst.lowerBound, misses = 0, repairs = Repairs()
            let least = max(Self.leastFit, 0.75 * share.squareRoot())
            while at + 200 * Self.perBit < burst.upperBound {
                // A frame, or the flags before one.
                let middle = at + Self.lookBits * Self.perBit / 2, flags = 700 * Self.perBit
                if let known = (strong + out).first(where: { $0.samples.lowerBound - flags < middle && middle < $0.samples.upperBound }) {
                    at = known.samples.upperBound
                    continue
                }
                // Less often where it has been something else so far, such as voice.
                defer { at += 150 * Self.perBit * (misses > 3 ? 4 : 1) }
                guard let found = look(at: at, least: least), found.fit > least else {
                    misses += 1
                    continue
                }
                let read = frames(found, in: burst, least: least, repairs: &repairs)
                misses = read.isEmpty ? misses + 1 : 0
                out += read
            }
        }
        return out
    }

    struct Burst {
        var range: Range<Int>
        /// How much of the power is the signal's, 0 to 1.
        var signalShare: Double
    }

    /// Stretches with more power than the quietest part, a little widened.
    func bursts() -> [Burst] {
        let block = 10 * Self.perBit
        let power = (0 ..< count / block).map { b -> Float in
            var sum: Float = 0
            for k in 2 * b * block ..< 2 * (b + 1) * block { sum += iq[k] * iq[k] }
            return sum
        }
        guard power.count >= 20 else { return [] }
        let smooth = power.indices.map { i -> Float in
            let part = power[max(0, i - 2) ... min(power.count - 1, i + 2)]
            return part.reduce(0, +) / Float(part.count)
        }
        let floor = smooth.sorted()[smooth.count / 20]
        var out: [Range<Int>] = []
        for i in smooth.indices where smooth[i] > 1.25 * floor {
            let part = max(0, i - 3) * block ..< min(count, (i + 4) * block)
            if let last = out.last, last.upperBound >= part.lowerBound { out[out.count - 1] = last.lowerBound ..< part.upperBound } else { out.append(part) }
        }
        return out.filter { $0.count >= 200 * Self.perBit }.map { range in
            let part = smooth[range.lowerBound / block ..< min(smooth.count, range.upperBound / block)]
            let mean = part.reduce(0, +) / Float(max(1, part.count))
            return Burst(range: range, signalShare: Double(max(0, 1 - floor / max(mean, floor, 1e-30))))
        }
    }

    /// A signal's tuning, deviation, timing and tone phase.
    struct Look {
        var offset = 0.0, low = 0.0, high = 0.0
        /// Turns, 0 to 1/6.
        var phase = 0.0
        /// Sample a bit starts at, and samples to the next.
        var start = 0.0, step = Double(PacketReceiver.perBit)
        /// Frequencies of the tones, hertz.
        var lowTone = 1_200.0, highTone = 2_200.0
        var fit = -1.0
    }

    static func wave(_ look: Look) -> OpaquePointer? {
        dsp_packet_wave_create(Int32(perBit), rate, look.offset, look.lowTone, look.highTone, look.low, look.high)
    }

    private func fit(_ wave: OpaquePointer, _ look: Look, bits: Int) -> Double {
        dsp_packet_follow(wave, iq, Int32(count), look.phase, 0, Self.fitHold, 0, look.start, look.step, Int32(bits), nil, nil, nil, nil)
    }

    /// Deviations tried for the two tones, hertz.
    private static let deviations = [(2_000.0, 2_000.0), (3_200, 3_200), (1_800, 3_200), (2_600, 4_500), (4_800, 4_800), (5_000, 5_300)]

    /// Bell 202's tones, which nearly every station uses, and V.23's, which some modems send instead.
    static let tonePairs = [(low: 1_200.0, high: 2_200.0), (low: 1_300.0, high: 2_100.0)]

    /// Finds the timing, tuning, deviation and tone phase that fit a stretch best.
    func look(at: Int, least: Double = PacketReceiver.leastFit) -> Look? {
        guard at >= 0, at + (Self.lookBits + 3) * Self.perBit < count else { return nil }
        let middle = carrier(at ..< at + Self.lookBits * Self.perBit)
        // The whole grid on a few bits, then the best of it on all of them.
        var likely: [Look] = [], worst = 0.0
        for tones in Self.tonePairs {
            for (low, high) in Self.deviations {
                for shift in stride(from: -300.0, through: 300, by: 150) {
                    var look = Look(offset: middle + shift, low: low, high: high, lowTone: tones.low, highTone: tones.high)
                    guard let wave = Self.wave(look) else { return nil }
                    defer { dsp_packet_wave_destroy(wave) }
                    for phase in 0 ..< 3 {
                        look.phase = Double(phase) / 18
                        for timing in 0 ..< 8 {
                            look.start = Double(at + 3 * timing)
                            look.fit = fit(wave, look, bits: Self.firstBits)
                            guard look.fit > worst || likely.count < Self.finalists else { continue }
                            likely.insert(look, at: likely.firstIndex { $0.fit < look.fit } ?? likely.count)
                            if likely.count > Self.finalists { likely.removeLast() }
                            worst = likely.last?.fit ?? 0
                        }
                    }
                }
            }
        }
        var best = Look()
        for var look in likely {
            guard let wave = Self.wave(look) else { return nil }
            look.fit = fit(wave, look, bits: Self.lookBits)
            dsp_packet_wave_destroy(wave)
            if look.fit > best.fit { best = look }
        }
        // This grid is coarse, so the weakest packets fit much better once improved.
        guard best.fit > max(Self.leastFit - 0.2, least - 0.4) else { return nil }
        improve(&best, bits: Self.lookBits, sizes: [1, 1, 0.5, 0.5, 0.25])
        return best
    }

    /// Changes one thing at a time to fit `bits` bits better.
    private func improve(_ best: inout Look, bits: Int, sizes: [Double]) {
        // Small errors add up over many bits.
        let part = Double(Self.lookBits) / Double(bits)
        let moves: [(inout Look, Double) -> Void] = [
            { $0.offset += 75 * $1 }, { $0.start = max(0, $0.start + 2 * $1) }, { $0.phase += $1 / 36 },
            { $0.low *= 1 + 0.2 * $1 }, { $0.high *= 1 + 0.2 * $1 },
            { $0.lowTone += 12 * part * $1 }, { $0.highTone += 24 * part * $1 }, { $0.step += 0.12 * part * $1 },
            // One clock makes a sender's tones and bits, so all three are off together.
            { $0.step *= 1 - 0.005 * part * $1; $0.lowTone *= 1 + 0.005 * part * $1; $0.highTone *= 1 + 0.005 * part * $1 },
        ]
        for size in sizes {
            for move in moves {
                for way in [-size, size] {
                    var look = best
                    move(&look, way)
                    guard let wave = Self.wave(look) else { continue }
                    look.fit = fit(wave, look, bits: bits)
                    dsp_packet_wave_destroy(wave)
                    if look.fit > best.fit { best = look }
                }
            }
        }
    }

    /// About where the carrier is: the middle of the power above the noise.
    private func carrier(_ range: Range<Int>) -> Double {
        let size = 128
        guard let fft = dsp_fft_create(Int32(size)) else { return 0 }
        defer { dsp_fft_destroy(fft) }
        var power = [Float](repeating: 0, count: size), piece = [Float](repeating: 0, count: 2 * size), out = piece
        for start in stride(from: range.lowerBound, to: range.upperBound - size, by: size / 2) {
            for k in 0 ..< size {
                let w = Float(0.5 - 0.5 * cos(2 * Double.pi * (Double(k) + 0.5) / Double(size)))
                piece[2 * k] = iq[2 * (start + k)] * w
                piece[2 * k + 1] = iq[2 * (start + k) + 1] * w
            }
            dsp_fft_forward(fft, piece, &out)
            for k in 0 ..< size { power[k] += out[2 * k] * out[2 * k] + out[2 * k + 1] * out[2 * k + 1] }
        }
        let step = Self.rate / Double(size), reach = Int(6_500 / step)
        let part = (-reach ... reach).map { power[($0 + size) % size] }
        let floor = part.sorted()[part.count / 5]
        var sum = 0.0, moment = 0.0
        for (i, p) in part.enumerated() where p > floor {
            sum += Double(p - floor)
            moment += Double(p - floor) * Double(i - reach) * step
        }
        return sum > 0 ? moment / sum : 0
    }

    /// The shape measured on more of the burst than it was found from.
    private func lengthen(_ look: Look, in burst: Range<Int>, least: Double) -> Look? {
        let end = min(burst.upperBound, count - 2 * Self.perBit)
        var look = look
        // Tones and clocks are not exact, which shows more the longer the
        // stretch, so they are measured on longer and longer ones.
        var bits = 2 * Self.lookBits
        while bits < 700, Int(look.start) + (bits + 2) * Self.perBit < end {
            look.fit = -1
            improve(&look, bits: bits, sizes: [1, 0.5, 0.25, 0.12])
            // Voice may look like the tones for a moment, but not for long.
            guard least < 0.6 || look.fit > least - 0.12 else { return nil }
            bits *= 2
        }
        return look
    }

    /// Bits from the look's start that its shape is measured on in the end.
    private func measured(from look: Look, in burst: Range<Int>) -> Int {
        max(Self.lookBits, min(8 * Self.lookBits, Int((Double(min(burst.upperBound, count)) - look.start) / look.step) - 3))
    }

    /// Reads all of a burst with one shape.
    private func read(_ look: Look, in burst: Range<Int>, tracker: Tracker) -> Reading? {
        let start = look.start - ((look.start - Double(burst.lowerBound)) / look.step).rounded(.down) * look.step
        let bits = Int((Double(min(burst.upperBound, count - 2 * Self.perBit)) - start) / look.step) - 1
        guard bits > 150 else { return nil }
        return Reading(look, start: start, bits: bits, tracker: tracker, iq: iq, count: count)
    }

    private func frames(_ reading: Reading, repairs: inout Repairs) -> [ReceivedFrame] {
        var found = reading.frames()
        if found.isEmpty { found = reading.repaired().filter { repairs.confirm($0.frame, readFrom: Array(reading.tones[$0.bits])) } }
        return found.map { ReceivedFrame(frame: $0.frame, samples: reading.samples($0.bits), weak: true) }
    }

    /// Reads a burst with the shape found somewhere in it.
    private func frames(_ look: Look, in burst: Range<Int>, least: Double, repairs: inout Repairs) -> [ReceivedFrame] {
        guard let look = lengthen(look, in: burst, least: least) else { return [] }
        var out: [ReceivedFrame] = []
        for tracker in Self.trackers {
            guard var reading = read(look, in: burst, tracker: tracker) else { return [] }
            out += frames(reading, repairs: &repairs)
            // Not worth more work on what doesn't look like a packet.
            if !out.isEmpty { break }
            guard reading.hasFlagRun else { continue }
            // With the swings of the carrier taken out, the shape shows better, and so do the tones.
            var signal = self, look = look
            for _ in 0 ..< Self.rounds where out.isEmpty {
                guard let steady = reading.steadied(iq: signal.iq, count: count) else { break }
                signal = PacketReceiver(steady: steady)
                signal.improve(&look, bits: measured(from: look, in: burst), sizes: [0.5, 0.25, 0.12])
                guard let again = signal.read(look, in: burst, tracker: Self.steadyTracker) else { break }
                reading = again
                out += frames(reading, repairs: &repairs)
            }
            if !out.isEmpty { break }
        }
        return Self.unique(out)
    }
}
