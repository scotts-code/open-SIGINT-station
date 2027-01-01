// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Slow-scan television: still pictures sent as tones, on sideband or as
/// audio on an FM channel.
///
/// One-off, it reads every picture in the band. Live (with
/// `DecoderInput.memory`), it takes only the samples it has not had yet and
/// returns each picture that changed, as far as it has come. A gap in the
/// samples, or another band or sample rate, ends what was being received (it
/// is returned once more, finished) and starts again.
public struct SSTVDecoder: SignalDecoder {
    public static let id = "sstv"
    /// Id of the decoder that gives pictures while they are received.
    public static let liveID = "sstv-live"

    public let descriptor: DecoderDescriptor
    let live: Bool

    public init(live: Bool = false) {
        self.live = live
        descriptor = DecoderDescriptor(
            id: live ? Self.liveID : Self.id, name: "SSTV", modes: ["sstv", "amateur"], minimumSampleRate: 3_000,
            summary: "SSTV pictures (Martin, Scottie, Robot, PD, Wraase and Pasokon), on sideband or FM",
            allowedBands: AmateurBands.unitedStates, allowedBandsName: "the amateur bands"
        )
    }

    /// Whether a live job is in the middle of a picture.
    public static func isReceiving(_ memory: DecoderMemory) -> Bool { (memory.state as? SSTVSession)?.isReceiving ?? false }

    /// Bands at least this wide may hold an FM signal, and up to the second a sideband one.
    static let leastFM = 7_000.0, mostSideband = 12_000.0

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        let start = input.startTime ?? 0
        guard live, let memory = input.memory else {
            let session = SSTVSession(input, center: fc, start: start)
            return session.add(input.block.samples, isLast: true).map { $0.message(id: descriptor.id, start: start) }
                .sorted { $0.timeOffset < $1.timeOffset }
        }
        var out: [DecodedMessage] = []
        let rate = input.block.sampleRate
        if let session = memory.state as? SSTVSession {
            let skip = Int(((session.end - start) * rate).rounded())
            if session.fits(input), skip >= -Int(0.002 * rate) - 1, skip <= input.block.count + Int(0.002 * rate) + 1 {
                let from = min(max(0, skip), input.block.count)
                return session.add(Array(input.block.samples[(2 * from)...]), isLast: memory.isLast).map { $0.message(id: descriptor.id, start: start) }
            }
            out = session.add([], isLast: true).map { $0.message(id: descriptor.id, start: start) }
        }
        let session = SSTVSession(input, center: fc, start: start)
        memory.state = session
        return out + session.add(input.block.samples, isLast: memory.isLast).map { $0.message(id: descriptor.id, start: start) }
    }
}

/// One band followed over time: its front ends, and the pictures in it.
final class SSTVSession {
    private struct Path {
        let front: SSTVFrontEnd
        let receiver: SSTVReceiver
        let fm: Bool
    }

    struct Found {
        var update: SSTVReceiver.Update
        var fm: Bool
        /// Seconds since 1970, or from the start.
        var time: Double
        var frequencyHz: Double

        func message(id: String, start: Double) -> DecodedMessage {
            let picture = update.picture, mode = update.mode
            var fields = ["mode": mode.name, "lines": String(update.heardLines), "picture": String(format: "%.0f", time * 10)]
            if update.late { fields["late"] = "true" }
            if fm { fields["fm"] = "true" } else { fields["sideband"] = update.sense > 0 ? "upper" : "lower" }
            fields["clockErrorPPM"] = String(format: "%.0f", update.clockError * 1e6)
            var text = "SSTV picture, \(mode.name), \(mode.width) x \(mode.height)"
            if picture.rows < picture.height {
                text = picture.isFinished ? "Part of an " + text + ", \(picture.rows) rows" : text + ", \(picture.rows) rows so far"
            }
            if update.late { text += " (joined after the start)" }
            return DecodedMessage(decoderID: id, timeOffset: time - start, frequencyHz: frequencyHz, snrDB: update.snrDB, text: text,
                                  fields: fields, picture: picture)
        }
    }

    private let rate: Double, lower: Double, upper: Double, center: Double, origin: Double
    private var count = 0
    private var paths: [Path] = []
    /// The pictures' identities stay, though their start is found better and better.
    private var times: [String: Double] = [:]

    var isReceiving: Bool { paths.contains { $0.receiver.isReceiving } }

    /// Time just after the last sample.
    var end: Double { origin + Double(count) / rate }

    init(_ input: DecoderInput, center: Double, start: Double) {
        rate = input.block.sampleRate
        (lower, upper, self.center, origin) = (input.lowerHz, input.upperHz, center, start)
        let width = min(upper - lower, rate), middle = (upper + lower) / 2 - center
        if width >= SSTVDecoder.leastFM {
            paths.append(Path(front: SSTVFrontEnd(sampleRate: rate, centerHz: middle, width: width, fm: true),
                              receiver: SSTVReceiver(width: width, fm: true), fm: true))
        }
        if width <= SSTVDecoder.mostSideband {
            paths.append(Path(front: SSTVFrontEnd(sampleRate: rate, centerHz: middle, width: width, fm: false),
                              receiver: SSTVReceiver(width: width, fm: false), fm: false))
        }
    }

    func fits(_ input: DecoderInput) -> Bool {
        input.block.sampleRate == rate && input.lowerHz == lower && input.upperHz == upper && input.block.centerFrequency == center
    }

    func add(_ samples: [Float], isLast: Bool) -> [Found] {
        count += samples.count / 2
        var out: [Found] = []
        for path in paths {
            // Enough silence behind the end to empty the filters.
            let tail = isLast ? [Float](repeating: 0, count: 2 * Int(0.05 * rate)) : []
            for update in path.receiver.add(path.front.add(samples + tail), isLast: isLast) {
                let key = "\(path.fm)-\(update.number)", time = times[key] ?? origin + update.start / SSTVFrontEnd.rate
                times[key] = update.picture.isFinished ? nil : time
                let middle = (lower + upper) / 2
                out.append(Found(update: update, fm: path.fm, time: time,
                                 frequencyHz: path.fm ? middle : middle + update.leaderHz - update.sense * SSTVTone.leader))
            }
        }
        return out
    }
}
