// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// The fixed symbols of the MIL-STD-188-110A serial tone waveform (kept in
/// 110B and 110C, section 5.3.2): 2400 symbols a second, eight phases, on
/// 1800 Hz. Symbols are 0 to 7, steps of 45 degrees.
enum SerialTone {
    static let symbolRate = 2_400.0
    /// Carrier above the dial frequency of an upper sideband receiver.
    static let carrierHz = 1_800.0
    /// The randomizer starts over after this many symbols.
    static let scramblerLength = 160
    /// One preamble segment, 0.2 s. A transmission starts with 3 or 24.
    static let segmentLength = 480

    /// The data randomizer: a 12-bit register loaded with BAD (hex) and
    /// shifted eight times a symbol; its low three bits are the symbol. The
    /// taps are those of x^12 + x^6 + x^4 + x + 1.
    static let dataScrambler: [UInt8] = {
        var register = 0xBAD
        var out: [UInt8] = []
        for _ in 0 ..< scramblerLength {
            for _ in 0 ..< 8 {
                let carry = register & 0x800 != 0
                register = (register << 1) & 0xFFF
                if carry { register ^= 0x053 }
            }
            out.append(UInt8(register & 7))
        }
        return out
    }()

    /// Added to the preamble, over and over.
    static let syncScrambler: [UInt8] = [
        7, 4, 3, 0, 5, 1, 5, 0, 2, 2, 1, 1, 5, 7, 4, 3, 5, 0, 2, 6, 2, 1, 6, 2, 0, 0, 5, 0, 5, 2, 6, 6,
    ]

    /// The eight orthogonal patterns a preamble symbol is spread with.
    static let spreading: [[UInt8]] = [
        [0, 0, 0, 0, 0, 0, 0, 0], [0, 4, 0, 4, 0, 4, 0, 4], [0, 0, 4, 4, 0, 0, 4, 4], [0, 4, 4, 0, 0, 4, 4, 0],
        [0, 0, 0, 0, 4, 4, 4, 4], [0, 4, 0, 4, 4, 0, 4, 0], [0, 0, 4, 4, 4, 4, 0, 0], [0, 4, 4, 0, 4, 0, 0, 4],
    ]

    /// The preamble symbols that never change, by place in the segment of
    /// 15. Places 9 and 10 give the speed and interleaving, 11 to 13 count
    /// down.
    static let fixedPreamble: [(place: Int, symbol: Int)] = [
        (0, 0), (1, 1), (2, 3), (3, 0), (4, 1), (5, 3), (6, 1), (7, 2), (8, 0), (14, 0),
    ]

    /// One preamble symbol as it is sent: 32 symbols on the air.
    static func spread(_ symbol: Int) -> [UInt8] {
        (0 ..< 32).map { (spreading[symbol][$0 % 8] + syncScrambler[$0]) % 8 }
    }
}

/// Known symbols at fixed places in a frame.
struct KnownPattern {
    var positions: [Int]
    var blockLength: Int
    /// Block after block, one version after the other.
    var symbols: [UInt8]
    var alternatives = 1
    /// Frame length, symbols; 0 when it is looked for once.
    var period: Int

    struct Match {
        var coherence = 0.0
        /// Mean and spread that noise alone gives.
        var noise = 1.0
        var spread = 1.0
        /// Blocks it rests on, those with little energy counted for less.
        var blocks = 0.0
        /// Start, samples, two a symbol.
        var offset = 0
        var frequencyHz = 0.0
        /// Length of the sender's symbols against nominal, a fraction.
        var stretch = 0.0
        /// How far above noise, in its standard deviations.
        var sigma: Double { (coherence - noise) / spread }
    }

    /// Patterns nobody sends, built like this one: its symbols backwards, with
    /// the phase turning the other way, and both. A signal with a rhythm of its own, such
    /// as a radar's sweeps, can fit any pattern to some degree; it then fits
    /// these as well.
    var decoys: [KnownPattern] {
        var backwards = self, mirrored = self, both = self
        let block = blockLength
        for i in symbols.indices {
            let start = i / block * block
            backwards.symbols[i] = symbols[start + block - 1 - (i - start)]
            mirrored.symbols[i] = (8 - symbols[i]) % 8
        }
        both.symbols = backwards.symbols.map { (8 - $0) % 8 }
        return [backwards, mirrored, both]
    }

    func search(_ iq: [Float], symbolRate: Double, frequencies: [Double], stretches: [Double] = [0]) -> Match? {
        var found = dsp_known_match()
        let relative = frequencies.map { $0 / symbolRate }
        var where_: [Int32] = []
        for p in positions { where_.append(Int32(p)) }
        // The match of one block is exponential in noise; the best of
        // several has the mean 1 + 1/2 + 1/3 ... and a smaller spread.
        var mean = 0.0, variance = 0.0
        for k in 1 ... alternatives {
            mean += 1 / Double(k)
            variance += 1 / Double(k * k)
        }
        let length = Double(blockLength)
        guard dsp_known_search(iq, Int32(iq.count / 2), symbols, where_, Int32(positions.count), Int32(blockLength), Int32(alternatives),
                               Int32(period), relative, Int32(relative.count), stretches, Int32(stretches.count),
                               mean / length, &found) == 1, found.blocks > 0 else { return nil }
        return Match(coherence: found.coherence, noise: mean / length, spread: (variance / found.blocks).squareRoot() / length,
                     blocks: found.blocks, offset: Int(found.offset), frequencyHz: found.frequency * symbolRate, stretch: found.stretch)
    }
}

/// Recognizes MIL-STD-188-110A serial tone modems by the symbols every
/// transmission has in common: the preamble, and the known symbols that keep
/// the receiver's equalizer going between the data. Both are matched against
/// the signal; the data in between is neither demodulated nor decoded.
///
/// At 75 bit/s there are no known symbols between the data. Each stretch of
/// 32 is then one of four fixed patterns, and only whether it is one of the
/// four is tested.
public struct SerialToneRecognizer: SignalRecognizer {
    public let descriptor = DecoderDescriptor(
        id: "mil-188-110a", name: "MIL-STD-188-110A", modes: ["mil-188-110a"], minimumSampleRate: 2_400,
        summary: "MIL-STD-188-110A serial tone modem: 8-PSK, 2400 baud. Type only, no message."
    )
    public let nominalBandwidthHz = 2_400.0

    static let rate = 2 * SerialTone.symbolRate
    /// The preamble segments of a short transmission.
    static let neededSeconds = 0.6
    static let searchHz = 400.0
    /// Known symbols are looked for in the strongest stretch this long.
    static let dataSeconds = 4.0
    static let maximumSeconds = 60.0
    /// Longest preamble, and the shortest, seconds.
    static let preambleSeconds = [4.8, 0.6]
    /// When the known symbols do not fit well, clocks up to this far off are
    /// tried too, over a shorter stretch, in steps that keep the symbols in
    /// place to a fraction of one.
    static let clockSeconds = 1.5
    static let clockErrors = (-10 ... 10).map { Double($0) * 1e-4 }
    static let goodCoherence = 0.6
    /// A match counts when it is both a clear share of the energy and far
    /// above what noise gives.
    static let clearCoherence = 0.15
    static let clearSigma = 10.0
    /// Where the signal's edge falls in the known symbols, a few of them
    /// can fit by chance.
    static let clearBlocks = 8.0
    static let clearOverDecoys = 1.5
    /// Found every time from 0 dB on over two fading paths of equal strength,
    /// from -6 dB in steady noise.
    static let neededSNRDB = 3.0

    enum Part: CaseIterable {
        case preamble, fastData, slowData, slowest

        var pattern: KnownPattern {
            switch self {
            case .preamble:
                var symbols: [UInt8] = []
                for (_, symbol) in SerialTone.fixedPreamble { symbols += SerialTone.spread(symbol) }
                return KnownPattern(positions: SerialTone.fixedPreamble.map { 32 * $0.place }, blockLength: 32, symbols: symbols, period: 0)
            case .fastData:
                return Self.probes(unknown: 32, known: 16)
            case .slowData:
                return Self.probes(unknown: 20, known: 20)
            case .slowest:
                var symbols: [UInt8] = []
                for walsh in 0 ..< 4 {
                    for k in 0 ..< SerialTone.scramblerLength {
                        symbols.append((SerialTone.spreading[walsh][k % 4] + SerialTone.dataScrambler[k]) % 8)
                    }
                }
                return KnownPattern(positions: [0, 32, 64, 96, 128], blockLength: 32, symbols: symbols, alternatives: 4,
                                    period: SerialTone.scramblerLength)
            }
        }

        /// The known symbols are all 0, so on the air they are the
        /// randomizer itself.
        private static func probes(unknown: Int, known: Int) -> KnownPattern {
            let frame = unknown + known
            // The shortest stretch after which frame and randomizer both repeat.
            var period = frame
            while period % SerialTone.scramblerLength != 0 { period += frame }
            let positions = stride(from: unknown, to: period, by: frame).map { $0 }
            var symbols: [UInt8] = []
            for p in positions {
                for k in 0 ..< known { symbols.append(SerialTone.dataScrambler[(p + k) % SerialTone.scramblerLength]) }
            }
            return KnownPattern(positions: positions, blockLength: known, symbols: symbols, period: period)
        }

        var variant: String {
            switch self {
            case .preamble: return "start of a transmission"
            case .fastData: return "2400 or 4800 bit/s"
            case .slowData: return "150 to 1200 bit/s"
            case .slowest: return "75 bit/s"
            }
        }

        var finding: String {
            switch self {
            case .preamble: return "The preamble that starts every transmission"
            case .fastData: return "The known symbols of 2400 and 4800 bit/s (16 after every 32 of data)"
            case .slowData: return "The known symbols of 150 to 1200 bit/s (20 after every 20 of data)"
            case .slowest: return "The four spreading patterns of 75 bit/s (STANAG 4415 sends the same)"
            }
        }
    }

    public init() {}

    public func recognize(_ input: RecognitionInput, clearance: DecodeClearance) throws -> Recognition {
        let block = input.signal.block
        var result = Recognition(recognizerID: descriptor.id, verdict: .notFound, clearScore: Self.clearCoherence,
                                 neededSNRDB: Self.neededSNRDB, heardSeconds: block.duration, neededSeconds: Self.neededSeconds)
        guard let fc = block.centerFrequency else { return result }
        let kept = min(block.samples.count, 2 * Int(Self.maximumSeconds * block.sampleRate))
        let iq = Resampler.baseband(Array(block.samples[0 ..< kept]), sampleRate: block.sampleRate, shiftHz: input.centerHz - fc,
                                    outputRate: Self.rate)
        // The resampler passes about 0.82 of its output rate.
        let width = min(input.signal.upperHz - input.signal.lowerHz, 0.82 * Self.rate)
        result.snrDB = Self.snrDB(iq, sampleRate: Self.rate, seconds: Self.neededSeconds, bandwidthHz: width, noiseDensity: input.noiseDensity)

        var found: [Found] = []
        if let preamble = fit(.preamble, iq, from: 0) { found.append(preamble) }
        // The strongest stretch may hold nothing but a long preamble, so
        // look after that too.
        let n = iq.count / 2, length = Int(Self.dataSeconds * Self.rate)
        var stretches = [Self.strongestStretch(iq, length: length)]
        if let start = found.first?.match.offset {
            let after = Self.preambleSeconds.map { start + Int($0 * Self.rate) }.first { $0 + Int(Self.rate) <= n }
            if let after { stretches.append(after ..< min(after + length, n)) }
        }
        let speeds: [Part] = [.fastData, .slowData, .slowest]
        for stretch in stretches {
            for part in speeds { if let fit = fit(part, iq, in: stretch) { found.append(fit) } }
        }
        if !found.contains(where: { $0.part != .preamble && $0.match.coherence >= Self.goodCoherence }) {
            for stretch in stretches {
                let short = max(stretch.lowerBound, stretch.upperBound - Int(Self.clockSeconds * Self.rate)) ..< stretch.upperBound
                for part in speeds { if let fit = fit(part, iq, in: short, clockErrors: Self.clockErrors) { found.append(fit) } }
            }
        }
        result.score = found.map(\.match.coherence).max() ?? 0
        guard let clearest = found.max(by: { $0.match.sigma < $1.match.sigma }) else {
            result.verdict = miss(input, snrDB: result.snrDB, neededSNRDB: Self.neededSNRDB, neededSeconds: Self.neededSeconds)
            return result
        }
        result.verdict = .confirmed
        // The data part tells the speed; the preamble alone does not.
        // The known symbols of one speed are partly those of another, so the
        // speed is the one that fits best, not the one that is surest.
        let speed = found.filter { $0.part != .preamble }.max { $0.match.coherence - $0.match.noise < $1.match.coherence - $1.match.noise }
        result.variant = speed?.part.variant
        result.dialFrequencyHz = input.centerHz + clearest.match.frequencyHz - SerialTone.carrierHz
        let first = Double(clearest.start) / Self.rate
        let end = Double(clearest.end) / Self.rate
        result.time = first ... max(end, first)
        result.findings = [part(.preamble, in: found), speed].compactMap { $0 }.map { item in
            item.part.finding + String(format: ": %.0f%% of their energy fits, and noise would give %.0f%%.",
                                       100 * item.match.coherence, 100 * item.match.noise)
        }
        return result
    }

    /// One part found in the signal, and where, in samples at `rate`.
    struct Found {
        var part: Part
        var match: KnownPattern.Match
        var start: Int
        var end: Int
    }

    private func part(_ part: Part, in found: [Found]) -> Found? { found.first { $0.part == part } }

    private func fit(_ part: Part, _ iq: [Float], from start: Int) -> Found? { fit(part, iq, in: start ..< iq.count / 2) }

    /// Looks for one part in a stretch; nil unless it clearly is there.
    private func fit(_ part: Part, _ iq: [Float], in stretch: Range<Int>, clockErrors: [Double] = [0]) -> Found? {
        let samples = Array(iq[2 * stretch.lowerBound ..< 2 * stretch.upperBound])
        let pattern = part.pattern
        // A block stays in step within half a cycle over its length.
        let step = 0.5 * SerialTone.symbolRate / Double(pattern.blockLength)
        let count = Int((Self.searchHz / step).rounded(.up))
        let coarse = (-count ... count).map { Double($0) * step }
        guard var match = pattern.search(samples, symbolRate: SerialTone.symbolRate, frequencies: coarse, stretches: clockErrors),
              match.blocks >= Self.clearBlocks, match.coherence >= Self.clearCoherence, match.sigma >= Self.clearSigma else { return nil }
        // The real pattern must stand out from ones nobody sends.
        let excess = match.coherence - match.noise
        let decoys = pattern.decoys.compactMap {
            $0.search(samples, symbolRate: SerialTone.symbolRate, frequencies: coarse, stretches: clockErrors)
        }
        guard decoys.allSatisfy({ excess >= Self.clearOverDecoys * ($0.coherence - $0.noise) }) else { return nil }
        let fine = (-8 ... 8).map { match.frequencyHz + Double($0) * step / 8 }
        match = pattern.search(samples, symbolRate: SerialTone.symbolRate, frequencies: fine, stretches: [match.stretch]) ?? match
        let first = stretch.lowerBound + match.offset
        return Found(part: part, match: match, start: first,
                     end: part == .preamble ? first + 2 * SerialTone.segmentLength : stretch.upperBound)
    }

    /// The stretch of `length` samples with the most energy.
    static func strongestStretch(_ iq: [Float], length: Int) -> Range<Int> {
        let n = iq.count / 2
        guard n > length, length > 0 else { return 0 ..< n }
        func power(_ i: Int) -> Double { Double(iq[2 * i] * iq[2 * i] + iq[2 * i + 1] * iq[2 * i + 1]) }
        var sum = 0.0
        for i in 0 ..< length { sum += power(i) }
        var best = sum, start = 0
        for i in length ..< n {
            sum += power(i) - power(i - length)
            if sum > best { (best, start) = (sum, i - length + 1) }
        }
        return start ..< start + length
    }
}
