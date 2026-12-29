// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTLoRa

/// LoRa chirp spread spectrum packets, at the physical layer only.
///
/// Each packet is: `preambleSymbols` base upchirps, two sync-word upchirps,
/// 2.25 downchirps, then `payloadSymbols` upchirps whose values are drawn
/// from the scene seed. A symbol of value v (0 to 2^SF - 1) is an upchirp
/// that starts at -B/2 + v B / 2^SF, rises at B / Ts and wraps at +B/2.
/// The sync word's two nibbles are sent as values nibble x 8, as in common
/// open LoRa receivers (for example gr-lora_sdr).
///
/// Payloads come in two kinds. By default the payload values are random:
/// detectable and measurable but not decodable, which is all the externals
/// need. Given `frames`, each packet instead carries a real LoRa frame,
/// coded by `SIGINTLoRa.LoRaFrameCodec` (explicit header, whitening,
/// Hamming code, interleaving and CRC), so receivers can be tested end to
/// end. Packet k carries frame k modulo the number of frames.
///
/// Reference: L. Vangelista, "Frequency Shift Chirp Modulation: The LoRa
/// Modulation", IEEE Signal Processing Letters 24(12), 2017.
public struct LoRaSpec: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var offsetHz: Double
    public var level: SignalLevel
    /// Chirp bandwidth (default 125 kHz).
    public var bandwidthHz: Double?
    /// Spreading factor, 5 to 12 (default 7).
    public var spreadingFactor: Int?
    /// Base upchirps in the preamble (default 8).
    public var preambleSymbols: Int?
    /// Sync word (default 0x2B, used by Meshtastic; LoRaWAN public is 0x34).
    public var syncWord: Int?
    /// Payload symbols per packet when the payload is random (default 16).
    public var payloadSymbols: Int?
    /// Frames to send, as hex strings of PHY payload bytes (1 to 255 bytes).
    /// nil sends random symbols instead.
    public var frames: [String]?
    /// Coding rate denominator for frames, 5 to 8 (default 5, for 4/5).
    public var codingRate: Int?
    /// Whether frames carry a payload CRC (default true).
    public var crc: Bool?
    /// Low data rate optimization for frames (default: on when a symbol
    /// lasts 16 ms or more, as the radios do).
    public var lowDataRateOptimize: Bool?
    /// Time from one packet start to the next.
    public var packetInterval: Double
    /// Start of the first packet (default: the emitter's start time).
    public var firstPacketTime: Double?
    public var startTime: Double?
    public var endTime: Double?

    public init(
        id: String, label: String? = nil, offsetHz: Double, level: SignalLevel,
        bandwidthHz: Double? = nil, spreadingFactor: Int? = nil, preambleSymbols: Int? = nil,
        syncWord: Int? = nil, payloadSymbols: Int? = nil, frames: [String]? = nil, codingRate: Int? = nil,
        crc: Bool? = nil, lowDataRateOptimize: Bool? = nil, packetInterval: Double,
        firstPacketTime: Double? = nil, startTime: Double? = nil, endTime: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.bandwidthHz = bandwidthHz
        self.spreadingFactor = spreadingFactor
        self.preambleSymbols = preambleSymbols
        self.syncWord = syncWord
        self.payloadSymbols = payloadSymbols
        self.frames = frames
        self.codingRate = codingRate
        self.crc = crc
        self.lowDataRateOptimize = lowDataRateOptimize
        self.packetInterval = packetInterval
        self.firstPacketTime = firstPacketTime
        self.startTime = startTime
        self.endTime = endTime
    }
}

extension LoRaSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        let bandwidth = bandwidthHz ?? 125_000
        let sf = spreadingFactor ?? 7
        let preamble = preambleSymbols ?? 8
        let sync = syncWord ?? 0x2B
        let payload = payloadSymbols ?? 16
        guard (5...12).contains(sf), bandwidth > 0, preamble >= 1, payload >= 0, (0...255).contains(sync) else {
            throw SynthError.invalidEmitter(id: id, reason: "LoRa needs SF 5 to 12, a positive bandwidth, at least one preamble symbol and a sync word of 0 to 255")
        }
        guard bandwidth <= context.sampleRate else {
            throw SynthError.invalidEmitter(id: id, reason: "the LoRa bandwidth is wider than the sample rate")
        }
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz - bandwidth / 2, upperOffsetHz: offsetHz + bandwidth / 2)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)

        let n = 1 << sf
        let ts = Double(n) / bandwidth
        let coded = try codedFrames(sf: sf, bandwidth: bandwidth, sync: sync, preamble: preamble)
        let longestPayload = coded.map { $0.symbols.map(\.count).max() ?? 0 } ?? payload
        let packetSymbols = Double(preamble + 2) + 2.25 + Double(longestPayload)
        let packetDuration = packetSymbols * ts
        guard packetInterval > packetDuration else {
            throw SynthError.invalidEmitter(id: id, reason: String(format: "packets of %.6f s do not fit in a %.6f s interval", packetDuration, packetInterval))
        }

        var bursts: [BurstTruth] = []
        var packets: [LoRaRenderer.Packet] = []
        // Start k is first + k * interval, computed directly rather than
        // accumulated, so starts stay exact.
        let first = firstPacketTime ?? interval.start
        var k = 0
        var start = first
        while start + packetDuration <= interval.end {
            if start >= interval.start {
                var values: [Int]
                var frameHex: String?
                if let coded {
                    let k = bursts.count % coded.symbols.count
                    values = coded.symbols[k]
                    frameHex = coded.hex[k]
                } else {
                    values = (0..<payload).map { _ in Int(random.next() % UInt64(n)) }
                }
                let duration = (Double(preamble + 2) + 2.25 + Double(values.count)) * ts
                bursts.append(BurstTruth(index: bursts.count, start: start, duration: duration, startSample: start * context.sampleRate, payloadSymbols: values, frameHex: frameHex))
                packets.append(LoRaRenderer.packet(start: start, preamble: preamble, syncWord: sync, payload: values, n: n, ts: ts, bandwidth: bandwidth))
            }
            k += 1
            start = first + Double(k) * packetInterval
        }

        var truth = EmitterTruth(
            id: id, label: label ?? "LoRa", kind: .lora, family: .burst,
            carrierHz: context.centerFrequencyHz + offsetHz, carrierOffsetHz: offsetHz, bandwidthHz: bandwidth,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.lora = LoRaTruth(
            spreadingFactor: sf, bandwidthHz: bandwidth, symbolDuration: ts, chirpRateHzPerSecond: bandwidth / ts,
            preambleSymbols: preamble, syncWord: sync, payloadSymbolCount: longestPayload,
            packetDuration: packetDuration, packetInterval: packetInterval
        )
        if let coded {
            truth.lora?.codingRate = coded.config.codingRate.denominator
            truth.lora?.crc = coded.config.hasCRC
            truth.lora?.lowDataRateOptimize = coded.config.lowDataRateOptimize
        }
        truth.bursts = bursts
        let renderer = LoRaRenderer(sampleRate: context.sampleRate, offsetHz: offsetHz, amplitude: amplitude, bandwidth: bandwidth, ts: ts, n: n, packets: packets)
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

extension LoRaSpec {
    struct CodedFrames {
        let config: LoRaPHYConfig
        let hex: [String]
        let symbols: [[Int]]
    }

    /// Codes `frames` into chirp values, or returns nil for random payloads.
    func codedFrames(sf: Int, bandwidth: Double, sync: Int, preamble: Int) throws -> CodedFrames? {
        guard let frames else { return nil }
        guard !frames.isEmpty else {
            throw SynthError.invalidEmitter(id: id, reason: "frames is empty; leave it out for random payloads")
        }
        guard let rate = LoRaCodingRate(denominator: codingRate ?? 5) else {
            throw SynthError.invalidEmitter(id: id, reason: "LoRa coding rate must be 5 to 8 (for 4/5 to 4/8)")
        }
        let config = LoRaPHYConfig(
            spreadingFactor: sf, bandwidthHz: bandwidth, codingRate: rate, hasCRC: crc ?? true,
            lowDataRateOptimize: lowDataRateOptimize, syncWord: UInt8(sync), preambleLength: preamble
        )
        var symbols: [[Int]] = []
        var hex: [String] = []
        for frame in frames {
            guard let bytes = Self.bytes(fromHex: frame), (1...255).contains(bytes.count) else {
                throw SynthError.invalidEmitter(id: id, reason: "each LoRa frame must be 1 to 255 bytes of hex")
            }
            symbols.append(try LoRaFrameCodec.encode(payload: bytes, config: config))
            hex.append(bytes.map { String(format: "%02x", $0) }.joined())
        }
        return CodedFrames(config: config, hex: hex, symbols: symbols)
    }

    static func bytes(fromHex hex: String) -> [UInt8]? {
        let digits = Array(hex.filter { !$0.isWhitespace })
        guard digits.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(digits[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }
}

struct LoRaRenderer: EmitterRenderer {
    struct Symbol: Sendable {
        let start: Double
        let duration: Double
        let isDown: Bool
        let value: Int
        /// Phase in cycles at the start of the symbol, for continuity.
        let phase: Double
    }

    struct Packet: Sendable {
        let start: Double
        let end: Double
        let symbols: [Symbol]
    }

    let sampleRate: Double
    let offsetHz: Double
    let amplitude: Double
    let bandwidth: Double
    let ts: Double
    let n: Int
    let packets: [Packet]

    /// Chirp phase in cycles, tau seconds into a symbol.
    static func chirpCycles(isDown: Bool, value: Int, tau: Double, n: Int, ts: Double, bandwidth b: Double) -> Double {
        if isDown {
            // Frequency +B/2 falling at B/Ts.
            return b / 2 * tau - b * tau * tau / (2 * ts)
        }
        let u0 = Double(value) / Double(n)
        let wrap = (1 - u0) * ts
        if tau <= wrap {
            return (-b / 2 + b * u0) * tau + b * tau * tau / (2 * ts)
        }
        let atWrap = (-b / 2 + b * u0) * wrap + b * wrap * wrap / (2 * ts)
        let v = tau - wrap
        return atWrap - b / 2 * v + b * v * v / (2 * ts)
    }

    static func packet(start: Double, preamble: Int, syncWord: Int, payload: [Int], n: Int, ts: Double, bandwidth: Double) -> Packet {
        var plan: [(isDown: Bool, value: Int, length: Double)] = []
        plan += Array(repeating: (false, 0, 1.0), count: preamble)
        plan.append((false, ((syncWord >> 4) * 8) % n, 1))
        plan.append((false, ((syncWord & 0xF) * 8) % n, 1))
        plan += [(true, 0, 1), (true, 0, 1), (true, 0, 0.25)]
        plan += payload.map { (false, $0, 1.0) }

        var symbols: [Symbol] = []
        var t = start
        var phase = 0.0
        for item in plan {
            let duration = item.length * ts
            symbols.append(Symbol(start: t, duration: duration, isDown: item.isDown, value: item.value, phase: phase))
            phase = Phase.fraction(phase + chirpCycles(isDown: item.isDown, value: item.value, tau: duration, n: n, ts: ts, bandwidth: bandwidth))
            t += duration
        }
        return Packet(start: start, end: t, symbols: symbols)
    }

    func add(startSample: Int, re: inout [Double], im: inout [Double]) {
        let blockStart = Double(startSample) / sampleRate
        let blockEnd = Double(startSample + re.count) / sampleRate
        for packet in packets where packet.end > blockStart && packet.start < blockEnd {
            // Same edge tolerance as SceneContext.sample(atOrAfter:).
            let first = max(startSample, Int((packet.start * sampleRate - 1e-6).rounded(.up)))
            let last = min(startSample + re.count, Int((packet.end * sampleRate - 1e-6).rounded(.up)))
            guard first < last else { continue }
            var symbolIndex = 0
            for sample in first..<last {
                let t = Double(sample) / sampleRate
                while symbolIndex + 1 < packet.symbols.count, packet.symbols[symbolIndex + 1].start <= t + 1e-6 / sampleRate {
                    symbolIndex += 1
                }
                let symbol = packet.symbols[symbolIndex]
                let tau = max(0, t - symbol.start)
                let cycles = Phase.fraction(offsetHz * Double(sample) / sampleRate)
                    + symbol.phase
                    + Self.chirpCycles(isDown: symbol.isDown, value: symbol.value, tau: tau, n: n, ts: ts, bandwidth: bandwidth)
                Phase.add(amplitude: amplitude, cycles: cycles, at: sample - startSample, re: &re, im: &im)
            }
        }
    }
}
