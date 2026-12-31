// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// One ALE word: a 3-bit type and three 7-bit characters, 24 bits in all
/// (MIL-STD-188-141 Appendix A). On the air it is two Golay (24,12) code
/// words, bit by bit in turn, the second with its check bits inverted, and
/// one bit to fill: 49 bits, sent three times.
struct ALEWord: Equatable, Sendable {
    enum Kind: UInt8, Sendable {
        case data, thru, to, thisWas, from, thisIs, command, rep
    }

    var kind: Kind
    /// Three 7-bit characters.
    var characters: [UInt8]

    /// Generator of the (23,12) Golay code; the 24th bit is even parity.
    static let generator: UInt32 = 0xAE3

    /// The 24-bit code word for 12 bits, those first.
    static func golay(_ data: UInt32) -> UInt32 {
        var rest = data << 11
        for bit in stride(from: 22, through: 11, by: -1) where rest >> UInt32(bit) & 1 == 1 { rest ^= generator << UInt32(bit - 11) }
        let word = data << 11 | rest
        return word << 1 | UInt32(word.nonzeroBitCount & 1)
    }

    private static let codebook: [UInt32] = (0 ..< 4_096).map { golay($0) }

    /// The 12 bits nearest to a received code word, and how many of its 24
    /// bits were wrong; nil beyond the three the code can correct.
    static func correct(_ received: UInt32) -> (data: UInt32, errors: Int)? {
        for (data, word) in codebook.enumerated() {
            let errors = (word ^ received).nonzeroBitCount
            if errors <= 3 { return (UInt32(data), errors) }
        }
        return nil
    }

    init(kind: Kind, characters: [UInt8]) {
        self.kind = kind
        self.characters = characters
    }

    /// Reads one word from 49 soft bits, above 0 for a 1.
    init?(softBits bits: ArraySlice<Float>) {
        guard bits.count == ALERecognizer.wordBits else { return nil }
        var first: UInt32 = 0, second: UInt32 = 0
        for i in 0 ..< 24 {
            first = first << 1 | (bits[bits.startIndex + 2 * i] > 0 ? 1 : 0)
            second = second << 1 | (bits[bits.startIndex + 2 * i + 1] > 0 ? 1 : 0)
        }
        // Two halves that are both barely readable are more likely wrong.
        guard let a = Self.correct(first), let b = Self.correct(second ^ 0xFFF), a.errors + b.errors <= 4 else { return nil }
        let word = a.data << 12 | b.data
        kind = Kind(rawValue: UInt8(word >> 21))!
        characters = [UInt8(word >> 14 & 127), UInt8(word >> 7 & 127), UInt8(word & 127)]
    }

    /// The 49 bits as sent, once.
    var bits: [UInt8] {
        var word = UInt32(kind.rawValue)
        for c in characters { word = word << 7 | UInt32(c) }
        let first = Self.golay(word >> 12), second = Self.golay(word & 0xFFF) ^ 0xFFF
        var out: [UInt8] = []
        for bit in stride(from: 23, through: 0, by: -1) {
            out.append(UInt8(first >> UInt32(bit) & 1))
            out.append(UInt8(second >> UInt32(bit) & 1))
        }
        return out + [0]
    }

    /// Only capitals, digits, and the two signs with a special meaning may
    /// stand in an address.
    var isAddressText: Bool {
        characters.allSatisfy { (65 ... 90).contains($0) || (48 ... 57).contains($0) || $0 == 64 || $0 == 63 }
    }

    var text: String { String(decoding: characters, as: UTF8.self) }
}

/// Who calls whom in one ALE transmission, from its words.
struct ALEAddresses: Equatable, Sendable {
    /// Stations called, in order.
    var to: [String] = []
    /// The station that sends, from its "this is" or "this was" words.
    var sender: String?
    /// Addresses named as a relay or as the origin of the call.
    var from: [String] = []
    /// The transmission also carried commands or a text message. They are
    /// not kept.
    var hasOther = false

    /// It opens with the sender's own address, as a sounding does. A call
    /// whose start was not heard does not.
    var opensWithSender = false

    var isEmpty: Bool { to.isEmpty && sender == nil && from.isEmpty }

    /// Longest address: five words of three characters.
    static let maximumWords = 5

    /// Puts addresses together. The words after a command belong to it, up
    /// to the next address, so they are passed over without being read.
    init(_ words: [ALEWord?]) {
        var senders: [String] = [], cutOff: [(ALEWord.Kind, String)] = []
        var current: (kind: ALEWord.Kind, words: [ALEWord])?
        func close(readable: Bool) {
            guard let address = current else { return }
            current = nil
            let sent = address.words.map(\.text).joined(), text = Self.trimmed(sent)
            guard !text.isEmpty else { return }
            // With the next word lost, there may have been more of it, unless
            // the last one was filled up.
            guard readable || sent.hasSuffix("@") || address.words.count == Self.maximumWords else { return cutOff.append((address.kind, text + "…")) }
            keep(address.kind, text)
        }
        func keep(_ kind: ALEWord.Kind, _ text: String) {
            switch kind {
            case .to, .thru: if !to.contains(text) { to.append(text) }
            case .from: if !from.contains(text) { from.append(text) }
            default: senders.append(text)
            }
        }
        if let first = words.first, let kind = first?.kind { opensWithSender = kind == .thisIs || kind == .thisWas }
        for word in words {
            guard let word else {
                close(readable: false)
                continue
            }
            switch word.kind {
            case .data, .rep:
                guard var address = current else { continue }
                // An address goes on as data, rep, data, rep. Anything else
                // starts a further address of the same kind (a group call).
                let expected: ALEWord.Kind = address.words.count % 2 == 1 ? .data : .rep
                if word.kind == expected, address.words.count < Self.maximumWords, word.isAddressText {
                    address.words.append(word)
                    current = address
                } else {
                    close(readable: true)
                    if word.kind == .rep, word.isAddressText { current = (address.kind, [word]) }
                }
            case .command:
                close(readable: true)
                hasOther = true
            case .to, .thru, .from, .thisIs, .thisWas:
                close(readable: true)
                if word.isAddressText { current = (word.kind, [word]) }
            }
        }
        close(readable: true)
        // Cut-off readings count only where nothing whole says the same.
        for (kind, text) in cutOff {
            let start = String(text.dropLast())
            let whole = kind == .to || kind == .thru ? to : kind == .from ? from : senders
            if !whole.contains(where: { $0.hasPrefix(start) }) { keep(kind, text) }
        }
        // A scanning call first sends only the first word of each address.
        to = to.filter { short in !to.contains { $0 != short && $0.hasPrefix(short) && short.count == 3 } }
        // The sender repeats itself; the reading seen most often is right.
        var counts: [String: Int] = [:]
        for s in senders { counts[s, default: 0] += 1 }
        sender = senders.max { (counts[$0]!, $0.count) < (counts[$1]!, $1.count) }
    }

    /// Without the @ signs that fill the last word. "@?@" and "@@?" are the
    /// standard's calls to all and to any station.
    static func trimmed(_ text: String) -> String {
        if text.hasPrefix("@?@") { return "all stations" }
        if text.hasPrefix("@@?") { return "any station" }
        var text = Substring(text)
        while text.last == "@" { text.removeLast() }
        return String(text)
    }

    /// "Call to ABC from DEF", "Sounding from DEF".
    var summary: String {
        var text = to.isEmpty ? (opensWithSender && !hasOther ? "Sounding" : "Transmission") : "Call to " + to.joined(separator: ", ")
        if let sender {
            text += " from " + sender
            if text.hasPrefix("Transmission") { text += ", start not read" }
        } else if to.isEmpty {
            text = "ALE"
        } else {
            text += ", sender not read"
        }
        if !from.isEmpty { text += ", sent on for " + from.joined(separator: ", ") }
        return text
    }
}

/// Reads the station addresses in second generation ALE transmissions
/// (MIL-STD-188-141 Appendix A): who sounds, and who calls whom. They are
/// sent in the clear so that any station can hear them. Commands and text
/// messages in the same transmission are noted but never shown.
public struct ALEDecoder: SignalDecoder {
    public static let id = "ale"

    public let descriptor = DecoderDescriptor(
        id: ALEDecoder.id, name: "ALE", modes: ["ale"], minimumSampleRate: 2_000,
        summary: "Automatic link establishment (MIL-STD-188-141 second generation): station addresses in soundings and calls. Messages are not shown."
    )

    /// Most transmissions looked for in one input.
    static let maximumRuns = 100

    public init() {}

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency else { return [] }
        let tones = ALERecognizer(), rate = input.block.sampleRate
        let center = (input.lowerHz + input.upperHz) / 2
        var messages: [DecodedMessage] = []
        // In pieces that overlap by more than the longest sounding is likely
        // to last, each transmission counted where it starts.
        let total = input.block.samples.count / 2, piece = Int(60 * rate), step = Int(45 * rate)
        var start = 0
        repeat {
            let end = min(start + piece, total)
            let iq = Resampler.baseband(Array(input.block.samples[2 * start ..< 2 * end]), sampleRate: rate, shiftHz: center - fc,
                                        outputRate: ALERecognizer.rate)
            let frames = tones.amplitudes(iq)
            for run in runs(frames, tones) {
                let time = Double(start) / rate + Double(run.symbol) * ALERecognizer.symbolSeconds
                    + Double(run.phase * ALERecognizer.hop) / ALERecognizer.rate
                let length = Double(run.words) * ALERecognizer.wordSeconds
                guard !messages.contains(where: { $0.timeOffset + (Double($0.fields["seconds"] ?? "") ?? 0) > time + 0.2 }) else { continue }
                guard var message = message(run, frames, tones) else { continue }
                message.timeOffset = time
                message.frequencyHz = center + tones.lowestTone(frames, run)
                message.fields["seconds"] = String(format: "%.1f", length)
                messages.append(message)
            }
            if end == total { break }
            start += step
        } while true
        return messages.sorted { $0.timeOffset < $1.timeOffset }
    }

    /// Every transmission: the clearest run, then what lies before and after.
    private func runs(_ frames: ALERecognizer.Frames, _ tones: ALERecognizer) -> [ALERecognizer.Run] {
        let matches = tones.wordMatches(frames)
        var found: [ALERecognizer.Run] = [], open = [(0, frames.count / (ALERecognizer.symbolSamples / ALERecognizer.hop) + 1)]
        while let (from, to) = open.popLast(), found.count < Self.maximumRuns {
            guard to - from >= ALERecognizer.wordSymbols else { continue }
            let run = tones.bestRun(matches, from: from, to: to)
            guard tones.isALE(frames, run) else { continue }
            found.append(run)
            open.append((from, run.symbol))
            open.append((run.symbol + run.words * ALERecognizer.wordSymbols, to))
        }
        return found.sorted { $0.symbol < $1.symbol }
    }

    /// Reads a run's words. The repeats alone place the words only to within
    /// a symbol or so in noise, so the start with most readable words counts.
    private func message(_ run: ALERecognizer.Run, _ frames: ALERecognizer.Frames, _ tones: ALERecognizer) -> DecodedMessage? {
        let bits = tones.softBits(frames, bin: run.bin, phase: run.phase)
        var best: [ALEWord?] = [], bestCount = 0
        for shift in [0, -1, 1, -2, 2, -3, 3] {
            var words: [ALEWord?] = []
            for w in 0 ..< run.words {
                let first = 3 * (run.symbol + shift + w * ALERecognizer.wordSymbols)
                guard first >= 0, first + 3 * ALERecognizer.wordBits <= bits.count else {
                    words.append(nil)
                    continue
                }
                // The three copies added up.
                let length = ALERecognizer.wordBits
                var sum = [Float](repeating: 0, count: length)
                for i in 0 ..< 3 * length { sum[i % length] += bits[first + i] }
                words.append(ALEWord(softBits: sum[...]))
            }
            let count = words.filter { $0 != nil }.count
            if count > bestCount { (best, bestCount) = (words, count) }
        }
        // By chance about one word in a hundred of anything looks right.
        guard 2 * bestCount >= run.words else { return nil }
        let addresses = ALEAddresses(best)
        var fields = ["words": String(run.words), "wordsRead": String(bestCount)]
        var text = addresses.summary
        if addresses.isEmpty {
            // Linking protection scrambles whole words before they are coded.
            text = "ALE without a readable address. Its words arrive intact, so the addresses may be scrambled (linking protection)."
            fields["addresses"] = "none"
        } else {
            if !addresses.to.isEmpty { fields["to"] = addresses.to.joined(separator: ", ") }
            if let sender = addresses.sender { fields["sender"] = sender }
            if !addresses.from.isEmpty { fields["from"] = addresses.from.joined(separator: ", ") }
        }
        if addresses.hasOther { fields["other"] = "commands or text, not shown" }
        return DecodedMessage(decoderID: descriptor.id, timeOffset: 0, frequencyHz: 0, snrDB: nil, text: text, fields: fields)
    }
}
