// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// SELCAL, selective calling for aircraft, to the code that was called.
///
/// A call is a carrier with two pairs of steady tones above it, one pair
/// after the other. The carrier gives the exact pitch of the tones wherever
/// the receiver is tuned, so a band with many channels can be searched at once.
public struct SELCALDecoder: SignalDecoder {
    public static let id = "selcal"
    /// The longest call, with the carrier around it, seconds.
    public static let longestSeconds = 3.5
    /// Two readings of one call may differ by this much in time, seconds.
    public static let jitter = 0.3

    public let descriptor = DecoderDescriptor(
        id: SELCALDecoder.id, name: "SELCAL", modes: ["selcal"], minimumSampleRate: 3_600,
        summary: "Selective calls to aircraft on HF and VHF air traffic channels: the four-letter code that was called")

    public init() {}

    /// Carriers looked at closely, likeliest first.
    private static let mostCarriers = 12

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        let iq = input.block.samples, rate = input.block.sampleRate
        let hertz = SELCALCode.tones.map(\.hertz)
        guard let band = dsp_selcal_band_create(iq, Int32(iq.count / 2), rate, input.lowerHz - fc, input.upperHz - fc) else { return [] }
        defer { dsp_selcal_band_destroy(band) }
        var carriers = [Double](repeating: 0, count: Self.mostCarriers)
        let count = Int(dsp_selcal_band_carriers(band, hertz, Int32(hertz.count), &carriers, Int32(carriers.count)))
        var around = [Float](repeating: 0, count: 2 * Int(dsp_selcal_band_length(band)))
        var out: [DecodedMessage] = []
        for carrier in carriers.prefix(count) {
            let zero = dsp_selcal_band_extract(band, carrier + SELCALView.middle, &around)
            guard let view = SELCALView(around, sampleRate: dsp_selcal_band_rate(band), carrierHz: carrier - zero) else { continue }
            for call in view.calls() {
                // One call, seen from two places in its carrier's line.
                if out.contains(where: { abs($0.frequencyHz - fc - carrier) < 20 && abs($0.timeOffset - call.start) < 1 }) { continue }
                let tones = call.tones.map { String(format: "%.1f", $0) }.joined(separator: " ")
                out.append(DecodedMessage(decoderID: Self.id, timeOffset: call.start, frequencyHz: fc + carrier, snrDB: call.snrDB, text: call.code,
                                          fields: ["tones": tones, "length": String(format: "%.2f", call.length)]))
            }
        }
        return out.sorted { $0.timeOffset < $1.timeOffset }
    }
}

struct SELCALCall: Equatable {
    var code: String
    /// Start of the first pair and the time to the end of the second, seconds.
    var start: Double
    var length: Double
    /// The four tones as measured above the carrier, hertz.
    var tones: [Double]
    /// Of the weakest tone, in 2500 Hz.
    var snrDB: Double
}

/// The 1.6 kHz above one carrier, as a spectrum every 50 ms.
struct SELCALView {
    static let rate = 4_000.0
    /// Each spectrum spans 0.25 s, so tones 17 Hz apart are clearly two.
    static let size = 1_000, hop = 200, fftSize = 2_048
    /// The samples are centered this far above the carrier.
    static let middle = 800.0
    static let bin = rate / Double(fftSize)
    /// Offsets from the carrier that are looked at.
    static let lowest = -30.0, highest = 1_590.0
    /// The shortest pair allowed (0.75 s) fills this many spectra whole.
    static let whole = 11
    /// Spectra from the start of one pair to that of the next: pairs of
    /// 0.75 to 1.25 s and gaps of 0.1 to 0.3 s, and a little more.
    static let apart = 16 ... 32
    /// Spectra from the end of one pair to the start of the other, 0.45 s at most.
    static let widestGap = 10
    /// Least power of a tone over the noise in one bin.
    static let least = 6.0

    let first = Int(((lowest - middle) / bin).rounded())
    let bins = Int((highest - lowest) / bin)
    let frames: Int
    let power: [Float]
    /// Sums over the spectra so far, for quick means.
    private let sums: [Double]
    private let noise: [Double]

    private func bin(at hertz: Double) -> Int { Int(((hertz - Self.middle) / Self.bin).rounded()) - first }
    private func hertz(_ bin: Double) -> Double { (Double(first) + bin) * Self.bin + Self.middle }

    init?(_ iq: [Float], sampleRate: Double, carrierHz: Double) {
        let base = Resampler.baseband(iq, sampleRate: sampleRate, shiftHz: carrierHz + Self.middle, outputRate: Self.rate)
        let count = base.count / 2
        guard count >= Self.size, let fft = dsp_fft_create(Int32(Self.fftSize)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        let window = (0 ..< Self.size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 0.5) / Double(Self.size))) }
        let most = (count - Self.size) / Self.hop + 1
        var power = [Float](repeating: 0, count: most * bins)
        frames = Int(dsp_selcal_spectra(fft, base, Int32(count), window, Int32(Self.size), Int32(Self.hop), Int32(first), Int32(bins), &power))
        guard frames >= Self.whole + Self.apart.lowerBound else { return nil }
        self.power = power
        var sums = [Double](repeating: 0, count: (frames + 1) * bins)
        for f in 0 ..< frames {
            for b in 0 ..< bins { sums[(f + 1) * bins + b] = sums[f * bins + b] + Double(power[f * bins + b]) }
        }
        self.sums = sums
        let bins = bins
        noise = (0 ..< frames).map { f in
            let row = power[(f * bins) ..< ((f + 1) * bins)].sorted()
            // The median of noise power is ln 2 of its mean.
            return max(Double(row[row.count / 2]) / 0.693, 1e-30)
        }
    }

    /// Two tones of the table that stand out over the same 0.75 s.
    struct Pair {
        var low: Int
        var high: Int
        var hertz: (Double, Double)
        /// Mean power of each over the noise, in one bin.
        var strength: (Double, Double)
        var carrier: Double

        var quality: Double { min(strength.0, strength.1) }
    }

    /// The pair in the spectra from `frame` on, when two steady tones above
    /// the carrier, and nothing else of note, are there.
    func pair(from frame: Int) -> Pair? {
        let n = Double(Self.whole), a = frame * bins, b = (frame + Self.whole) * bins
        let floor = noise[frame ..< (frame + Self.whole)].reduce(0, +) / n
        var mean = [Double](repeating: 0, count: bins)
        for i in 0 ..< bins { mean[i] = (sums[b + i] - sums[a + i]) / n / floor }
        let carrier = mean[bin(at: -4) ... bin(at: 4)].max() ?? 0
        guard carrier > Self.least else { return nil }
        // Speech starts above the lowest tone's place as well, so all of it counts.
        let from = bin(at: 250), top = bins - 1
        func peak(besides other: Int?) -> Int? {
            var best: Int?
            for i in (from + 1) ..< top where mean[i] > mean[i - 1] && mean[i] >= mean[i + 1] {
                if let other, abs(i - other) < 6 { continue }
                if best.map({ mean[i] > mean[$0] }) ?? true { best = i }
            }
            return best
        }
        guard let one = peak(besides: nil), let two = peak(besides: one), mean[two] > Self.least else { return nil }
        func place(_ i: Int) -> Double {
            let l = log(mean[i - 1] + 1e-30), m = log(mean[i] + 1e-30), r = log(mean[i + 1] + 1e-30), bend = l - 2 * m + r
            return hertz(Double(i) + (bend < 0 ? 0.5 * (l - r) / bend : 0))
        }
        let f1 = place(one), f2 = place(two)
        guard let t1 = SELCALCode.tone(at: f1), let t2 = SELCALCode.tone(at: f2), t1 != t2 else { return nil }
        // Nothing else may come near them: speech and music have more lines.
        var inTones = 0.0, all = 0.0, third = 0.0
        for i in from ..< bins {
            let over = mean[i] - 1
            all += over
            let near = min(abs(i - one), abs(i - two))
            if near <= 6 { inTones += over } else { third = max(third, mean[i]) }
        }
        let noiseSpread = 0.06 * Double(bins - from)
        guard third < max(4, 0.25 * mean[two]), all - inTones < 0.5 * inTones + noiseSpread, mean[one] < 1_000 * mean[two] else { return nil }
        return Pair(low: min(t1, t2), high: max(t1, t2), hertz: t1 < t2 ? (f1, f2) : (f2, f1),
                    strength: t1 < t2 ? (mean[one], mean[two]) : (mean[two], mean[one]), carrier: carrier)
    }

    /// A tone's power in one spectrum.
    private func level(_ hertz: Double, _ frame: Int) -> Double {
        let b = bin(at: hertz)
        return Double(power[(frame * bins + b - 1) ... (frame * bins + b + 1)].max() ?? 0)
    }

    /// The spectra around `frame` in which both tones of a pair go on, with
    /// at most two weak ones in a row.
    private func extent(_ pair: Pair, from frame: Int) -> ClosedRange<Int> {
        let span = frame ..< (frame + Self.whole)
        func mean(_ hz: Double) -> Double { span.reduce(0) { $0 + level(hz, $1) } / Double(Self.whole) }
        let m0 = mean(pair.hertz.0), m1 = mean(pair.hertz.1)
        // Together, because one may fade: a quarter of the power is where
        // half of a spectrum's span is filled.
        func isOn(_ f: Int) -> Bool { level(pair.hertz.0, f) / m0 + level(pair.hertz.1, f) / m1 > 0.5 }
        func end(_ step: Int, _ start: Int) -> Int {
            var last = start, f = start + step, weak = 0
            while f >= 0, f < frames, weak < 3 {
                if isOn(f) { (last, weak) = (f, 0) } else { weak += 1 }
                f += step
            }
            return last
        }
        let middle = frame + Self.whole / 2
        return end(-1, middle) ... end(1, middle)
    }

    func calls() -> [SELCALCall] {
        let pairs = (0 ... (frames - Self.whole)).map(pair(from:))
        var found: [(quality: Double, span: ClosedRange<Double>, call: SELCALCall)] = []
        // Best first, so that the middle of a pair speaks for it.
        var choices: [(quality: Double, one: Int, two: Int)] = []
        for i in pairs.indices {
            guard let one = pairs[i] else { continue }
            for j in Self.apart where i + j < pairs.count {
                guard let two = pairs[i + j], SELCALCode.text((one.low, one.high), (two.low, two.high)) != nil else { continue }
                choices.append((min(one.quality, two.quality), i, i + j))
            }
        }
        let step = Double(Self.hop) / Self.rate, half = Double(Self.size) / Self.rate / 2
        for c in choices.sorted(by: { $0.quality > $1.quality }) {
            guard let one = pairs[c.one], let two = pairs[c.two],
                  let code = SELCALCode.text((one.low, one.high), (two.low, two.high)) else { continue }
            let when = Double(c.one) * step
            if found.contains(where: { $0.span.contains(when) || $0.span.contains(Double(c.two) * step) }) { continue }
            let a = extent(one, from: c.one), b = extent(two, from: c.two)
            let lengths = [a, b].map { Double($0.count) * step }
            // Steady lines go on longer, and one pair must end before the other starts.
            guard lengths.allSatisfy({ 0.6 ... 1.6 ~= $0 }), b.lowerBound > a.upperBound - 1 else { continue }
            // A longer gap is the one between two calls.
            guard b.lowerBound - a.upperBound <= Self.widestGap else { continue }
            // Half of a spectrum is filled at a tone's very start.
            let start = Double(a.lowerBound) * step + half - step / 2, end = Double(b.upperBound) * step + half + step / 2
            // A bin of these windowed spectra takes in noise 1.5 / 0.25 s = 6 Hz wide.
            let snr = 10 * log10(max(min(one.quality, two.quality) - 1, 0.1) * 6 / 2_500)
            let call = SELCALCall(code: code, start: start, length: end - start, tones: [one.hertz.0, one.hertz.1, two.hertz.0, two.hertz.1], snrDB: snr)
            found.append((c.quality, (start - 0.5) ... (end + 0.1), call))
        }
        return found.map(\.call).sorted { $0.start < $1.start }
    }
}
