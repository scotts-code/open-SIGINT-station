// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// FT4's waveform and coding, from the protocol description (S. Franke,
/// B. Somerville and J. Taylor, "The FT4 and FT8 Communication Protocols",
/// QEX July/August 2020). The messages and the error-correcting code are
/// FT8's; the message bits are scrambled before they are sent.
public enum FT4Codec {
    /// Symbols that carry sync or data; a ramp of one symbol comes before and after.
    public static let symbolCount = 103
    public static let symbolPeriod = 0.048
    public static let toneSpacing = 1 / symbolPeriod
    /// The 77 bits every message is XORed with.
    static let scrambler: [UInt8] = [0x4A, 0x5E, 0x89, 0xB4, 0xB0, 0x8A, 0x79, 0x55, 0xBE, 0x28]
        .flatMap { byte in (0 ..< 8).map { UInt8(byte >> (7 - $0) & 1) } }.dropLast(3)

    static let mode = SlotMode(
        code: SlotCode(checks: FTXTables.checks, bits: 174, payload: 91, payloadStart: 0, crcBits: 14, crcPolynomial: 0x2757, crcLength: 82, crcXOR: 0),
        tones: 4, symbols: symbolCount, symbolSeconds: symbolPeriod, period: 7.5, symbolSamples: 256, syncStarts: [0, 33, 66, 99],
        syncTones: [[0, 1, 3, 2], [1, 0, 2, 3], [2, 3, 1, 0], [3, 2, 0, 1]], toneMap: [0, 1, 3, 2], smoothing: 1,
        // Measured on noise, other modes and fading signals: see FT4Tests.
        joins: [4, 2, 1], leastSync: 0.43, leastRatio: (2.5, 2.95))

    static func scrambled(_ message: [UInt8]) -> [UInt8] { zip(message, scrambler).map { $0 ^ $1 } }

    /// The 103 tones (0...3) for a 77-bit message.
    public static func tones(for message: [UInt8]) -> [Int] { mode.channelTones(scrambled(message)) }

    /// Adds one FT4 transmission to a test signal, its first sync symbol at `startTime`.
    public static func add(_ message: [UInt8], to iq: inout [Float], sampleRate: Double, baseHz: Double, startTime: Double, amplitude: Double,
                           phase: Double = 0) {
        mode.add(scrambled(message), to: &iq, sampleRate: sampleRate, baseHz: baseHz, startTime: startTime, amplitude: amplitude, phase: phase)
    }
}

/// FT4 receiver, on complex IQ like FT8's.
public struct FT4Decoder: TrialDecoder {
    public static let id = "ft4"
    public let descriptor = DecoderDescriptor(
        id: id, name: "FT4", modes: ["ft4", "amateur"], minimumSampleRate: 6000,
        summary: "Amateur FT4: 4-GFSK, 20.8 Hz tones, 5 s transmissions every 7.5 s; the same messages as FT8"
    )

    public init() {}

    private let receiver = SlotReceiver(mode: FT4Codec.mode)

    private func read(_ input: DecoderInput) -> [(SlotReceiver.Reading, FT8Message.Decoded)] {
        receiver.read(input) { bits in FT8Message.unpack(FT4Codec.scrambled(bits)).map { $0.fields["type"] != "unsupported" } ?? false }
            .compactMap { reading in FT8Message.unpack(FT4Codec.scrambled(reading.message)).map { (reading, $0) } }
    }

    private func messages(_ list: [(SlotReceiver.Reading, FT8Message.Decoded)]) -> [DecodedMessage] {
        list.map { reading, message in
            DecodedMessage(decoderID: Self.id, timeOffset: reading.time, frequencyHz: reading.frequencyHz, snrDB: reading.snrDB, text: message.text,
                           fields: message.fields.merging(["i3": String(message.i3)]) { a, _ in a })
        }
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] { messages(read(input)) }

    // MARK: - Trial

    public var nominalBandwidthHz: Double { FT4Codec.mode.bandwidth }
    public var transmissionSeconds: Double { FT4Codec.mode.transmissionSeconds }

    public func attempt(_ input: DecoderInput, clearance: DecodeClearance) throws -> DecodeTrial {
        var trial = DecodeTrial(decoderID: Self.id, clearSync: 0.85, neededSNRDB: -15.5, heardSeconds: input.block.duration,
                                neededSeconds: transmissionSeconds)
        let list = read(input)
        trial.messages = messages(list)
        receiver.measure(input, readings: list.map(\.0), into: &trial)
        return trial
    }
}
