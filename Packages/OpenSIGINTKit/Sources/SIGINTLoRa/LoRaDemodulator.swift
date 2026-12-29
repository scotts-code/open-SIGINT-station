// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles

/// What the receiver is told, or has measured, about a LoRa channel.
public struct LoRaReceiverSettings: Sendable, Equatable {
    public var spreadingFactor: Int
    public var bandwidthHz: Double
    /// Channel center relative to the center of the IQ stream.
    public var channelOffsetHz: Double
    /// Accept only this sync word; nil accepts any.
    public var syncWord: UInt8?
    /// Implicit-header settings. Leave nil for the usual explicit header.
    public var implicitHeader: LoRaHeader?
    /// nil follows the radios' automatic rule (symbols of 16 ms or more).
    public var lowDataRateOptimize: Bool?

    public init(
        spreadingFactor: Int, bandwidthHz: Double, channelOffsetHz: Double = 0, syncWord: UInt8? = nil,
        implicitHeader: LoRaHeader? = nil, lowDataRateOptimize: Bool? = nil
    ) {
        self.spreadingFactor = spreadingFactor
        self.bandwidthHz = bandwidthHz
        self.channelOffsetHz = channelOffsetHz
        self.syncWord = syncWord
        self.implicitHeader = implicitHeader
        self.lowDataRateOptimize = lowDataRateOptimize
    }

    func phyConfig(syncWord found: UInt8) -> LoRaPHYConfig {
        LoRaPHYConfig(
            spreadingFactor: spreadingFactor, bandwidthHz: bandwidthHz,
            codingRate: implicitHeader?.codingRate ?? .cr45, hasCRC: implicitHeader?.hasCRC ?? true,
            explicitHeader: implicitHeader == nil, implicitPayloadLength: implicitHeader?.payloadLength,
            lowDataRateOptimize: lowDataRateOptimize, syncWord: found
        )
    }
}

/// One received LoRa packet: where and how it was found, its measured
/// externals, and the decoded frame when decoding worked.
public struct LoRaPacket: Sendable {
    /// Input sample index (in the buffer given to the demodulator, plus its
    /// `startIndex`) where the sync word begins.
    public var syncSample: Double
    /// Estimated start of the preamble, from the upchirps seen.
    public var preambleStartSample: Double
    /// Input sample index just after the last payload symbol.
    public var endSample: Double
    /// Preamble upchirps counted (the first may be missed at low SNR).
    public var preambleSymbolsSeen: Int
    public var syncWord: UInt8
    /// Measured center of the packet relative to the IQ center, in hertz:
    /// the channel offset plus the transmitter's frequency error.
    public var centerOffsetHz: Double
    /// Frequency error against the expected channel center, in hertz.
    public var frequencyErrorHz: Double
    /// Statistical uncertainty of the frequency measurement. Add the
    /// receiver's own tuning uncertainty (`AccuracyModel`) for an absolute
    /// frequency.
    public var frequencyUncertainty: Uncertainty
    /// Signal power at the decimator output, in dBFS.
    public var signalPowerDBFS: Double
    /// In-band (chirp bandwidth) signal-to-noise ratio, in dB.
    public var snrDB: Double
    public var spreadingFactor: Int
    public var bandwidthHz: Double
    /// Chirp values after the sync word and downchirps.
    public var symbols: [Int]
    public var frame: LoRaFrame?
    public var failure: LoRaDecodeError?
}

/// Finds and decodes LoRa packets of one spreading factor and bandwidth in
/// a buffer of complex baseband samples.
///
/// Method (Docs/lora-and-meshtastic.md walks through it):
///
/// 1. Channelize to one sample per chip (`LoRaChannelizer`).
/// 2. Dechirp consecutive windows of N = 2^SF chips. Preamble upchirps give
///    the same peak bin, window after window, whatever the window alignment.
///    Four or more in a row, each above the noise threshold, is a preamble.
/// 3. An upchirp window offset by tau chips into a symbol, with a frequency
///    error of c bins, peaks at bin tau + c. A downchirp window peaks at
///    -tau + c. The downchirps after the sync word therefore give the
///    frequency error and the timing separately: c = (up + down) / 2 and
///    tau = (up - down) / 2, each refined between bins.
/// 4. Re-channelize from the exact input sample where the sync word starts,
///    with the frequency error removed, and read each symbol as the peak bin
///    of its dechirped window. `LoRaFrameCodec` turns those into bytes.
public final class LoRaDemodulator {
    public let settings: LoRaReceiverSettings
    public let sampleRate: Double
    private let channelizer: LoRaChannelizer
    private let dechirper: LoRaDechirper
    private let n: Int
    /// Peak fraction a window must reach to count as a chirp.
    let detectionThreshold: Double
    /// Consecutive matching windows that make a preamble.
    let minimumRun = 4

    public enum SetupError: Error, Equatable {
        case unsupportedSpreadingFactor(Int)
        /// The input rate must be a whole multiple of the chirp bandwidth.
        case sampleRateNotMultipleOfBandwidth(sampleRate: Double, bandwidthHz: Double)
        case channelOutsideInput
    }

    public init(settings: LoRaReceiverSettings, sampleRate: Double) throws {
        guard LoRaPHYConfig.supportedSpreadingFactors.contains(settings.spreadingFactor),
              let dechirper = LoRaDechirper(spreadingFactor: settings.spreadingFactor) else {
            throw SetupError.unsupportedSpreadingFactor(settings.spreadingFactor)
        }
        guard let channelizer = LoRaChannelizer(sampleRate: sampleRate, bandwidthHz: settings.bandwidthHz) else {
            throw SetupError.sampleRateNotMultipleOfBandwidth(sampleRate: sampleRate, bandwidthHz: settings.bandwidthHz)
        }
        guard abs(settings.channelOffsetHz) + settings.bandwidthHz / 2 <= sampleRate / 2 + 1e-9 else {
            throw SetupError.channelOutsideInput
        }
        self.settings = settings
        self.sampleRate = sampleRate
        self.channelizer = channelizer
        self.dechirper = dechirper
        n = 1 << settings.spreadingFactor
        // Noise alone peaks near (ln N + 0.58) / N; three times that is
        // crossed by chance about N e^-(3 ln N + 1.7) of the time, under
        // 1e-5 per window for SF 7 and far less above.
        detectionThreshold = 3 * (log(Double(n)) + 0.58) / Double(n)
    }

    /// Finds and decodes every complete packet in `samples` (interleaved
    /// complex). `startIndex` is added to the reported sample positions.
    public func demodulate(_ samples: [Float], startIndex: Int = 0) -> [LoRaPacket] {
        let d = channelizer.factor
        let y = channelizer.channelize(samples, start: 0, count: Int.max, offsetHz: settings.channelOffsetHz)
        let windows = y.count / 2 / n
        let peaks: [DechirpPeak?] = (0..<windows).map { dechirper.peak(y, start: $0 * n) }
        var packets: [LoRaPacket] = []
        var w = 0
        while w < windows {
            guard let run = nextRun(peaks, from: w) else { break }
            if let packet = acquire(run: run, y: y, input: samples), packet.syncSample + 1 < Double(samples.count / 2) {
                var shifted = packet
                shifted.syncSample += Double(startIndex)
                shifted.preambleStartSample += Double(startIndex)
                shifted.endSample += Double(startIndex)
                packets.append(shifted)
                // Resume after this packet.
                w = max(run.upperBound, Int((packet.endSample / Double(d)) / Double(n)) + 1)
            } else {
                w = run.upperBound
            }
        }
        return packets
    }

    // MARK: - Preamble search

    /// The next run of at least `minimumRun` windows whose peaks clear the
    /// threshold and agree to within one bin.
    func nextRun(_ peaks: [DechirpPeak?], from start: Int) -> Range<Int>? {
        var runStart = start
        var k = start
        while k < peaks.count {
            guard let p = peaks[k], p.fraction >= detectionThreshold else {
                if k - runStart >= minimumRun { return runStart..<k }
                k += 1
                runStart = k
                continue
            }
            if k > runStart, let q = peaks[k - 1], circularDistance(p.bin, q.bin) > 1 {
                if k - runStart >= minimumRun { return runStart..<k }
                runStart = k
            }
            k += 1
        }
        return k - runStart >= minimumRun ? runStart..<k : nil
    }

    func circularDistance(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b) % n
        return min(d, n - d)
    }

    /// Mean of fractional bins near `reference`, unwrapped around it.
    func circularMean(_ bins: [Double], reference: Double) -> Double {
        let nn = Double(n)
        let deltas = bins.map { b -> Double in
            var d = (b - reference).truncatingRemainder(dividingBy: nn)
            if d > nn / 2 { d -= nn }
            if d < -nn / 2 { d += nn }
            return d
        }
        var mean = reference + deltas.reduce(0, +) / Double(max(1, deltas.count))
        mean = mean.truncatingRemainder(dividingBy: nn)
        return mean < 0 ? mean + nn : mean
    }

    /// Wraps x into [-N/2, N/2).
    func centered(_ x: Double) -> Double {
        let nn = Double(n)
        var v = x.truncatingRemainder(dividingBy: nn)
        if v >= nn / 2 { v -= nn }
        if v < -nn / 2 { v += nn }
        return v
    }

    // MARK: - Synchronization and decoding

    /// Synchronizes on a preamble run and decodes the packet that follows.
    func acquire(run: Range<Int>, y: [Float], input: [Float]) -> LoRaPacket? {
        let nn = Double(n)
        let d = Double(channelizer.factor)
        let runPeaks = run.compactMap { dechirper.peak(y, start: $0 * n) }
        guard let first = runPeaks.first else { return nil }
        let upBin = circularMean(runPeaks.map(\.refinedBin), reference: first.refinedBin)

        // The cleanest downchirp window among the few after the run.
        var best: (window: Int, peak: DechirpPeak)?
        for k in run.upperBound..<(run.upperBound + 5) {
            guard let p = dechirper.peak(y, start: k * n, down: true) else { break }
            if p.fraction >= detectionThreshold, p.fraction > (best?.peak.fraction ?? 0) * 1.2 {
                best = (k, p)
            }
        }
        guard let down = best else { return nil }

        // Frequency error c and timing tau, both in bins (chips).
        var cfo = centered((upBin + down.peak.refinedBin) / 2)
        if abs(cfo) > nn / 4 { cfo = centered(cfo + nn / 2) }
        var tau = (upBin - cfo).truncatingRemainder(dividingBy: nn)
        if tau < 0 { tau += nn }

        // The window that peaked starts tau chips into a downchirp, or (when
        // tau is near N) into the sync symbol before it. Try both and keep
        // the alignment with two clean downchirps.
        let windowStart = Double(down.window * n)
        var downStart = windowStart - tau
        let coarseOffset = settings.channelOffsetHz + cfo * settings.bandwidthHz / nn
        var bestScore = -1.0
        for candidate in [downStart, downStart + nn, downStart - nn] {
            let syncInput = Int(((candidate - 2 * nn) * d).rounded())
            guard syncInput >= 0 else { continue }
            let z = channelizer.channelize(input, start: syncInput, count: 4 * n, offsetHz: coarseOffset)
            guard let d1 = dechirper.peak(z, start: 2 * n, down: true), let d2 = dechirper.peak(z, start: 3 * n, down: true) else { continue }
            let score = d1.fraction + d2.fraction
            if score > bestScore {
                bestScore = score
                downStart = candidate
            }
        }
        guard bestScore > 0 else { return nil }

        // Refine on the aligned sync symbols and downchirps, where window
        // edges no longer straddle symbols: whatever fraction of a bin is
        // left is frequency error (same sign in both) plus timing error
        // (opposite signs).
        for _ in 0..<2 {
            let start = Int(((downStart - 2 * nn) * d).rounded())
            guard start >= 0 else { break }
            let aligned = channelizer.channelize(input, start: start, count: 4 * n, offsetHz: settings.channelOffsetHz + cfo * settings.bandwidthHz / nn)
            guard let s1 = dechirper.peak(aligned, start: 0), let s2 = dechirper.peak(aligned, start: n),
                  let d1 = dechirper.peak(aligned, start: 2 * n, down: true), let d2 = dechirper.peak(aligned, start: 3 * n, down: true) else { break }
            let up = (centered(s1.refinedBin - Double(s1.bin)) + centered(s2.refinedBin - Double(s2.bin))) / 2
            let dn = (centered(d1.refinedBin) + centered(d2.refinedBin)) / 2
            cfo += (up + dn) / 2
            downStart -= (up - dn) / 2
        }
        let cfoHz = cfo * settings.bandwidthHz / nn
        let offset = settings.channelOffsetHz + cfoHz

        // Re-channelize from the sync word with the frequency error removed.
        let syncInput = Int(((downStart - 2 * nn) * d).rounded())
        let headerSymbols = 8
        var z = channelizer.channelize(input, start: syncInput, count: Int(4.25 * nn) + headerSymbols * n, offsetHz: offset)
        guard let s1 = dechirper.peak(z, start: 0), let s2 = dechirper.peak(z, start: n) else { return nil }
        let hi = UInt8(((Double(s1.bin) / 8).rounded()).truncatingRemainder(dividingBy: 16))
        let lo = UInt8(((Double(s2.bin) / 8).rounded()).truncatingRemainder(dividingBy: 16))
        let syncWord = hi << 4 | lo
        if let wanted = settings.syncWord, wanted != syncWord { return nil }

        // Signal and noise from the aligned sync and header windows, where
        // each symbol is a tone centered on its bin. With window energy
        // E = sum |X|^2 and peak P, noise per bin is (E - P) / (N - 1), the
        // signal's share of the peak is P minus one bin of noise, and the
        // window gain is N^2 for a tone and N for noise.
        var levelPeaks = [s1, s2]
        for k in 0..<headerSymbols {
            if let p = dechirper.peak(z, start: Int(4.25 * nn) + k * n) { levelPeaks.append(p) }
        }
        var signal = 0.0, noise = 0.0
        for p in levelPeaks {
            let noiseBin = max(0, (p.totalPower - p.peakPower) / (nn - 1))
            signal += max(0, p.peakPower - noiseBin) / (nn * nn)
            noise += noiseBin / nn
        }
        signal /= Double(levelPeaks.count)
        noise /= Double(levelPeaks.count)
        let snrLinear = noise > 0 ? signal / noise : 1e12
        let snrDB = 10 * log10(max(snrLinear, 1e-12))

        // Frequency uncertainty: the Cramer-Rao bound for one tone over N
        // samples, sqrt(6 / (SNR N (N^2 - 1))) cycles per sample, in bins
        // and averaged over the windows; the downchirp estimate adds one
        // window's worth. c = (up + down) / 2.
        let perWindowBins = nn * (6 / (max(snrLinear, 1e-6) * nn * (nn * nn - 1))).squareRoot() / (2 * .pi)
        let upSigma = perWindowBins / Double(runPeaks.count).squareRoot()
        let cfoSigmaBins = (upSigma * upSigma + perWindowBins * perWindowBins).squareRoot() / 2
        let hzPerBin = settings.bandwidthHz / nn
        let uncertainty = Uncertainty(unit: .hertz, contributions: [
            .init(name: "chirp frequency estimate in noise (Cramer-Rao bound)", standard: cfoSigmaBins * hzPerBin),
        ])

        var packet = LoRaPacket(
            syncSample: Double(syncInput),
            // The first preamble upchirp is usually only partly inside the run.
            preambleStartSample: max(0, Double(syncInput) - Double(run.count + 1) * nn * d),
            endSample: Double(syncInput) + 4.25 * nn * d,
            preambleSymbolsSeen: run.count,
            syncWord: syncWord,
            centerOffsetHz: offset,
            frequencyErrorHz: cfoHz,
            frequencyUncertainty: uncertainty,
            signalPowerDBFS: 10 * log10(max(signal, 1e-30)),
            snrDB: snrDB,
            spreadingFactor: settings.spreadingFactor,
            bandwidthHz: settings.bandwidthHz,
            symbols: [],
            frame: nil,
            failure: nil
        )

        let payloadStart = Int(4.25 * nn)
        func readSymbols(_ count: Int) -> [Int]? {
            var values: [Int] = []
            for k in 0..<count {
                guard let p = dechirper.peak(z, start: payloadStart + k * n) else { return nil }
                values.append(p.bin)
            }
            return values
        }

        let config = settings.phyConfig(syncWord: syncWord)
        guard let headerValues = readSymbols(headerSymbols) else {
            packet.failure = .notEnoughSymbols(needed: headerSymbols, available: 0)
            return packet
        }
        do {
            let (_, total) = try LoRaFrameCodec.decodeHeader(symbols: headerValues, config: config)
            z = channelizer.channelize(input, start: syncInput, count: payloadStart + total * n, offsetHz: offset)
            guard let values = readSymbols(total) else {
                packet.symbols = headerValues
                packet.failure = .notEnoughSymbols(needed: total, available: z.count / 2 / n - 4)
                return packet
            }
            packet.symbols = values
            packet.endSample = Double(syncInput) + (4.25 + Double(total)) * nn * d
            packet.frame = try LoRaFrameCodec.decode(symbols: values, config: config)
        } catch let error as LoRaDecodeError {
            if packet.symbols.isEmpty { packet.symbols = headerValues }
            packet.endSample = Double(syncInput) + (4.25 + 8) * nn * d
            packet.failure = error
        } catch {
            packet.failure = .invalidHeader("\(error)")
        }
        return packet
    }
}
