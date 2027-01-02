// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// P25 Phase 1: who talks to which talkgroup, on which network, and whether
/// the voice is encrypted. Neither the voice nor packet data is decoded, and
/// nothing is decrypted.
///
/// The band is one channel. A band wider than 15 kHz (a box drawn by hand)
/// is narrowed to its strongest 6 kHz first.
public struct P25Decoder: SignalDecoder {
    public static let id = "p25"

    public let descriptor = DecoderDescriptor(
        id: Self.id, name: "P25 Phase 1", modes: ["p25"], minimumSampleRate: 12_000,
        summary: "P25 Phase 1 talkgroups, radio IDs and whether a call is encrypted; the voice is not decoded"
    )

    public init() {}

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let (iq, center) = DStarDecoder.channel(input) else { return [] }
        let transmissions = P25Transmission.list(P25Receiver.frames(iq))
        func message(_ transmission: P25Transmission, from frame: P25Frame) -> DecodedMessage {
            let snr = DStarDecoder.snrDB(iq, from: frame.sample, offsetHz: transmission.offsetHz)
            return transmission.message(center: center, snrDB: snr)
        }
        guard input.memory != nil, let startTime = input.startTime else { return transmissions.map { message($0, from: $0.frames[0]) } }
        // Live, a call is longer than a window: one message a frame, with
        // what is known by then. Whoever lists them joins them.
        return transmissions.flatMap { transmission in
            transmission.frames.indices.compactMap { i -> DecodedMessage? in
                let frame = transmission.frames[i]
                guard Double(frame.sample) / DStarDecoder.rate >= input.alreadyRead else { return nil }
                var sofar = transmission
                sofar.frames = Array(transmission.frames[...i])
                var piece = message(sofar, from: frame)
                piece.timeOffset = Double(frame.sample) / DStarDecoder.rate
                piece.fields["until"] = String(startTime + Double(frame.end) / DStarDecoder.rate)
                piece.fields["seconds"] = String(format: "%.2f", Double(frame.end - frame.sample) / DStarDecoder.rate)
                if i == 0, transmission.startsAnew { piece.fields["start"] = "true" }
                return piece
            }
        }
    }

    /// The line for a message's fields.
    public static func text(_ fields: [String: String]) -> String { P25Transmission.text(fields) }
}

/// One P25 frame, as far as it could be read.
struct P25Frame {
    /// Sample at the working rate where its sync starts.
    var sample: Int
    var offsetHz: Double
    var nac: UInt16
    var unit: P25Codec.Unit
    /// Wrong bits in the network identifier.
    var errors: Int
    var call: Reading<P25Codec.Call>?
    var protection: Reading<P25Codec.Protection>?
    /// From a header.
    var talkgroup: Int?

    struct Reading<Value> {
        var value: Value
        /// Few enough words were wrong to believe it on its own. A badly
        /// damaged word can be "put right" to something never sent.
        var isSure: Bool
    }

    var end: Int { sample + unit.symbols * FMSync.samplesPerSymbol }
}

enum P25Receiver {
    static func frames(_ iq: [Float]) -> [P25Frame] {
        // Averaging over one symbol undoes the transmitter's filter.
        var receiver = FourLevelReceiver(iq: iq, pulse: [Float](repeating: 0.1, count: 10), cutoffHz: 4_500)
        var out: [P25Frame] = []
        // 600 Hz a step when sent to the letter.
        for sync in receiver.find(P25Codec.sync, threshold: 0.7, steps: 350 ... 900) {
            let head = P25Codec.withoutStatus(FourLevelReceiver.softBits(receiver.levels(at: sync, count: 57)))
            guard head.count == P25Codec.headBits,
                  let (nac, unit, errors) = P25Codec.readIdentifier(BitField.value(soft: head[48...])) else { continue }
            if let last = out.last, sync.sample < last.end - 20 {
                // Inside the frame before: a chance match, unless that one was.
                guard errors < last.errors else { continue }
                out.removeLast()
            }
            var frame = P25Frame(sample: sync.sample, offsetHz: sync.offsetHz, nac: nac, unit: unit, errors: errors)
            switch unit {
            case .header:
                let soft = P25Codec.withoutStatus(FourLevelReceiver.softBits(receiver.levels(at: sync, count: unit.symbols)))
                guard var words = P25Codec.headerWords(soft), let wrong = P25ReedSolomon.correct(&words, check: 16) else { break }
                let b = P25Codec.bytes(words[0 ..< 20])
                frame.protection = .init(value: P25Codec.Protection(startingValue: Array(b[0 ..< 9]), cipher: b[10], key: UInt16(b[11]) << 8 | UInt16(b[12])),
                                         isSure: wrong <= 5)
                if wrong <= 5 { frame.talkgroup = Int(b[13]) << 8 | Int(b[14]) }
            case .voice1, .voice2:
                let soft = P25Codec.withoutStatus(FourLevelReceiver.softBits(receiver.levels(at: sync, count: unit.symbols)))
                guard var words = P25Codec.voiceWords(soft) else { break }
                if unit == .voice1 {
                    guard let wrong = P25ReedSolomon.correct(&words, check: 12),
                          let call = P25Codec.Call(linkControl: P25Codec.bytes(words[0 ..< 12])) else { break }
                    frame.call = .init(value: call, isSure: wrong <= 3)
                } else {
                    guard let wrong = P25ReedSolomon.correct(&words, check: 8) else { break }
                    frame.protection = .init(value: P25Codec.Protection(sync: P25Codec.bytes(words[0 ..< 16])), isSure: wrong <= 1)
                }
            default: break
            }
            out.append(frame)
        }
        return out
    }
}

/// Frames that belong together: one call, or a stretch of control channel or data.
struct P25Transmission {
    enum Kind: String {
        case call, control, data
    }

    var kind: Kind
    var frames: [P25Frame]
    /// Its start was heard, or the end of the one before.
    var startsAnew = false

    var offsetHz: Double { frames.map(\.offsetHz).reduce(0, +) / Double(frames.count) }

    static func list(_ frames: [P25Frame]) -> [P25Transmission] {
        var out: [P25Transmission] = []
        var isOpen = false, ended = false
        for frame in frames {
            let kind: Kind
            switch frame.unit {
            case .terminator, .terminatorWithControl:
                // Data packets end with one each, and go on as one line.
                if out.last?.kind == .call { isOpen = false }
                ended = true
                continue
            case .header, .voice1, .voice2: kind = .call
            case .control: kind = .control
            case .data: kind = .data
            }
            if isOpen, let last = out.last, last.kind == kind, last.frames[0].nac == frame.nac, last.takes(frame) {
                out[out.count - 1].frames.append(frame)
            } else {
                out.append(P25Transmission(kind: kind, frames: [frame], startsAnew: frame.unit == .header || ended && kind == .call))
                isOpen = true
            }
            ended = false
        }
        // One damaged identifier alone is not worth a line.
        return out.filter { $0.frames.count > 1 || $0.frames[0].errors <= 4 }
    }

    private func takes(_ frame: P25Frame) -> Bool {
        // Two lost frames (0.36 s) do not end a call, nor 5 s between packets.
        guard let last = frames.last, frame.sample - last.end < Int((kind == .call ? 0.4 : 5) * DStarDecoder.rate) else { return false }
        guard kind == .call else { return true }
        if frame.unit == .header { return false }
        // Another radio took over without an end in between.
        if let new = frame.call, new.isSure, new.value.radio != 0, let known = call, known.radio != 0 { return new.value.radio == known.radio }
        return true
    }

    /// The reading seen most, believed when it was sure once or came twice.
    private static func settle<Value: Equatable>(_ readings: [P25Frame.Reading<Value>], same: (Value, Value) -> Bool) -> Value? {
        var best: (weight: Int, value: Value)?
        for reading in readings {
            let weight = readings.filter { same($0.value, reading.value) }.reduce(0) { $0 + ($1.isSure ? 2 : 1) }
            if weight >= 2, weight > best?.weight ?? 0 { best = (weight, reading.value) }
        }
        return best?.value
    }

    var call: P25Codec.Call? {
        let readings = frames.compactMap(\.call)
        // A radio may send its number only after the first frame.
        return Self.settle(readings.filter { $0.value.radio != 0 }, same: ==) ?? Self.settle(readings, same: ==)
    }

    var protection: P25Codec.Protection? {
        // The starting value is another one in every frame.
        Self.settle(frames.compactMap(\.protection)) { $0.cipher == $1.cipher && $0.key == $1.key }
    }

    func message(center: Double, snrDB: Double?) -> DecodedMessage {
        let nac = String(format: "%03X", frames[0].nac)
        var fields = ["kind": kind.rawValue, "nac": nac, "seconds": String(format: "%.2f", Double(frames[frames.count - 1].end - frames[0].sample) / DStarDecoder.rate)]
        var encryption: EncryptionDetails?
        switch kind {
        case .control, .data: break
        case .call:
            let call = call
            if let radio = call?.radio, radio != 0 { fields["radio"] = String(radio) }
            switch call?.target {
            case let .group(group): fields["talkgroup"] = String(group)
            case let .radio(other): fields["calledRadio"] = String(other)
            case nil: if let group = frames.compactMap(\.talkgroup).first, group != 0 { fields["talkgroup"] = String(group) }
            }
            if call?.emergency == true { fields["emergency"] = "true" }
            var details = EncryptionDetails(state: .unknown)
            if let protection {
                let isClear = protection.cipher == P25Codec.Protection.clear
                details = EncryptionDetails(state: isClear ? .clear : .encrypted, cipherNumber: Int(protection.cipher))
                if !isClear {
                    details.cipherName = protection.cipherName
                    details.keyNumber = Int(protection.key)
                    details.startingValue = Data(protection.startingValue)
                    fields["cipher"] = String(format: "%02X", protection.cipher)
                    fields["key"] = String(format: "%04X", protection.key)
                }
            }
            fields["encryption"] = details.state.rawValue
            encryption = details
        }
        return DecodedMessage(decoderID: P25Decoder.id, timeOffset: Double(frames[0].sample) / DStarDecoder.rate, frequencyHz: center + offsetHz,
                              snrDB: snrDB, text: Self.text(fields), fields: fields, encryption: encryption)
    }

    /// The line for a message's fields.
    static func text(_ fields: [String: String]) -> String {
        let network = "network \(fields["nac"] ?? "?")"
        switch fields["kind"] {
        case "control": return "Control channel, \(network)"
        case "data": return "Packet data (not decoded), \(network)"
        default: break
        }
        let radio = fields["radio"].map { "Radio \($0)" } ?? "Radio number not read"
        var text = fields["emergency"] == "true" ? "EMERGENCY: " : ""
        if let group = fields["talkgroup"] {
            text += "\(radio), to talkgroup \(group)"
        } else if let other = fields["calledRadio"] {
            text += "\(radio), to radio \(other)"
        } else {
            text += radio
        }
        switch fields["encryption"] {
        case "clear": text += ", not encrypted"
        case "encrypted":
            let number = fields["cipher"] ?? "?"
            let name = UInt8(number, radix: 16).flatMap { P25Codec.Protection(startingValue: [], cipher: $0, key: 0).cipherName }
            text += ", ENCRYPTED with " + (name.map { "\($0) (\(number))" } ?? "cipher \(number)") + ", key number \(fields["key"] ?? "?")"
        default: text += ", encryption not read"
        }
        return text + ", \(network)"
    }
}
