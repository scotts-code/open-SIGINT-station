// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// Works out how a signal is modulated: unmodulated, on-off keying, FSK
/// (tones, their spacing, the symbol rate), PSK, chirps, OFDM or analog, and
/// whether tones ride inside an FM channel. It measures only; it reads no
/// message. The steps, in order (Docs/signal-decode.md has the reasons):
///
/// 1. Find the strongest signal in the box: its band and its longest stretch.
/// 2. FSK: follow the strongest line through windows of many lengths, and
///    look for the length at which it sits on a regular grid of tones that
///    changes to a steady clock. Two weak tones far apart are told by their
///    taking turns.
/// 3. A line that stays: on-off keying, AM, FM or an unmodulated carrier.
/// 4. Chirps: the signal times a delayed copy of itself gives a line whose
///    frequency grows with the delay.
/// 5. Steady level: demodulated as FM, it may hold tones (step 2 again).
/// 6. A symbol clock: FSK if the level is steady, PSK if the phase at the
///    symbols takes a few values.
/// 7. OFDM: each symbol starts with a copy of its end.
/// 8. Steady level and no clock: FM.
public struct EncodingAnalyzer: Sendable {
    /// Least fit of the tones to a grid, and of their changes to a clock.
    public var clearToneFit = 0.8
    public var clearClockFit = 0.5
    /// Seconds analyzed at most, from the strongest stretch, unless the
    /// signal is so narrow that it needs more.
    public var longestSeconds = 20.0

    public init() {}

    /// - Parameters:
    ///   - samples: interleaved I/Q.
    ///   - band: where to look, hertz from 0 Hz.
    ///   - noiseDensity: noise power per hertz, when known.
    public func analyze(samples: [Float], sampleRate: Double, band: ClosedRange<Double>, noiseDensity: Double? = nil) -> EncodingMeasurement {
        let whole = EncodingMeasurement(family: nil, certainty: .none, band: band,
                                        time: 0 ... Double(samples.count / 2) / max(sampleRate, 1), evidence: ["Too little signal to work with."])
        guard samples.count >= 512, sampleRate > 0, band.upperBound > band.lowerBound else { return whole }
        let found = Self.bands(samples: samples, sampleRate: sampleRate, within: band, noiseDensity: noiseDensity)
        var best = whole
        best.evidence = ["Nothing stands out from the noise in this box."]
        for (index, place) in found.enumerated() {
            if Task.isCancelled { break }
            let result = analyze(samples: samples, sampleRate: sampleRate, at: place)
            // A tone seen alone looks like a carrier or on-off keying: what is
            // found with its neighbors wins when it is as clear.
            if index == 0 || result.certainty > best.certainty || (result.certainty == best.certainty && result.symbolRate != nil && best.symbolRate == nil)
                || (best.family == .carrier && result.certainty >= .probable && result.family != .carrier) {
                best = result
            }
            if best.certainty == .clear, best.symbolRate != nil { break }
        }
        if !(best.certainty == .clear && best.symbolRate != nil), !Task.isCancelled,
           let pair = pairOfTones(samples: samples, sampleRate: sampleRate, within: band, noiseDensity: noiseDensity) { return pair }
        return withSidebands(best, samples: samples, sampleRate: sampleRate, within: band)
    }

    /// A voice beside a carrier is far weaker than the carrier, and some way
    /// off it: what looks like a carrier is looked at again with what
    /// lies up to 5 kHz either side.
    private func withSidebands(_ carrier: EncodingMeasurement, samples: [Float], sampleRate: Double, within box: ClosedRange<Double>) -> EncodingMeasurement {
        guard carrier.family == .carrier, let snr = carrier.snrDB, !Task.isCancelled else { return carrier }
        let center = (carrier.band.lowerBound + carrier.band.upperBound) / 2
        let half = min(5_000, center - box.lowerBound, box.upperBound - center)
        guard half > 1_000, half > carrier.width else { return carrier }
        let wider = Place(band: center - half ... center + half, snr: pow(10, snr / 10) * carrier.width / (2 * half))
        guard (wider.snr ?? 0) > 3 else { return carrier }
        let result = analyze(samples: samples, sampleRate: sampleRate, at: wider)
        return result.family == .analog && result.carrierModulation != nil ? result : carrier
    }

    // MARK: The signal

    struct Place: Equatable {
        var band: ClosedRange<Double>
        /// Signal over noise in the band, as a ratio.
        var snr: Double?
    }

    /// The mean spectrum inside a box.
    struct Spectrum {
        /// Power per hertz, and the same over three bins.
        var level: [Double], smooth: [Double]
        /// Number of the first bin, from 0 Hz, and the hertz between bins.
        var first: Int, step: Double
        /// Of the noise. 0 when the box is too narrow to tell.
        var floor: Double

        init?(_ samples: [Float], sampleRate: Double, within box: ClosedRange<Double>, noiseDensity: Double?) {
            let count = samples.count / 2, width = box.upperBound - box.lowerBound
            var size = 256
            while size < 1 << 16, size * 8 <= count, sampleRate / Double(size) > width / 400 { size *= 2 }
            var power = [Double](repeating: 0, count: size)
            guard dsp_encoding_power(samples, count, Int32(size), &power) > 0 else { return nil }
            step = sampleRate / Double(size)
            let first = Int((max(box.lowerBound, -sampleRate / 2) / step).rounded(.up))
            let last = Int((min(box.upperBound, sampleRate / 2 - step) / step).rounded(.down))
            self.first = first
            guard last - first >= 4 else {
                (level, smooth, floor) = ([], [], 0)
                return
            }
            // Power per hertz: the window spreads each bin's noise by its energy.
            let scale = 1 / (sampleRate * 0.375 * Double(size))
            let level = (first ... last).map { power[($0 + size) % size] * scale }
            smooth = level.indices.map { i -> Double in
                let part = level[max(i - 1, 0) ... min(i + 1, level.count - 1)]
                return part.reduce(0, +) / Double(part.count)
            }
            self.level = level
            let quiet = smooth.sorted()[smooth.count / 5]
            floor = noiseDensity.map { min($0, 2 * quiet) } ?? quiet
        }

        /// Narrow lines, strongest first: center, half width and power over the noise.
        func lines(most: Int) -> [(hertz: Double, half: Double, power: Double)] {
            guard floor > 0 else { return [] }
            var found: [(hertz: Double, half: Double, power: Double)] = [], i = 0
            while i < smooth.count {
                guard smooth[i] > 2.5 * floor else { i += 1; continue }
                var j = i, sum = 0.0, moment = 0.0
                while j < smooth.count, smooth[j] > 2.5 * floor {
                    let over = max(level[j] - floor, 0)
                    sum += over
                    moment += over * Double(first + j)
                    j += 1
                }
                if sum > 0 { found.append((moment / sum * step, Double(j - i) / 2 * step, sum * step)) }
                i = j
            }
            return Array(found.sorted { $0.power > $1.power }.prefix(most))
        }
    }

    /// The strongest signal's band, then the same with its neighbors joined
    /// (the tones of an FSK signal can stand apart).
    static func bands(samples: [Float], sampleRate: Double, within box: ClosedRange<Double>, noiseDensity: Double?) -> [Place] {
        guard let spectrum = Spectrum(samples, sampleRate: sampleRate, within: box, noiseDensity: noiseDensity) else { return [] }
        let level = spectrum.level, smooth = spectrum.smooth, first = spectrum.first, step = spectrum.step, floor = spectrum.floor
        guard floor > 0, let peak = smooth.indices.max(by: { smooth[$0] < smooth[$1] }), smooth[peak] > 2.5 * floor else {
            return [Place(band: box, snr: nil)]
        }
        let least = max(2 * floor, smooth[peak] * 1e-5)
        func place(gap: (Int) -> Int) -> Place {
            var lo = peak, hi = peak, grown = true
            while grown {
                grown = false
                let reach = gap(hi - lo + 1)
                if let next = (max(lo - reach, 0) ..< lo).first(where: { smooth[$0] > least }) { lo = next; grown = true }
                if hi + 1 < smooth.count, let next = (hi + 1 ... min(hi + reach, smooth.count - 1)).last(where: { smooth[$0] > least }) { hi = next; grown = true }
            }
            let total = level[lo ... hi].reduce(0, +), noise = floor * Double(hi - lo + 1)
            return Place(band: (Double(first + lo) - 0.5) * step ... (Double(first + hi) + 0.5) * step, snr: max(total - noise, 0) / noise)
        }
        // Room for what varies the level of a lone line.
        let shortest = max(100 * sampleRate / Double(samples.count / 2), (box.upperBound - box.lowerBound) / 100)
        func widened(_ p: Place) -> Place {
            let missing = shortest - (p.band.upperBound - p.band.lowerBound)
            guard missing > 0, let snr = p.snr else { return p }
            return Place(band: p.band.lowerBound - missing / 2 ... p.band.upperBound + missing / 2, snr: snr * (shortest - missing) / shortest)
        }
        let tight = place { max(3, $0 / 4) }, joined = place { max(4, 5 * $0 / 2) }
        return tight == joined ? [widened(tight)] : [widened(tight), widened(joined)]
    }

    /// The longest strong stretch, as sample positions. Gaps shorter than the
    /// keying of a slow signal don't end it.
    static func activePart(_ iq: [Float], sampleRate: Double, width: Double) -> Range<Int> {
        let count = iq.count / 2, seconds = Double(count) / sampleRate
        let window = max(min(0.5, max(0.03, seconds / 12)), 20 / max(width, 1))
        let block = max(1, Int(window * sampleRate / 4)), blocks = count / block
        guard blocks >= 8 else { return 0 ..< count }
        let raw = (0 ..< blocks).map { b -> Double in
            var sum = 0.0
            for i in 2 * b * block ..< 2 * (b + 1) * block { sum += Double(iq[i] * iq[i]) }
            return sum
        }
        let level = raw.indices.map { i -> Double in
            let part = raw[max(i - 2, 0) ... min(i + 1, blocks - 1)]
            return part.reduce(0, +) / Double(part.count)
        }
        let ordered = level.sorted(), high = ordered[9 * (blocks - 1) / 10], low = ordered[0]
        guard high > 2 * low else { return 0 ..< count }
        let least = low > 0.02 * high ? (low * high).squareRoot() : 0.15 * high
        var best = 0 ..< 0, bestEnergy = 0.0, i = 0
        while i < blocks {
            var j = i
            while j < blocks, (level[j] > least) == (level[i] > least) { j += 1 }
            let energy = level[i ..< j].reduce(0, +)
            if level[i] > least, energy > bestEnergy { (best, bestEnergy) = (i ..< j, energy) }
            i = j
        }
        var from = best.lowerBound > 0 ? best.lowerBound + 1 : 0, to = best.upperBound < blocks ? best.upperBound - 1 : blocks
        // The averaging reaches past a sudden start or end.
        if to - from > 8 {
            let inside = raw[from + 2 ..< to - 2].sorted(), least = 0.85 * inside[inside.count / 2]
            // Not with keying or fading, which vary the level by themselves.
            if inside[4 * inside.count / 5] < 1.25 * inside[inside.count / 5] {
                for _ in 0 ..< 3 {
                    if from > 0, raw[from] < least { from += 1 }
                    if to < blocks, raw[to - 1] < least { to -= 1 }
                }
            }
        }
        return to - from >= 4 ? from * block ..< (to == blocks ? count : to * block) : 0 ..< count
    }

    private func analyze(samples: [Float], sampleRate: Double, at place: Place) -> EncodingMeasurement {
        let width = place.band.upperBound - place.band.lowerBound, center = (place.band.lowerBound + place.band.upperBound) / 2
        var result = EncodingMeasurement(family: nil, certainty: .none, band: place.band, snrDB: place.snr.map { 10 * log10(max($0, 1e-6)) })
        guard let channel = Channel(from: samples, sampleRate: sampleRate, offset: center, bandwidth: min(1.15 * width, sampleRate)),
              channel.count >= 200 else {
            result.evidence = ["Too little signal to work with."]
            return result
        }
        var part = Self.activePart(channel.samples, sampleRate: channel.sampleRate, width: width)
        let most = Int(max(longestSeconds, 400 / width) * channel.sampleRate)
        if part.count > most { part = part.lowerBound ..< part.lowerBound + most }
        result.time = Double(part.lowerBound) / channel.sampleRate ... Double(part.upperBound) / channel.sampleRate
        // The noise outside the strongest stretch is not in the ratio any more.
        let share = Double(part.count) / Double(channel.count)
        let signal = Narrow(iq: Array(channel.samples[2 * part.lowerBound ..< 2 * part.upperBound]), rate: channel.sampleRate, width: width,
                            snr: place.snr.map { $0 / max(share, 0.02) })
        guard signal.count >= 200 else {
            result.evidence = ["Too little signal to work with."]
            return result
        }
        classify(signal, center: center, into: &result)
        return result
    }

    /// One signal, filtered out and centered on 0 Hz.
    struct Narrow {
        var iq: [Float]
        var rate: Double
        var width: Double
        var snr: Double?
        var count: Int { iq.count / 2 }
    }

    // MARK: The decision

    private func classify(_ signal: Narrow, center: Double, into result: inout EncodingMeasurement) {
        let n = signal.count, rate = signal.rate
        var level = [Float](repeating: 0, count: n), unit = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< n {
            let re = signal.iq[2 * i], im = signal.iq[2 * i + 1], m = (re * re + im * im).squareRoot()
            level[i] = m
            if m > 0 { (unit[2 * i], unit[2 * i + 1]) = (re / m, im / m) }
        }
        let high = level.sorted()[19 * (n - 1) / 20]
        guard high > 0 else {
            result.evidence = ["No signal."]
            return
        }
        let on = Double(level.reduce(0) { $0 + ($1 > 0.5 * high ? 1 : 0) }) / Double(n)
        let off = Double(level.reduce(0) { $0 + ($1 < 0.2 * high ? 1 : 0) }) / Double(n)
        let spread = Self.spread(level)
        // Noise alone spreads a steady level by 1 / sqrt(2 SNR).
        let noiseSpread = signal.snr.map { (1 / (2 * max($0, 0.5))).squareRoot() }
        let steady = spread < (noiseSpread.map { min(1.15 * $0 + 0.06, 0.42) } ?? 0.33)
        let squared = Self.strongestLine(ModulationClassifier.power(unit, n: n, order: 2), rate: rate)

        // 2. FSK, tones seen one by one.
        if let tones = tones(signal.iq, rate: rate), tones.clockFit >= clearClockFit, tones.symbolRate < 1.3 * signal.width, !(squared.share > 0.35 && spread > 0.25) {
            // A tone inside FM rests at its highs and lows, which can pass
            // for two tones: the better clock decides.
            if steady, signal.width > 4_000, let inside = tonesInsideFM(signal), inside.clockFit > tones.clockFit {
                fill(&result, inside, lowest: inside.base)
                result.carrierModulation = .fm
                return
            }
            fill(&result, tones, lowest: center + tones.base)
            return
        }
        // 3. A line that stays.
        let line = Self.strongestLine(signal.iq, rate: rate)
        if line.share > 0.2 {
            // A weak carrier's level also drops now and then: average over
            // 12 ms, which Morse survives, before calling that keying.
            var keyed = off > 0.1 && on > 0.1
            if keyed, (signal.snr ?? 0) < 15 { keyed = Self.isKeyed(signal, at: line.hertz) }
            if keyed {
                result.family = .onOff
                result.certainty = line.share > 0.35 ? .clear : .probable
                result.symbolRate = nil
                result.evidence = [String(format: "One frequency, switched on and off: on %.0f%% of the time.", 100 * on)]
                return
            }
            // What is left beside the line, against what varies the level:
            // equal for AM, twice for noise, far more for FM.
            let ratio = (1 - line.share) / line.share / max(spread * spread, 1e-9)
            if ratio < 1.5, spread > 1.4 * (noiseSpread ?? 0) + 0.03 {
                result.family = .analog
                result.carrierModulation = .am
                result.certainty = .probable
                result.evidence = [String(format: "A carrier with %.0f%% of the power, and a level that varies around it: AM.", 100 * line.share)]
                return
            }
            if ratio > 4, signal.width > 2_000, steady {
                setFM(&result, "The level is steady and the frequency varies around a carrier: FM.")
                return
            }
            if line.share > 0.45 {
                result.family = .carrier
                result.certainty = line.share > 0.7 ? .clear : .probable
                result.evidence = [String(format: "One steady line holds %.0f%% of the power.", 100 * line.share)]
                return
            }
        }
        // 4. Chirps.
        if let chirp = Self.chirp(signal) {
            result.family = .chirp
            result.certainty = .clear
            result.slope = MeasuredValue(chirp, uncertainty: 0.03 * abs(chirp), unit: .hertzPerSecond)
            result.evidence = ["The frequency slides at a steady rate."]
            return
        }
        // 5. Tones inside an FM channel. Looked for before the clock, because
        // tones at their highs and lows pass for symbols too.
        if steady, signal.width > 4_000, let inside = tonesInsideFM(signal), inside.clockFit >= clearClockFit {
            fill(&result, inside, lowest: inside.base)
            result.carrierModulation = .fm
            return
        }
        // 6. A symbol clock.
        var turns = [Float](repeating: 0, count: n)
        for i in 1 ..< n {
            let a = unit[2 * i] - unit[2 * i - 2], b = unit[2 * i + 1] - unit[2 * i - 1]
            turns[i] = a * a + b * b
        }
        if let clock = Self.clock(turns, rate: rate, from: 8 * rate / Double(n), to: rate / 2.2), clock.strength > 20, clock.hertz > signal.width / 8 {
            let value = MeasuredValue(clock.hertz, uncertainty: 1e-3 * clock.hertz, unit: .hertz)
            let evidence = String(format: "A steady clock of %@ symbols a second.", EncodingMeasurement.number(clock.hertz))
            if steady, signal.width > 1_000, let levels = Self.frequencyLevels(signal, symbolRate: clock.hertz) {
                result.family = .frequencyShift
                result.orders = levels.orders
                result.certainty = levels.orders.count == 1 ? .clear : .probable
                result.symbolRate = value
                if let spacing = levels.spacing { result.spacing = MeasuredValue(spacing, uncertainty: 0.15 * spacing, unit: .hertz) }
                result.evidence = [evidence, "The level is steady and the frequency steps between values."]
                return
            }
            if !steady || squared.share > 0.3 {
                let phases = Self.phases(signal, symbolRate: clock.hertz)
                result.symbolRate = value
                if let order = phases.order {
                    result.family = .phaseShift
                    result.orders = [order]
                    result.certainty = .clear
                    result.evidence = [evidence, "At the middle of each symbol the phase takes one of \(order) values."]
                } else if phases.levelSpread < (noiseSpread ?? 0.1) + 0.12 {
                    result.family = .phaseShift
                    result.certainty = .probable
                    result.evidence = [evidence, "The level is the same at the middle of every symbol, which suggests PSK. "
                        + "The number of phases could not be told."]
                } else {
                    result.family = .unclear
                    result.certainty = .probable
                    result.evidence = [evidence, "Neither the tones nor the phases fall into clear groups."]
                }
                return
            }
        }
        if squared.share > 0.3, line.share < 0.2 {
            result.family = .phaseShift
            result.orders = [2]
            result.certainty = .probable
            result.evidence = ["A line appears only when the signal is squared, as with two opposite phases."]
            return
        }
        // 7. OFDM.
        if spread > 0.4, let symbols = Self.cyclicPrefix(signal) {
            result.family = .manyCarriers
            result.certainty = .clear
            result.spacing = MeasuredValue(1 / symbols.useful, uncertainty: 0.01 / symbols.useful, unit: .hertz)
            result.symbolRate = MeasuredValue(1 / symbols.whole, uncertainty: 0.01 / symbols.whole, unit: .hertz)
            result.evidence = [String(format: "Every symbol begins with a copy of its end, %.3g ms apart.", 1e3 * symbols.useful)]
            return
        }
        // 8. Steady level without a clock: FM.
        if steady {
            // Under about 9 dB the clock of a data signal no longer shows.
            if let snr = signal.snr, snr < 8 {
                result.evidence = ["The level is steady and the frequency varies, as with FM, but the signal is too weak to tell voice from data."]
            } else if signal.width > 4_000 {
                setFM(&result, "The level is steady and the frequency varies without steps: FM.")
            } else {
                result.family = .analog
                result.certainty = .probable
                result.evidence = ["The level is steady and the frequency slides without steps, as with a picture or a fax."]
            }
            return
        }
        if signal.width < 6_000, Self.slowVariation(level, rate: rate) > 0.6 {
            result.family = .analog
            result.certainty = .probable
            result.evidence = ["The level rises and falls a few times a second with no carrier and no clock, as with a voice on single sideband."]
            return
        }
        result.evidence = ["No tones, symbol clock, carrier or chirp could be made out" + ((signal.snr ?? 10) < 4 ? ". The signal is weak." : ".")]
    }

    /// Tones in the audio of an FM channel, in audio hertz.
    private func tonesInsideFM(_ signal: Narrow) -> Tones? {
        let audio = Self.discriminate(signal), middle = 1_700.0
        guard let inside = Channel(from: audio, sampleRate: signal.rate, offset: middle, bandwidth: 2_900),
              var tones = tones(inside.samples, rate: inside.sampleRate) else { return nil }
        tones.base += middle
        return tones
    }

    private func setFM(_ result: inout EncodingMeasurement, _ reason: String) {
        result.family = .analog
        result.carrierModulation = .fm
        result.certainty = .probable
        result.evidence = [reason]
    }

    private func fill(_ result: inout EncodingMeasurement, _ tones: Tones, lowest: Double) {
        result.family = .frequencyShift
        result.orders = [tones.count]
        result.certainty = tones.fit > 0.88 && tones.clockFit > 0.6 ? .clear : .probable
        result.spacing = MeasuredValue(tones.spacing, uncertainty: 0.01 * tones.spacing, unit: .hertz)
        result.symbolRate = MeasuredValue(tones.symbolRate, uncertainty: 0.015 * tones.symbolRate, unit: .hertz)
        result.lowestTone = MeasuredValue(lowest, uncertainty: 0.05 * tones.spacing, unit: .hertz)
        result.hasHDLCFraming = tones.count == 2 && tones.flags >= 3 && 6 * tones.tooLong <= tones.flags
        result.evidence = [String(format: "The frequency rests on %d tones %@ apart (fit %.0f%%).", tones.count,
                                  EncodingMeasurement.hertz(tones.spacing), 100 * tones.fit),
                           String(format: "It changes tone to a clock of %@ symbols a second (fit %.0f%%).",
                                  EncodingMeasurement.number(tones.symbolRate), 100 * tones.clockFit)]
        if result.hasHDLCFraming { result.evidence.append("HDLC flags were found \(tones.flags) times, as in packet radio.") }
    }

    // MARK: Tones

    struct Tones {
        var count: Int
        /// Lowest tone, hertz from the input's 0 Hz.
        var base: Double
        var spacing: Double
        var fit: Double
        var symbolRate = 0.0
        var clockFit = 0.0
        /// Runs of seven symbols on one tone (an HDLC flag with NRZI), and longer ones.
        var flags = 0
        var tooLong = 0
    }

    private func tones(_ iq: [Float], rate: Double) -> Tones? {
        let count = iq.count / 2, capacity = 2_500
        var best: Tones?, bestScore = 0.0, window = 8
        var frequency = [Float](repeating: 0, count: capacity), share = frequency
        while window <= count / 12, window <= 4_096 {
            defer { window = Int(Double(window) * 1.414) + 1 }
            if Task.isCancelled { return nil }
            // Spread over the whole signal when there is more than is needed.
            let hop = max(1, window / 8)
            let frames = Int(dsp_encoding_track(iq, count, Int32(window), Int32(hop), Int32(capacity), &frequency, &share))
            guard frames >= 30 else { break }
            let mean = Double(share[0 ..< frames].reduce(0, +)) / Double(frames)
            if mean < 0.5, window > 32 { break }
            guard mean >= 0.55 else { continue }
            // Only where the frequency stays put a moment either side.
            let limit = Float(0.12 / Double(window))
            var resting: [Double] = []
            for i in 2 ..< frames - 2 where abs(frequency[i] - frequency[i - 2]) < limit && abs(frequency[i] - frequency[i + 2]) < limit {
                resting.append(Double(frequency[i]) * rate)
            }
            guard resting.count >= max(20, 6 * frames / 100) else { continue }
            let ordered = resting.sorted(), low = ordered[ordered.count / 50], high = ordered[ordered.count - 1 - ordered.count / 50]
            let span = high - low, resolution = rate / Double(window)
            guard span > 0.5 * resolution else { continue }
            let some = Self.thinned(resting, to: 600)
            var spacing = 0.0
            let fit = dsp_encoding_grid(some, Int32(some.count), max(0.4 * resolution, span / 40), 1.25 * span, 1_500, 0.97, &spacing)
            guard spacing > 0 else { continue }
            var re = 0.0, im = 0.0
            for f in resting {
                re += cos(2 * .pi * f / spacing)
                im += sin(2 * .pi * f / spacing)
            }
            let phase = atan2(im, re) / (2 * .pi) * spacing
            var used: [Int: Int] = [:]
            for f in resting { used[Int(((f - phase) / spacing).rounded()), default: 0] += 1 }
            let real = used.filter { Double($0.value) >= 0.01 * Double(resting.count) }.keys
            guard let first = real.min(), let last = real.max(), last > first, last - first < 64 else { continue }
            let places = last - first + 1, filled = Double(real.count) / Double(places)
            let score = fit * min(1, mean + 0.2) * filled.squareRoot()
            if score > bestScore {
                bestScore = score
                best = Tones(count: places, base: phase + Double(first) * spacing, spacing: spacing, fit: fit)
            }
        }
        guard var tones = best, bestScore >= clearToneFit else { return nil }
        findClock(&tones, iq, rate: rate)
        return tones
    }

    /// The symbol rate, from the moments the strongest tone changes.
    private func findClock(_ tones: inout Tones, _ iq: [Float], rate: Double) {
        let count = iq.count / 2
        var index = [UInt8](repeating: 0, count: count)
        for turns in [0.6, 1, 2, 4, 8] {
            let length = Int((turns / tones.spacing * rate).rounded())
            guard length >= 2, length <= count / 20 else { continue }
            guard dsp_encoding_strongest(iq, count, tones.base / rate, tones.spacing / rate, Int32(tones.count), Int32(length), &index) == 0
            else { return }
            // Stretches on one tone, without the flicker between two.
            var stretches: [(from: Int, to: Int, tone: UInt8)] = [], i = 0
            while i < count {
                var j = i + 1
                while j < count, index[j] == index[i] { j += 1 }
                if Double(j - i) >= 0.35 * Double(length) { stretches.append((i, j, index[i])) }
                i = j
            }
            guard stretches.count > 12 else { continue }
            var changes: [Double] = []
            for (a, b) in zip(stretches, stretches.dropFirst()) where a.tone != b.tone { changes.append(Double(a.to + b.from) / 2 / rate) }
            guard changes.count >= 12 else { continue }
            // Over a few changes only, so a small error in the clock doesn't add up.
            var gaps: [Double] = []
            for reach in 1 ... 4 { gaps += zip(changes, changes.dropFirst(reach)).map { $1 - $0 } }
            let single = zip(changes, changes.dropFirst()).map { $1 - $0 }.sorted()
            let most = 1.25 * single[single.count / 2], least = max(0.4 / tones.spacing, most / 12)
            guard most > least else { continue }
            var period = 0.0
            let some = Self.thinned(gaps, to: 1_500)
            let fit = dsp_encoding_grid(some, Int32(some.count), least, most, 1_500, 0.92, &period)
            guard fit > tones.clockFit, period > 0 else { continue }
            tones.clockFit = fit
            tones.symbolRate = 1 / period
            let runs = zip(changes, changes.dropFirst()).map { Int((($1 - $0) / period).rounded()) }
            tones.flags = runs.reduce(0) { $0 + ($1 == 7 ? 1 : 0) }
            tones.tooLong = runs.reduce(0) { $0 + ($1 > 7 ? 1 : 0) }
        }
    }

    static func thinned(_ values: [Double], to most: Int) -> [Double] {
        guard values.count > most else { return values }
        return (0 ..< most).map { values[$0 * values.count / most] }
    }

    /// Two lines far apart that take turns: FSK with a wide shift. Each tone
    /// fades on its own on shortwave, and the noise between them hides the
    /// pair from the search above, so the levels of just the two are compared.
    private func pairOfTones(samples: [Float], sampleRate: Double, within box: ClosedRange<Double>, noiseDensity: Double?) -> EncodingMeasurement? {
        guard let spectrum = Spectrum(samples, sampleRate: sampleRate, within: box, noiseDensity: noiseDensity) else { return nil }
        let lines = spectrum.lines(most: 6)
        var best: EncodingMeasurement?, strongest = Self.takingTurns
        for (i, one) in lines.enumerated() {
            for other in lines.dropFirst(i + 1) where other.power > 0.05 * one.power && !Task.isCancelled {
                let low = one.hertz < other.hertz ? one : other, high = one.hertz < other.hertz ? other : one, shift = high.hertz - low.hertz
                guard shift > 2.5 * (low.half + high.half), shift < 5_000 else { continue }
                let band = low.hertz - low.half ... high.hertz + high.half, center = (low.hertz + high.hertz) / 2
                guard let channel = Channel(from: samples, sampleRate: sampleRate, offset: center, bandwidth: min(1.3 * (band.upperBound - band.lowerBound), sampleRate))
                else { continue }
                let rate = channel.sampleRate, iq = Array(channel.samples.prefix(2 * Int(longestSeconds * rate)))
                let turns = Self.alternation(iq, rate: rate, tones: (-shift / 2, shift / 2))
                guard turns < strongest else { continue }
                strongest = turns
                let clock = Self.turnClock(iq, rate: rate, tones: (-shift / 2, shift / 2))
                let noise = spectrum.floor * (band.upperBound - band.lowerBound)
                var result = EncodingMeasurement(family: .frequencyShift, certainty: clock == nil ? .probable : .clear, orders: [2], band: band,
                                                 time: 0 ... Double(iq.count / 2) / rate, snrDB: 10 * log10(max((low.power + high.power) / noise, 1e-6)))
                result.spacing = MeasuredValue(shift, uncertainty: max(0.01 * shift, spectrum.step / 2), unit: .hertz)
                result.lowestTone = MeasuredValue(low.hertz, uncertainty: spectrum.step, unit: .hertz)
                result.evidence = ["Two tones \(EncodingMeasurement.hertz(shift)) apart take turns: one is on while the other is off."]
                if let clock {
                    result.symbolRate = MeasuredValue(clock, uncertainty: 2e-3 * clock, unit: .hertz)
                    result.evidence.append("They change to a steady clock of \(EncodingMeasurement.number(clock)) symbols a second.")
                }
                best = result
            }
        }
        return best
    }

    /// Correlation of two tones' levels below which they take turns. Two
    /// signals that have nothing to do with each other are near 0.
    private static let takingTurns = -0.35

    /// The correlation between the levels of two tones, over the moving
    /// average in which it is the most negative.
    static func alternation(_ iq: [Float], rate: Double, tones: (Double, Double)) -> Double {
        let count = iq.count / 2
        var least = 0.0
        for seconds in [0.005, 0.01, 0.02, 0.04] {
            let length = Int(seconds * rate)
            guard length >= 4, seconds * abs(tones.1 - tones.0) >= 1.5, count > 80 * length else { continue }
            let hop = max(1, length / 4)
            least = min(least, correlation(quick(levels(iq, rate: rate, at: tones.0, length: length, hop: hop)),
                                           quick(levels(iq, rate: rate, at: tones.1, length: length, hop: hop))))
        }
        return least
    }

    /// A level without its slow changes: fading, and two stations that
    /// answer each other, which take turns as well, but far more slowly.
    private static func quick(_ level: [Double]) -> [Double] {
        let reach = 24
        var sums = [0.0]
        sums.reserveCapacity(level.count + 1)
        for v in level { sums.append(sums[sums.count - 1] + v) }
        return level.indices.map { i in
            let from = max(i - reach, 0), to = min(i + reach + 1, level.count)
            return level[i] - (sums[to] - sums[from]) / Double(to - from)
        }
    }

    /// The level at one frequency, over windows of `length` samples.
    private static func levels(_ iq: [Float], rate: Double, at hertz: Double, length: Int, hop: Int) -> [Double] {
        let count = iq.count / 2
        var re = [0.0], im = [0.0]
        re.reserveCapacity(count + 1)
        im.reserveCapacity(count + 1)
        for i in 0 ..< count {
            let turn = -2 * Double.pi * hertz * Double(i) / rate, c = cos(turn), s = sin(turn)
            let a = Double(iq[2 * i]), b = Double(iq[2 * i + 1])
            re.append(re[i] + a * c - b * s)
            im.append(im[i] + a * s + b * c)
        }
        return stride(from: 0, to: count - length, by: hop).map { i in
            let x = re[i + length] - re[i], y = im[i + length] - im[i]
            return (x * x + y * y).squareRoot()
        }
    }

    /// The symbol rate of two tones that take turns, too weak to see single
    /// changes: how much the balance between them changes has a line at it.
    static func turnClock(_ iq: [Float], rate: Double, tones: (Double, Double)) -> Double? {
        let count = iq.count / 2
        var found: [(hertz: Double, strength: Double)] = []
        for seconds in [0.005, 0.0075, 0.01, 0.0133, 0.02] {
            let length = Int(seconds * rate)
            guard length >= 6, seconds * abs(tones.1 - tones.0) >= 1.5, count > 80 * length else { continue }
            let hop = length / 6, lag = 5
            let sides = [tones.0, tones.1].map { hertz -> [Double] in
                let power = levels(iq, rate: rate, at: hertz, length: length, hop: hop).map { $0 * $0 }
                let mean = max(power.reduce(0, +) / Double(power.count), 1e-300)
                return power.map { $0 / mean }
            }
            let balance = zip(sides[0], sides[1]).map { $0 - $1 }
            let change = zip(balance, balance.dropFirst(lag)).map { abs($1 - $0) }, mean = change.reduce(0, +) / Double(change.count)
            var size = 1_024
            while size < 2 * change.count { size *= 2 }
            // In the middle, where the spectrum's window is flat.
            var padded = [Float](repeating: 0, count: 2 * size), power = [Double](repeating: 0, count: size)
            for (i, value) in change.enumerated() { padded[2 * ((size - change.count) / 2 + i)] = Float(value - mean) }
            guard dsp_encoding_power(padded, size, Int32(size), &power) > 0 else { continue }
            let step = rate / Double(hop) / Double(size), first = Int(20 / step), last = min(size / 2 - 2, Int(1.2 / seconds / step))
            guard first >= 1, last > first + 50 else { continue }
            let typical = power[first ... last].sorted()[(last - first) / 2]
            for k in first ... last where power[k] > 36 * typical && power[k] >= power[k - 1] && power[k] >= power[k + 1] {
                found.append((Double(k) * step, (power[k] / typical).squareRoot()))
            }
        }
        guard let best = found.max(by: { $0.strength < $1.strength }) else { return nil }
        // Slower data sent on a faster clock has a line at a part of the clock, too.
        let multiples = found.filter { line in
            let times = (line.hertz / best.hertz).rounded()
            return times >= 2 && times <= 4 && abs(line.hertz - times * best.hertz) < 0.01 * best.hertz && line.strength > 0.7 * best.strength
        }
        return (multiples.max { $0.hertz < $1.hertz } ?? best).hertz
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(min(a.count, b.count))
        guard n > 2 else { return 0 }
        let meanA = a.reduce(0, +) / n, meanB = b.reduce(0, +) / n
        var ab = 0.0, aa = 0.0, bb = 0.0
        for (x, y) in zip(a, b) {
            ab += (x - meanA) * (y - meanB)
            aa += (x - meanA) * (x - meanA)
            bb += (y - meanB) * (y - meanB)
        }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
    }

    // MARK: Parts of the other steps

    static func spread(_ values: [Float]) -> Double {
        guard !values.isEmpty else { return 0 }
        var sum = 0.0, squares = 0.0
        for v in values {
            sum += Double(v)
            squares += Double(v) * Double(v)
        }
        let mean = sum / Double(values.count)
        return mean > 0 ? max(squares / Double(values.count) - mean * mean, 0).squareRoot() / mean : 0
    }

    /// Whether a line is switched on and off, seen through a narrow filter.
    static func isKeyed(_ signal: Narrow, at hertz: Double) -> Bool {
        let n = signal.count, length = max(1, Int(0.012 * signal.rate))
        guard n > 4 * length else { return false }
        var re = 0.0, im = 0.0, mixed = [(Double, Double)](), level = [Float]()
        mixed.reserveCapacity(n)
        level.reserveCapacity(n)
        for i in 0 ..< n {
            let turn = -2 * Double.pi * hertz * Double(i) / signal.rate, c = cos(turn), s = sin(turn)
            let a = Double(signal.iq[2 * i]), b = Double(signal.iq[2 * i + 1])
            mixed.append((a * c - b * s, a * s + b * c))
            re += mixed[i].0
            im += mixed[i].1
            if i >= length {
                re -= mixed[i - length].0
                im -= mixed[i - length].1
            }
            level.append(Float((re * re + im * im).squareRoot()))
        }
        let high = level.sorted()[9 * (n - 1) / 10]
        let low = level.reduce(0) { $0 + ($1 < 0.35 * high ? 1 : 0) }, up = level.reduce(0) { $0 + ($1 > 0.65 * high ? 1 : 0) }
        return 10 * low > n && 10 * up > n
    }

    /// The strongest line's frequency and its share of all power.
    static func strongestLine(_ iq: [Float], rate: Double, largest: Int = 1 << 16) -> (hertz: Double, share: Double) {
        let count = iq.count / 2
        var size = 256
        while size * 2 <= count, size < largest { size *= 2 }
        var power = [Double](repeating: 0, count: size)
        guard dsp_encoding_power(iq, count, Int32(size), &power) > 0 else { return (0, 0) }
        let total = power.reduce(0, +)
        guard total > 0, let peak = power.indices.max(by: { power[$0] < power[$1] }) else { return (0, 0) }
        let near = (-2 ... 2).reduce(0) { $0 + power[(peak + $1 + size) % size] }
        return (Double(peak < size / 2 ? peak : peak - size) * rate / Double(size), near / total)
    }

    /// The strongest line in the spectrum of a real series, against the
    /// level around it. Sharp edges give lines at every multiple of the
    /// clock: the lowest clear one is taken.
    static func clock(_ values: [Float], rate: Double, from low: Double, to high: Double) -> (hertz: Double, strength: Double)? {
        let count = values.count
        guard count >= 256 else { return nil }
        let mean = values.reduce(0, +) / Float(count)
        var iq = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count { iq[2 * i] = values[i] - mean }
        var size = 256
        while size * 2 <= count, size < 1 << 17 { size *= 2 }
        var power = [Double](repeating: 0, count: size)
        guard dsp_encoding_power(iq, count, Int32(size), &power) > 0 else { return nil }
        let first = max(4, Int(low * Double(size) / rate)), last = min(size / 2 - 2, Int(high * Double(size) / rate))
        guard last > first + 4 else { return nil }
        let typical = Array(power[first ... last]).sorted()[(last - first) / 2]
        func around(_ k: Int) -> Double {
            let part = Array(power[max(1, k - 50) ... min(size / 2 - 1, k + 50)]).sorted()
            return max(part[part.count / 2], 0.3 * typical)
        }
        // Only lines worth the sort are compared with their surroundings.
        var best = (bin: 0, ratio: 0.0), lines: [(bin: Int, ratio: Double)] = []
        for k in first ... last where power[k] > 6 * typical * 0.3 && power[k] >= power[k - 1] && power[k] >= power[k + 1] {
            let ratio = power[k] / max(around(k), 1e-300)
            guard ratio > 12 else { continue }
            lines.append((k, ratio))
            if ratio > best.ratio { best = (k, ratio) }
        }
        guard best.ratio > 0, let line = lines.first(where: { $0.ratio > 0.25 * best.ratio }) else { return nil }
        let l = log(max(power[line.bin - 1], 1e-300)), c = log(power[line.bin]), r = log(max(power[line.bin + 1], 1e-300)), bend = l - 2 * c + r
        let delta = bend < 0 ? max(min(0.5 * (l - r) / bend, 0.5), -0.5) : 0
        return ((Double(line.bin) + delta) * rate / Double(size), line.ratio)
    }

    /// Slope in hertz per second when the product of the signal and a
    /// delayed copy has a line that moves with the delay.
    static func chirp(_ signal: Narrow) -> Double? {
        let n = signal.count
        var slopes: [Double] = []
        for turns in [1.0, 2, 4, 8, 16, 32, 64, 128] {
            let lag = Int((turns * signal.rate / signal.width).rounded())
            guard lag >= 1, lag <= n / 8 else { continue }
            var product = [Float](repeating: 0, count: 2 * (n - lag))
            for i in 0 ..< n - lag {
                let a = signal.iq[2 * (i + lag)], b = signal.iq[2 * (i + lag) + 1], c = signal.iq[2 * i], d = signal.iq[2 * i + 1]
                product[2 * i] = a * c + b * d
                product[2 * i + 1] = b * c - a * d
            }
            let line = strongestLine(product, rate: signal.rate, largest: 4_096)
            let bin = signal.rate / Double(min(4_096, max(256, n / 2)))
            if line.share > 0.3, abs(line.hertz) > 8 * bin { slopes.append(line.hertz * signal.rate / Double(lag)) }
        }
        // A short delay can measure the slope badly: most must agree.
        slopes.sort()
        guard slopes.count >= 2 else { return nil }
        let middle = slopes[slopes.count / 2], agreeing = slopes.filter { abs($0 - middle) < 0.08 * abs(middle) }
        guard agreeing.count >= 2, 2 * agreeing.count > slopes.count else { return nil }
        return agreeing.reduce(0, +) / Double(agreeing.count)
    }

    /// Instantaneous frequency, hertz, as the real part of a complex series,
    /// without its mean.
    static func discriminate(_ signal: Narrow) -> [Float] {
        let n = signal.count
        var out = [Float](repeating: 0, count: 2 * n), sum = 0.0
        for i in 1 ..< n {
            let a = signal.iq[2 * i], b = signal.iq[2 * i + 1], c = signal.iq[2 * i - 2], d = signal.iq[2 * i - 1]
            let f = Double(atan2(b * c - a * d, a * c + b * d)) * signal.rate / (2 * .pi)
            out[2 * i] = Float(f)
            sum += f
        }
        let mean = Float(sum / Double(n))
        for i in 1 ..< n { out[2 * i] -= mean }
        return out
    }

    /// Frequency at the middle of each symbol: two or four even steps?
    static func frequencyLevels(_ signal: Narrow, symbolRate: Double) -> (orders: [Int], spacing: Double?)? {
        let frequency = discriminate(signal), n = signal.count, step = signal.rate / symbolRate
        let length = max(1, Int((0.5 * step).rounded()))
        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0 ..< n { sums[i + 1] = sums[i] + Double(frequency[2 * i]) }
        let symbols = min(Int(Double(n) / step) - 2, 4_000)
        guard symbols >= 50 else { return nil }
        // The best moment to look is where two groups are tightest.
        var values: [Double] = [], tightest = Double.infinity
        for tenth in 0 ..< 10 {
            let taken = (0 ..< symbols).map { s -> Double in
                let middle = Int((Double(s) + 0.5 + Double(tenth) / 10) * step), from = max(0, middle - length / 2), to = min(n, from + length)
                return (sums[to] - sums[from]) / Double(max(to - from, 1))
            }
            let median = taken.sorted()[symbols / 2], upper = taken.filter { $0 > median }, lower = taken.filter { $0 <= median }
            guard !upper.isEmpty, !lower.isEmpty else { continue }
            let all = deviation(taken), left = ((deviation(upper) * deviation(upper) + deviation(lower) * deviation(lower)) / 2).squareRoot()
            if all > 0, left / all < tightest { (tightest, values) = (left / all, taken) }
        }
        guard values.count == symbols else { return nil }
        let ordered = values.sorted(), low = ordered[symbols / 20], high = ordered[symbols - 1 - symbols / 20]
        let mean = values.reduce(0, +) / Double(symbols)
        var scores: [Int: (left: Double, spacing: Double)] = [:]
        for levels in [2, 4] {
            for stretch in stride(from: 0.7, through: 1.3, by: 0.04) {
                let spacing = (high - low) / Double(levels - 1) * stretch
                guard spacing > 0 else { continue }
                for shift in stride(from: -0.25, through: 0.25, by: 0.05) {
                    let center = mean + shift * spacing, half = Double(levels - 1) / 2
                    var used = [Int](repeating: 0, count: levels), squares = 0.0
                    for v in values {
                        let k = min(max(((v - center) / spacing + half).rounded(), 0), Double(levels - 1)), e = v - center - (k - half) * spacing
                        squares += e * e
                        used[Int(k)] += 1
                    }
                    guard (used.min() ?? 0) * 100 >= 8 * symbols else { continue }
                    let left = (squares / Double(symbols)).squareRoot() / spacing
                    if left < scores[levels]?.left ?? .infinity { scores[levels] = (left, spacing) }
                }
            }
        }
        // Values spread evenly give 0.29.
        let two = scores[2]?.left ?? 1, four = scores[4]?.left ?? 1
        guard min(two, four) < 0.27 else { return nil }
        if four < 0.2, four < 0.85 * two { return ([4], scores[4]?.spacing) }
        if two < 0.215 { return ([2], scores[2]?.spacing) }
        return ([2, 4], nil)
    }

    static func deviation(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
    }

    /// Looks at the middle of each symbol: how many phases, and how even the level.
    static func phases(_ signal: Narrow, symbolRate: Double) -> (order: Int?, levelSpread: Double) {
        let n = signal.count, step = signal.rate / symbolRate, length = max(1, Int(0.7 * step)), symbols = Int(Double(n) / step) - 2
        guard symbols >= 64 else { return (nil, 1) }
        var re = [Double](repeating: 0, count: n + 1), im = re
        for i in 0 ..< n {
            re[i + 1] = re[i] + Double(signal.iq[2 * i])
            im[i + 1] = im[i] + Double(signal.iq[2 * i + 1])
        }
        var best: [Int: Double] = [:], levelSpread = 1.0
        for eighth in 0 ..< 8 {
            var taken = [Float](repeating: 0, count: 2 * symbols), levels = [Float](repeating: 0, count: symbols)
            for s in 0 ..< symbols {
                // Between samples the running sums are read by interpolation.
                let from = (Double(s) + Double(eighth) / 8) * step, to = from + Double(length)
                func at(_ sums: [Double], _ x: Double) -> Double {
                    let k = min(Int(x), n - 1)
                    return sums[k] + (sums[k + 1] - sums[k]) * (x - Double(k))
                }
                let a = Float(at(re, to) - at(re, from)), b = Float(at(im, to) - at(im, from)), m = (a * a + b * b).squareRoot()
                levels[s] = m
                if m > 0 { (taken[2 * s], taken[2 * s + 1]) = (a / m, b / m) }
            }
            levelSpread = min(levelSpread, spread(levels))
            for order in [2, 4, 8] {
                let share = strongestLine(ModulationClassifier.power(taken, n: symbols, order: order), rate: symbolRate, largest: 1_024).share
                best[order] = max(best[order] ?? 0, share)
            }
        }
        // The lowest power with a clear line; noise alone stays under about 0.05.
        return ([2, 4, 8].first { (best[$0] ?? 0) > 0.25 }, levelSpread)
    }

    /// Useful and whole symbol length of an OFDM signal, seconds.
    static func cyclicPrefix(_ signal: Narrow) -> (useful: Double, whole: Double)? {
        let n = signal.count
        var size = 1_024
        while size < 2 * n, size < 1 << 19 { size *= 2 }
        let used = min(n, size / 2)
        guard let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        var buffer = [Float](repeating: 0, count: 2 * size)
        for i in 0 ..< 2 * used { buffer[i] = signal.iq[i] }
        buffer.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        for k in 0 ..< size {
            buffer[2 * k] = buffer[2 * k] * buffer[2 * k] + buffer[2 * k + 1] * buffer[2 * k + 1]
            buffer[2 * k + 1] = 0
        }
        buffer.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        let zero = Double(buffer[0]), from = Int(0.0005 * signal.rate) + 8, to = used / 4
        guard zero > 0, to > from + 16 else { return nil }
        let match = (from ..< to).map { k -> Double in
            let re = Double(buffer[2 * k]), im = Double(buffer[2 * k + 1])
            return (re * re + im * im).squareRoot() / zero / (1 - Double(k) / Double(used))
        }
        guard let peak = match.indices.max(by: { match[$0] < match[$1] }) else { return nil }
        let typical = match.sorted()[match.count / 2], lag = from + peak, useful = Double(lag) / signal.rate
        guard match[peak] > 0.04, match[peak] > 6 * typical, useful * signal.width > 8 else { return nil }
        // The copies come once a symbol, a little longer than the useful part.
        var re = 0.0, im = 0.0
        var product = [Float](repeating: 0, count: 2 * (n - lag))
        for i in 0 ..< n - lag {
            let a = signal.iq[2 * i], b = signal.iq[2 * i + 1], c = signal.iq[2 * (i + lag)], d = signal.iq[2 * (i + lag) + 1]
            product[2 * i] = a * c + b * d
            product[2 * i + 1] = b * c - a * d
            re += Double(product[2 * i])
            im += Double(product[2 * i + 1])
        }
        let m = (re * re + im * im).squareRoot()
        guard m > 0 else { return nil }
        let along = (0 ..< n - lag).map { (Double(product[2 * $0]) * re + Double(product[2 * $0 + 1]) * im) / m }.map(Float.init)
        guard let clock = clock(along, rate: signal.rate, from: 1 / 1.5 / useful, to: 1 / 1.02 / useful), clock.strength > 15 else { return nil }
        return (useful, 1 / clock.hertz)
    }

    /// How much the level over 40 ms varies.
    static func slowVariation(_ level: [Float], rate: Double) -> Double {
        let block = max(1, Int(0.04 * rate)), blocks = level.count / block
        guard blocks >= 10 else { return 0 }
        return spread((0 ..< blocks).map { b in level[b * block ..< (b + 1) * block].reduce(0) { $0 + $1 * $1 } / Float(block) })
    }
}
