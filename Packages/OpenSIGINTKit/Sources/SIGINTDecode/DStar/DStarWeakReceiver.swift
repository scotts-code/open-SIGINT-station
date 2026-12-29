// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Reads D-STAR transmissions too weak for `DStarReceiver`, from the
/// carrier's phase instead of its frequency (coherent detection).
///
/// Squaring a D-STAR signal (GMSK, BT = 0.5) leaves two steady lines, half
/// the bit rate above and below twice its carrier. They give the carrier,
/// and show that a signal is there, well below the level at which single
/// bits can be read. The bits then come from a matched filter and a phase
/// followed over 25 ms. Nothing is reported unless the header's CRC holds.
struct DStarWeakReceiver {
    static let sps = DStarDecoder.samplesPerBit
    private static let fftSize = 32_768
    /// Longest stretch read with one bit timing, in samples (6 s), and how
    /// far each next stretch overlaps it.
    private static let longest = 288_000, overlap = 72_000

    private let count: Int
    /// Input behind a 4.5 kHz low-pass filter.
    private let x: [Float]

    init(iq: [Float]) {
        count = iq.count / 2
        x = Self.lowPass(iq)
    }

    /// - Parameter known: samples where headers were already read; those transmissions are left out.
    func run(besides known: [Int] = []) -> [DStarEvent] {
        var events: [DStarEvent] = []
        for signal in signals() {
            var from = signal.samples.lowerBound
            while from < signal.samples.upperBound {
                let to = min(from + Self.longest, signal.samples.upperBound)
                for event in read(from ..< to, carrierHz: signal.carrierHz, besides: known)
                    where !events.contains(where: { $0.content == event.content && abs($0.sample - event.sample) < 4_800 }) {
                    events.append(event)
                }
                if to == signal.samples.upperBound { break }
                from = to - Self.overlap
            }
        }
        return events.sorted { $0.sample < $1.sample }
    }

    // MARK: Finding the carrier

    struct Signal {
        var carrierHz: Double
        var samples: Range<Int>
    }

    /// Stretches where the squared input has a pair of lines one bit rate apart.
    /// - Parameter threshold: how far both lines must stand above the average.
    func signals(threshold: Float = 6) -> [Signal] {
        let n = Self.fftSize
        guard count >= n / 4, let fft = dsp_fft_create(Int32(n)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        var out: [Signal] = []
        var buffer = [Float](repeating: 0, count: 2 * n), spectrum = buffer
        let window = (0 ..< n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let bin = DStarDecoder.rate / Double(n)
        let half = Int((DStarCodec.symbolRate / 2 / bin).rounded())
        let reach = Int(6_000 / bin)  // carriers up to 3 kHz off
        for start in stride(from: 0, to: max(1, count - n / 4), by: n / 2) {
            for k in 0 ..< n {
                let i = start + k
                guard i < count else {
                    (buffer[2 * k], buffer[2 * k + 1]) = (0, 0)
                    continue
                }
                let a = x[2 * i], b = x[2 * i + 1]
                buffer[2 * k] = (a * a - b * b) * window[k]
                buffer[2 * k + 1] = 2 * a * b * window[k]
            }
            dsp_fft_forward(fft, buffer, &spectrum)
            func power(_ k: Int) -> Float {
                let j = (k + n) % n
                return spectrum[2 * j] * spectrum[2 * j] + spectrum[2 * j + 1] * spectrum[2 * j + 1]
            }
            var sum: Float = 0
            for k in -(reach + half) ... (reach + half) { sum += power(k) }
            let mean = sum / Float(2 * (reach + half) + 1)
            var best = -reach, bestPower: Float = 0
            for k in -reach ... reach {
                let p = min(power(k - half), power(k + half))
                if p > bestPower { (best, bestPower) = (k, p) }
            }
            guard bestPower > threshold * mean else { continue }
            let carrier = Double(best) * bin / 2
            // The lines show best in a window full of signal, so take in a window's length on each side.
            let range = max(0, start - n) ..< min(count, start + 2 * n)
            if let last = out.indices.last(where: { abs(out[$0].carrierHz - carrier) < 5 && out[$0].samples.upperBound >= range.lowerBound }) {
                out[last].samples = out[last].samples.lowerBound ..< range.upperBound
            } else {
                out.append(Signal(carrierHz: carrier, samples: range))
            }
        }
        return out
    }

    // MARK: Bits

    /// The main pulse of GMSK with BT = 0.5 seen as a sum of pulses, one a
    /// bit (Laurent's form), three bits long.
    static let pulse: [Float] = {
        let c = Double.pi * (2 / log(2.0)).squareRoot() * 0.5
        func rise(_ t: Double) -> Double {
            guard t > 0 else { return 0 }
            guard t < 2 else { return 1 }
            // The integral of the frequency pulse, by the midpoint rule.
            func g(_ u: Double) -> Double { 0.5 * (erf(c * (u - 0.5)) - erf(c * (u - 1.5))) }
            func area(_ end: Double) -> Double { (0 ..< 100).reduce(0) { $0 + g((Double($1) + 0.5) / 100 * end) } * end / 100 }
            return area(t) / area(2)
        }
        func s(_ t: Double) -> Double { sin(Double.pi / 2 * (t < 2 ? rise(t) : 1 - rise(t - 2))) }
        let raw = (0 ... 3 * sps).map { s(Double($0) / Double(sps)) * s(Double($0) / Double(sps) + 1) }
        let norm = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return raw.map { Float($0 / norm) }
    }()

    /// Soft bits (about +/-1 when clean, positive for the higher frequency)
    /// and the sample at the middle of the first one.
    private func bits(_ range: Range<Int>, carrierHz: Double) -> (soft: [Float], first: Int)? {
        let taps = Self.pulse, sps = Self.sps
        let n = range.count - taps.count
        guard n > 200 * sps else { return nil }
        var y = [Float](repeating: 0, count: 2 * range.count)
        let w = -2 * Double.pi * carrierHz / DStarDecoder.rate
        for k in 0 ..< range.count {
            let c = Float(cos(w * Double(k))), s = Float(sin(w * Double(k)))
            let a = x[2 * (range.lowerBound + k)], b = x[2 * (range.lowerBound + k) + 1]
            y[2 * k] = a * c - b * s
            y[2 * k + 1] = a * s + b * c
        }
        // One matched-filter output a bit, turned back a quarter turn a bit:
        // what is left is one line through 0, at the carrier's phase.
        func symbols(_ timing: Int) -> [(Float, Float)] {
            (0 ..< (n - timing) / sps).map { k in
                var a: Float = 0, b: Float = 0
                let at = timing + k * sps
                for j in taps.indices {
                    a += taps[j] * y[2 * (at + j)]
                    b += taps[j] * y[2 * (at + j) + 1]
                }
                switch k & 3 {
                case 0: return (a, b)
                case 1: return (b, -a)
                case 2: return (-a, -b)
                default: return (-b, a)
                }
            }
        }
        var best: [(Float, Float)] = [], bestTiming = 0, bestLock: Float = -1
        for timing in 0 ..< sps {
            let q = symbols(timing)
            var lock: Float = 0
            for start in stride(from: 0, to: q.count - 100, by: 100) {
                var a: Float = 0, b: Float = 0
                for (u, v) in q[start ..< start + 100] {
                    a += u * u - v * v
                    b += 2 * u * v
                }
                lock += (a * a + b * b).squareRoot()
            }
            if lock > bestLock { (best, bestTiming, bestLock) = (q, timing, lock) }
        }
        // Follow the phase and level over 201 bits.
        let reach = 100
        var level = [Float](repeating: 0, count: best.count)
        var phase = 0.0, a: Float = 0, b: Float = 0, size: Float = 0
        func add(_ k: Int, _ sign: Float) {
            guard best.indices.contains(k) else { return }
            let (u, v) = best[k]
            a += sign * (u * u - v * v)
            b += sign * 2 * u * v
            size += sign * (u * u + v * v)
        }
        for k in 0 ..< reach { add(k, 1) }
        for k in best.indices {
            add(k + reach, 1)
            add(k - reach - 1, -1)
            let twice = Double(atan2(b, a))
            // The half angle nearest the last one.
            phase += remainder(twice - 2 * phase, 2 * Double.pi) / 2
            let (u, v) = best[k]
            level[k] = (u * Float(cos(phase)) + v * Float(sin(phase))) / max(size / Float(2 * reach + 1), 1e-30).squareRoot()
        }
        // A bit is whether the line's sign held or changed.
        let soft = (1 ..< level.count).map { k -> Float in
            let (p, q) = (level[k - 1], level[k])
            return (p * q < 0 ? -1 : 1) * min(abs(p), abs(q))
        }
        return (soft, range.lowerBound + bestTiming + 2 * sps)
    }

    // MARK: Reading

    private static func match(_ pattern: [UInt8], in soft: [Float], at start: Int) -> Float {
        guard start >= 0, start + pattern.count <= soft.count else { return 0 }
        var sum: Float = 0, squares: Float = 0
        for i in pattern.indices {
            let v = soft[start + i]
            sum += pattern[i] == 1 ? v : -v
            squares += v * v
        }
        return squares > 0 ? sum / (squares * Float(pattern.count)).squareRoot() : 0
    }

    private func read(_ range: Range<Int>, carrierHz: Double, besides known: [Int]) -> [DStarEvent] {
        guard let (soft, first) = bits(range, carrierHz: carrierHz) else { return [] }
        var events: [DStarEvent] = []
        let sync = DStarCodec.headerSync, length = DStarCodec.headerBits
        var at = 0
        while at + sync.count + length <= soft.count {
            let quality = Self.match(sync, in: soft, at: at)
            let start = at + sync.count
            let sign: Float = quality < 0 ? -1 : 1
            guard abs(quality) >= 0.5, let (header, corrected) = DStarCodec.decodeHeader(soft[start ..< start + length].map { $0 * sign }) else {
                at += 1
                continue
            }
            let sample = first + at * Self.sps
            guard !known.contains(where: { abs($0 - sample) < 480 }) else {
                at = start + length
                continue
            }
            events.append(DStarEvent(content: .header(header, late: false), sample: sample, offsetHz: carrierHz,
                                     corrected: corrected))
            // How far the soft bits can be trusted, from the bits now known.
            let sent = DStarCodec.encodeHeader(header)
            var mean = 0.0, square = 0.0
            for i in 0 ..< length {
                let v = Double(soft[start + i] * sign * (sent[i] == 1 ? 1 : -1))
                mean += v / Double(length)
                square += v * v / Double(length)
            }
            // Taken a little lower, as the soft bits are not quite Gaussian.
            let trust = 0.8 * 2 * mean / max(square - mean * mean, 1e-3)
            let (message, end) = follow(soft, sign: sign, from: start + length + DStarCodec.voiceBits, trust: trust)
            if let message {
                events.append(DStarEvent(content: .message(message.text, caller: header.caller),
                                         sample: first + message.bit * Self.sps, offsetHz: carrierHz, unsure: message.unsure))
            }
            at = max(end, start + length)
        }
        return events
    }

    /// A message put together from its copies.
    struct Message {
        /// `?` where a character is in doubt.
        var text: String
        /// Where it was complete.
        var bit: Int
        var unsure: Bool
    }

    /// The 20-character message, from the copies of it in the superframes
    /// after a header, and where the transmission ended. Slow data has no
    /// error check, so each copy adds to what is known of every bit. The
    /// message is taken once hardly a bit can be wrong, or at the end if
    /// most characters are sure.
    private func follow(_ soft: [Float], sign: Float, from first: Int, trust: Double) -> (message: Message?, end: Int) {
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 48), count: 4)
        var message: Message?
        /// The slow-data blocks so far, 10 a superframe, and the next that may start a copy.
        var blocks: [[Double]] = [], next = 0
        var at = first, misses = 0
        while misses < 2, at + DStarCodec.dataSync.count <= soft.count {
            let lost = Self.match(DStarCodec.dataSync, in: soft, at: at) * sign < 0.4
            misses = lost ? misses + 1 : 0
            for block in 0 ..< 10 {
                var part: [Double] = []
                for frame in (2 * block + 1) ... (2 * block + 2) {
                    let from = at + frame * DStarCodec.frameBits
                    for i in 0 ..< DStarCodec.dataBits {
                        // Nothing is known of what lies past the end, or under a lost sync.
                        let v = lost || from + i >= soft.count ? 0 : Double(soft[from + i] * sign)
                        part.append(DStarCodec.dataScrambler[i] == 1 ? -v : v)
                    }
                }
                blocks.append(part)
            }
            // The four parts follow one another, so their type bytes are
            // looked for together: 32 bits, where 8 often hold an error.
            while next + 4 <= blocks.count {
                guard Self.messageStarts(blocks[next ..< next + 4]) else {
                    next += 1
                    continue
                }
                for p in 0 ..< 4 {
                    for i in 0 ..< 48 { sums[p][i] += trust * blocks[next + p][i] }
                }
                next += 4
            }
            if message == nil, !lost, let found = Self.message(sums, bit: at), !found.unsure { message = found }
            at += DStarCodec.superframeBits
        }
        let end = at - misses * DStarCodec.superframeBits
        return (message ?? Self.message(sums, bit: end), end)
    }

    /// Whether four blocks begin with the type bytes of a message's parts.
    private static func messageStarts(_ blocks: ArraySlice<[Double]>) -> Bool {
        var sum = 0.0, squares = 0.0
        for (p, block) in blocks.enumerated() {
            let type = 0x40 + p
            for i in 0 ..< 8 {
                sum += (type >> i) & 1 == 1 ? block[i] : -block[i]
                squares += block[i] * block[i]
            }
        }
        return squares > 0 && sum > 0.6 * (squares * 32).squareRoot()
    }

    /// The text of the four parts; nil when too little of it is sure.
    private static func message(_ sums: [[Double]], bit: Int) -> Message? {
        let known = sums.flatMap { $0[8...] }
        var text = "", doubtful = 0, risk = 0.0
        for start in stride(from: 0, to: known.count, by: 8) {
            let bits = known[start ..< start + 8]
            // The chance that every bit is right.
            let sure = bits.reduce(1) { $0 * (1 - 1 / (1 + exp(min(abs($1), 500)))) }
            let byte = DStarCodec.pack(bits.map { $0 > 0 ? 1 : 0 }[...])[0]
            if sure > 0.9, (0x20 ... 0x7E).contains(byte) {
                text.append(Character(UnicodeScalar(byte)))
                risk += 1 - sure
            } else {
                text.append("?")
                doubtful += 1
            }
        }
        guard doubtful <= 6 else { return nil }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : Message(text: text, bit: bit, unsure: doubtful > 0 || risk > 0.1)
    }

    private static func lowPass(_ iq: [Float]) -> [Float] {
        let half = 32, n = iq.count / 2
        let taps = (-half ... half).map { Float(Resampler.kernel(Double($0), cutoff: 4_500 / DStarDecoder.rate, halfWidth: Double(half + 1))) }
        let padded = [Float](repeating: 0, count: 2 * half) + iq + [Float](repeating: 0, count: 2 * half)
        var out = [Float](repeating: 0, count: 2 * n)
        for k in 0 ..< n {
            var a: Float = 0, b: Float = 0
            for j in taps.indices {
                a += taps[j] * padded[2 * (k + j)]
                b += taps[j] * padded[2 * (k + j) + 1]
            }
            out[2 * k] = a
            out[2 * k + 1] = b
        }
        return out
    }
}
