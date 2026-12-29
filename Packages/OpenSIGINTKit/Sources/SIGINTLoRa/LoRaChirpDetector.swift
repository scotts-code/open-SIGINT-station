// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles

/// LoRa chirps found in a channel, with the spreading factor and bandwidth
/// measured from the signal rather than assumed: the externals.
public struct LoRaChirpDetection: Sendable {
    public var spreadingFactor: Int
    public var bandwidthHz: Double
    /// 2^SF / BW.
    public var symbolDuration: Double
    /// BW / symbol duration, in Hz per second.
    public var chirpRateHzPerSecond: Double
    /// Mean share of each dechirped preamble window's power in its peak and
    /// the two bins beside it, 0 to 1: how well this SF and bandwidth
    /// explain the signal.
    public var score: Double
    /// Preamble windows that matched.
    public var preambleWindows: Int
    /// The first packet found with these settings, synchronized and decoded
    /// if possible.
    public var packet: LoRaPacket?
}

/// Measures a LoRa signal's spreading factor and bandwidth.
///
/// Each candidate (SF, BW) is tried by dechirping with that chirp. Only the
/// right pair turns the preamble into a single clean tone per window; a
/// wrong SF leaves a residual chirp smeared over many bins, and a wrong
/// bandwidth with the same chirp rate (for example 250 kHz SF9 against
/// 125 kHz SF7) wraps at the wrong place and splits the tone. The pair with
/// the most concentrated peaks wins.
public enum LoRaChirpDetector {
    /// Bandwidths used by LoRa radios, in hertz.
    public static let standardBandwidths: [Double] = [62_500, 125_000, 250_000, 500_000]

    /// Every (SF, BW) pair that finds a preamble, best first. Bandwidths the
    /// input rate is not a whole multiple of, or that do not fit around
    /// `channelOffsetHz`, are skipped.
    public static func detect(
        _ samples: [Float], sampleRate: Double, channelOffsetHz: Double = 0,
        bandwidths: [Double] = standardBandwidths, spreadingFactors: ClosedRange<Int> = 7...12
    ) -> [LoRaChirpDetection] {
        var found: [LoRaChirpDetection] = []
        for bandwidth in bandwidths {
            guard let channelizer = LoRaChannelizer(sampleRate: sampleRate, bandwidthHz: bandwidth),
                  abs(channelOffsetHz) + bandwidth / 2 <= sampleRate / 2 + 1e-9 else { continue }
            let y = channelizer.channelize(samples, start: 0, count: Int.max, offsetHz: channelOffsetHz)
            for sf in spreadingFactors {
                let settings = LoRaReceiverSettings(spreadingFactor: sf, bandwidthHz: bandwidth, channelOffsetHz: channelOffsetHz)
                guard let demod = try? LoRaDemodulator(settings: settings, sampleRate: sampleRate),
                      let dechirper = LoRaDechirper(spreadingFactor: sf) else { continue }
                let n = 1 << sf
                let windows = y.count / 2 / n
                let peaks = (0..<windows).map { dechirper.peak(y, start: $0 * n) }
                guard let run = demod.nextRun(peaks, from: 0) else { continue }
                let score = run.map { peaks[$0]?.concentration ?? 0 }.reduce(0, +) / Double(run.count)
                let ts = Double(n) / bandwidth
                found.append(LoRaChirpDetection(
                    spreadingFactor: sf, bandwidthHz: bandwidth, symbolDuration: ts,
                    chirpRateHzPerSecond: bandwidth / ts, score: score, preambleWindows: run.count, packet: nil
                ))
            }
        }
        found.sort { $0.score > $1.score }
        if var best = found.first,
           let demod = try? LoRaDemodulator(settings: .init(spreadingFactor: best.spreadingFactor, bandwidthHz: best.bandwidthHz, channelOffsetHz: channelOffsetHz), sampleRate: sampleRate) {
            best.packet = demod.demodulate(samples).first
            found[0] = best
        }
        return found
    }
}
