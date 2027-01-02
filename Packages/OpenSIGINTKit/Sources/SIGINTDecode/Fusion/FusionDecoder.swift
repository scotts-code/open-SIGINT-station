// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// System Fusion digital voice: who is calling whom and through which
/// repeaters. The voice is not decoded.
///
/// The band is one channel. A band wider than 15 kHz (a box drawn by hand)
/// is narrowed to its strongest 6 kHz first.
public struct FusionDecoder: SignalDecoder {
    public static let id = "fusion"

    public let descriptor: DecoderDescriptor

    /// - Parameter marsAndCAP: also decode in the MARS and CAP bands, not only the amateur bands.
    public init(marsAndCAP: Bool = false) {
        descriptor = DecoderDescriptor(
            id: Self.id, name: "System Fusion", modes: ["fusion"], minimumSampleRate: 12_000,
            summary: "System Fusion (C4FM) call signs and repeaters; the voice is not decoded",
            allowedBands: AmateurBands.unitedStates + (marsAndCAP ? MARSAndCAPBands.unitedStates : []),
            allowedBandsName: marsAndCAP ? "the amateur, MARS and CAP bands" : "the amateur bands"
        )
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let (iq, center) = DStarDecoder.channel(input) else { return [] }
        func message(_ transmission: FusionTransmission, from sample: Int, _ fields: [String: String]) -> DecodedMessage {
            DecodedMessage(decoderID: Self.id, timeOffset: Double(sample) / DStarDecoder.rate, frequencyHz: center + transmission.offsetHz,
                           snrDB: DStarDecoder.snrDB(iq, from: sample, offsetHz: transmission.offsetHz), text: Self.text(fields), fields: fields)
        }
        let transmissions = FusionTransmission.list(FusionReceiver.frames(iq))
        guard input.memory != nil, let startTime = input.startTime else { return transmissions.map { message($0, from: $0.first, $0.fields) } }
        // Live, one message a frame, with what is known by then, as for P25.
        return transmissions.flatMap { transmission in
            transmission.frames.indices.compactMap { i -> DecodedMessage? in
                let frame = transmission.frames[i], start = Double(frame.sample) / DStarDecoder.rate
                guard start >= input.alreadyRead else { return nil }
                var fields = FusionTransmission(frames: Array(transmission.frames[...i])).fields
                fields["until"] = String(startTime + start + 0.1)
                fields["seconds"] = "0.10"
                if i == 0, frame.info.part == .header { fields["start"] = "true" }
                return message(transmission, from: frame.sample, fields)
            }
        }
    }

    /// The line for a message's fields.
    public static func text(_ fields: [String: String]) -> String { FusionTransmission.text(fields) }
}

/// One frame whose information channel was read.
struct FusionFrame {
    var sample: Int
    var offsetHz: Double
    var info: FusionCodec.FrameInfo
    /// The names in it, by place: 0 called, 1 caller, 2 downlink, 3 uplink.
    var names: [Int: String] = [:]
}

enum FusionReceiver {
    /// Root raised cosine with roll-off 0.2, four symbols each way.
    static let pulse: [Float] = {
        let taps = FourLevelModulator.pulse(edge: 0.6) { FourLevelModulator.raisedCosine($0).squareRoot() }
        let all = (-40 ... 40).map { taps[abs($0) * 10] }
        let sum = all.reduce(0, +)
        return all.map { Float($0 / sum) }
    }()

    static func frames(_ iq: [Float]) -> [FusionFrame] {
        var receiver = FourLevelReceiver(iq: iq, pulse: pulse, cutoffHz: 5_500)
        var out: [FusionFrame] = []
        // 900 Hz a step, or 450 Hz in the narrow setting.
        for sync in receiver.find(FusionCodec.sync, threshold: 0.7, steps: 300 ... 1_200) {
            let soft = FourLevelReceiver.softBits(receiver.levels(at: sync, count: FusionCodec.frameSymbols))
            let payload = 2 * FusionCodec.payloadStart
            guard soft.count >= payload, let info = FusionCodec.FrameInfo(soft: Array(soft[40 ..< payload])) else { continue }
            var frame = FusionFrame(sample: sync.sample, offsetHz: sync.offsetHz, info: info)
            func read(_ channel: Int) -> [UInt8]? {
                let parts = FusionCodec.parts(info, channel: channel)
                guard payload + parts[4].upperBound <= soft.count else { return nil }
                return FusionCodec.readBlock(parts.flatMap { soft[(payload + $0.lowerBound) ..< (payload + $0.upperBound)] })
            }
            func take(_ bytes: [UInt8]?, from place: Int) {
                guard let bytes else { return }
                for i in 0 ..< bytes.count / 10 { frame.names[place + i] = FusionCodec.name(bytes[10 * i ..< 10 * i + 10]) }
            }
            switch (info.part, info.mode) {
            case (.header, _), (.terminator, _):
                take(read(0), from: 0)
                take(read(1), from: 2)
            case (.communication, .voiceAndData2) where info.number < 4: take(read(0), from: Int(info.number))
            case (.communication, .voiceAndData1) where info.number < 2: take(read(0), from: 2 * Int(info.number))
            default: break
            }
            out.append(frame)
        }
        return out
    }
}

/// The frames of one transmission.
struct FusionTransmission {
    var frames: [FusionFrame]

    var first: Int { frames[0].sample }
    var offsetHz: Double { frames.map(\.offsetHz).reduce(0, +) / Double(frames.count) }

    static func list(_ frames: [FusionFrame]) -> [FusionTransmission] {
        var out: [FusionTransmission] = []
        let frame = FusionCodec.frameSymbols * FMSync.samplesPerSymbol
        for new in frames where new.info.part != .test {
            // Three lost frames (0.3 s) do not end a transmission.
            if new.info.part != .header || out.last?.frames.last?.info.part == .header, let last = out.last?.frames.last, last.info.part != .terminator,
               new.sample - last.sample < 4 * frame + 100 {
                out[out.count - 1].frames.append(new)
            } else {
                out.append(FusionTransmission(frames: [new]))
            }
        }
        return out
    }

    private func name(_ place: Int) -> String? { frames.lazy.compactMap { $0.names[place] }.first }

    var fields: [String: String] {
        let frame = FusionCodec.frameSymbols * FMSync.samplesPerSymbol
        var fields = ["kind": "call", "seconds": String(format: "%.2f", Double(frames[frames.count - 1].sample + frame - first) / DStarDecoder.rate)]
        fields["caller"] = name(1)
        fields["downlink"] = name(2)
        fields["uplink"] = name(3)
        // By radio ID, the ten characters are the ID called (stars for
        // everyone) and the caller's own, five each.
        let call = frames[0].info.call
        if let called = name(0) {
            if call == 1 {
                let all = Array(called.padding(toLength: 10, withPad: " ", startingAt: 0))
                fields["called"] = String(all[0 ..< 5]).trimmingCharacters(in: .whitespaces)
                let own = String(all[5...]).trimmingCharacters(in: .whitespaces)
                if !own.isEmpty { fields["radioID"] = own }
            } else if call == 3 {
                fields["called"] = called
            }
        }
        if call == 0 || fields["called"]?.allSatisfy({ $0 == "*" }) == true { fields["called"] = "everyone" }
        return fields
    }

    /// The line for a message's fields.
    static func text(_ fields: [String: String]) -> String {
        var text = fields["caller"] ?? "Call sign not read"
        if let called = fields["called"] { text += " to \(called)" }
        switch (fields["uplink"], fields["downlink"]) {
        case let (up?, down?) where up != down: text += ", via \(up) and \(down)"
        case let (up?, _): text += ", via \(up)"
        case let (_, down?): text += ", via \(down)"
        default: break
        }
        return text
    }
}
