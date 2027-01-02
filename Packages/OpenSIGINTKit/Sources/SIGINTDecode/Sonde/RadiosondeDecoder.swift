// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Weather balloons' radiosondes between 400 and 406 MHz, all sent in the
/// clear: Vaisala RS41 and GRAW DFM. One message per frame;
/// `SondeTracker` puts the frames of each sonde together.
public struct RadiosondeDecoder: SignalDecoder {
    public static let id = "radiosonde"
    /// The meteorological aids band.
    public static let band = 400e6 ... 406e6
    /// Longest frame, seconds, and a margin for the filters.
    public static let longestSeconds = 0.9

    public let descriptor = DecoderDescriptor(
        id: Self.id, name: "Weather balloon", modes: ["radiosonde"], minimumSampleRate: 20_000,
        summary: "Weather balloons (radiosondes): position, height, temperature and humidity, from Vaisala RS41 and GRAW DFM on 400-406 MHz",
        allowedBands: [Self.band], allowedBandsName: "400-406 MHz"
    )

    public init() {}

    /// What a live job remembers.
    private final class Known {
        /// Where sondes were read, so that stronger signals do not crowd them out, and when last.
        var sondes: [(hertz: Double, time: Double)] = []
        /// Where nothing was read, and when that was last tried.
        var others: [(hertz: Double, time: Double)] = []
        static let life = 60.0
        /// New signals looked at each time: a second of signal must take much less than a second.
        static let mostNew = 3

        /// Sondes, and the new signals whose turn it is.
        func choose(_ all: [SondeReceiver.Candidate], center: Double, at time: Double) -> [SondeReceiver.Candidate] {
            func isSonde(_ c: SondeReceiver.Candidate) -> Bool { sondes.contains { abs($0.hertz - center - c.offsetHz) < 5_000 } }
            func lastTried(_ c: SondeReceiver.Candidate) -> Double {
                others.filter { abs($0.hertz - center - c.offsetHz) < 2_000 }.map(\.time).max() ?? -Double.infinity
            }
            // The strongest first among those not tried for as long.
            let new = all.filter { !isSonde($0) }.enumerated()
                .sorted { (lastTried($0.element), $0.offset) < (lastTried($1.element), $1.offset) }
                .prefix(Self.mostNew).map(\.element)
            others += new.map { ($0.offsetHz + center, time) }
            return all.filter(isSonde) + new
        }
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let center = input.block.centerFrequency else { return [] }
        let start = input.startTime ?? 0
        let known = input.memory?.state as? Known ?? Known()
        input.memory?.state = known
        known.sondes.removeAll { abs(start - $0.time) > Known.life }
        known.others.removeAll { abs(start - $0.time) > Known.life }
        var signals = SondeReceiver.candidates(input.block, from: input.lowerHz - center, to: input.upperHz - center,
                                               known: known.sondes.map { $0.hertz - center })
        if input.memory != nil { signals = known.choose(signals, center: center, at: start) }
        let found = SondeReceiver.read(input.block, signals)
        return found.map { reading in
            known.sondes.removeAll { abs($0.hertz - reading.frequencyHz) < 5_000 }
            known.sondes.append((reading.frequencyHz, start + reading.time))
            var fields: [String: String]
            var text: String
            switch reading.frame {
            case let .rs41(frame):
                fields = ["type": "RS41", "raw": frame.data.hexText]
                text = "RS41 " + (frame.status.map { "\($0.serial), frame \($0.number)" } ?? "frame")
            case let .dfm(frame):
                fields = ["type": "DFM", "raw": frame.text]
                text = "DFM frame"
            }
            return DecodedMessage(decoderID: Self.id, timeOffset: reading.time, frequencyHz: reading.frequencyHz, snrDB: reading.snrDB,
                                  text: text, fields: fields)
        }
    }
}
