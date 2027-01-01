// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// APRS and other amateur packet radio at 1200 baud on an FM channel:
/// positions, weather, messages and status, with who sent them.
///
/// The band is one channel. A band wider than 25 kHz (a box drawn by hand)
/// is narrowed to its strongest 6 kHz first.
public struct APRSDecoder: SignalDecoder {
    public static let id = "aprs"

    public let descriptor = DecoderDescriptor(
        id: APRSDecoder.id, name: "APRS", modes: ["aprs", "amateur"], minimumSampleRate: 15_000,
        summary: "APRS positions, weather and messages, and other packet radio at 1200 baud",
        allowedBands: AmateurBands.unitedStates, allowedBandsName: "the amateur bands"
    )

    /// Longest packet, seconds, with the flags after it.
    public static let longestSeconds = 2.8

    public init() {}

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency, input.block.count > 0 else { return [] }
        var center = (input.lowerHz + input.upperHz) / 2
        if input.upperHz - input.lowerHz > 25_000 {
            center = fc + DStarDecoder.strongest(input.block, from: input.lowerHz - fc, to: input.upperHz - fc)
        }
        let rate = PacketReceiver.rate
        let receiver = PacketReceiver(iq: Resampler.baseband(input.block.samples, sampleRate: input.block.sampleRate, shiftHz: center - fc, outputRate: rate))
        // A live window overlaps the ones before and after it. The slower
        // search leaves out what they take.
        var part: Range<Int>?
        if input.memory != nil {
            let first = min(receiver.count, Int(input.alreadyRead * rate))
            part = first ..< max(first, receiver.count - Int(Self.longestSeconds * rate))
        }
        let floor = receiver.noisePower
        return receiver.run(in: part).map { found in
            let (text, fields) = Self.describe(found)
            return DecodedMessage(decoderID: Self.id, timeOffset: Double(found.samples.lowerBound) / rate, frequencyHz: center,
                                  snrDB: receiver.snrDB(found.samples, noise: floor), text: text, fields: fields)
        }
    }

    static func describe(_ found: ReceivedFrame) -> (text: String, fields: [String: String]) {
        let frame = found.frame
        var fields: [String: String] = [
            "station": frame.source.text, "to": frame.destination.text,
            // As a TNC passes frames on (KISS), for programs that want the whole packet.
            "raw": frame.bytes.map { String(format: "%02X", $0) }.joined(),
        ]
        if !frame.path.isEmpty { fields["path"] = frame.path.map { $0.text + ($0.repeated ? "*" : "") }.joined(separator: ",") }
        if found.weak { fields["weak"] = "true" }
        // The last station that repeated it is the one heard. Repeaters also
        // mark the general address they answered to (WIDE2), which names none.
        let repeats = frame.path.filter(\.repeated), heard = repeats.last { !isShared($0.callsign) }
        if let heard { fields["heardFrom"] = heard.text }
        let via = heard.map { " (repeated by \($0.text))" } ?? (repeats.isEmpty ? "" : " (repeated, station not named)")
        guard frame.isUnnumberedInformation, frame.protocolID == 0xF0 else {
            fields["kind"] = "packet"
            let name = frame.protocolID == nil ? frame.kindName : "\"\(APRSReport.clean(APRSReport.string(frame.information)))\""
            return ("\(frame.source.text) to \(frame.destination.text): " + name + via, fields)
        }
        let report = APRSReport(information: frame.information, destination: frame.destination.callsign)
        fields["kind"] = report.kind.rawValue
        if let p = report.position {
            fields["latitude"] = String(format: "%.5f", p.latitude)
            fields["longitude"] = String(format: "%.5f", p.longitude)
        }
        fields["symbol"] = report.symbol
        fields["name"] = report.name
        fields["original"] = report.original
        fields["course"] = report.course.map(String.init)
        fields["speedKnots"] = report.speedKnots.map { String(format: "%.1f", $0) }
        fields["altitudeFeet"] = report.altitudeFeet.map(String.init)
        fields["addressee"] = report.addressee
        fields["status"] = report.micEStatus
        if let equipment = report.equipment {
            fields["equipment"] = equipment.code
            fields[DecodedMessage.explanationField] = equipment.text
        }
        if !report.text.isEmpty { fields["comment"] = report.text }
        return (frame.source.text + ": " + report.summary + via, fields)
    }

    /// Addresses many repeaters answer to: WIDE2, RELAY, or a state's letters and a digit (MD2).
    static func isShared(_ name: String) -> Bool {
        let word = name.last?.isNumber == true ? name.dropLast() : name[...]
        if ["WIDE", "TRACE", "RELAY", "HOP", "ECHO", "GATE", "TEMP", "ARISS"].contains(word) { return true }
        return word.count < name.count && (2 ... 3).contains(word.count) && word.allSatisfy(\.isLetter)
    }

    /// What makes two receptions the same packet: a repeater sends it again
    /// with another path. Connected stations send frames without text, which
    /// differ only in their control field.
    public static func identity(_ fields: [String: String]) -> String? {
        guard let raw = fields["raw"], let bytes = Self.bytes(hex: raw), let frame = AX25Frame(bytes: bytes) else { return nil }
        return [frame.source.text, frame.destination.text, String(frame.control), frame.information.map { String($0) }.joined(separator: " ")].joined(separator: "|")
    }

    static func bytes(hex: String) -> [UInt8]? {
        let digits = hex.utf8.compactMap { UInt8(String(UnicodeScalar($0)), radix: 16) }
        guard digits.count == hex.utf8.count, digits.count % 2 == 0 else { return nil }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }
}

extension PacketReceiver {
    /// Mean power of the quietest tenth of a second; nil when the block is too short.
    var noisePower: Double? {
        let block = Int(0.1 * Self.rate)
        guard count >= 3 * block else { return nil }
        return stride(from: 0, through: count - block, by: block).map { power($0 ..< $0 + block) }.min()
    }

    func power(_ range: Range<Int>) -> Double {
        var sum = 0.0
        for k in 2 * max(0, range.lowerBound) ..< 2 * min(count, range.upperBound) { sum += Double(iq[k] * iq[k]) }
        return sum / Double(max(1, range.count))
    }

    /// Signal-to-noise ratio in 12.5 kHz; nil when no noise was heard beside the signal.
    func snrDB(_ range: Range<Int>, noise: Double?) -> Double? {
        guard let noise, noise > 0, !range.isEmpty else { return nil }
        let signal = power(range) - noise
        // The channel filter passes 14 kHz.
        return signal > 0.05 * noise ? 10 * log10(signal / noise * 14 / 12.5) : nil
    }
}
