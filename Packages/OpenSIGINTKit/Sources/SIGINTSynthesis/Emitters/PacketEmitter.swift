// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Short digital packets like the ones sensors, meters and remotes send on
/// the ISM bands: OOK, ASK, 2-FSK or BPSK, with a preamble, a sync word, a
/// payload, an optional CRC, a line code, and repeats.
///
/// A packet's **frame bits** are, in order: `preambleBits` alternating bits
/// starting with 1, the sync word, the payload bytes and the CRC (over the
/// payload bytes), each most significant bit first. The line code turns
/// each frame bit into **chips**, which are what is keyed:
///
/// | Line code | Bit 0 | Bit 1 |
/// |---|---|---|
/// | NRZ | 0 | 1 |
/// | Manchester (IEEE 802.3) | 1 0 | 0 1 |
/// | PWM | 1 0 0 0 | 1 1 1 0 |
///
/// `symbolRate` is the chip rate. A chip of 1 is: carrier on (OOK), full
/// amplitude (ASK; a 0 is `1 - askDepth`), +deviation (FSK; a 0 is
/// -deviation, phase continuous), or phase 0 (BPSK; a 0 is phase pi).
/// Chips are rectangular. A packet is sent `repeats` times with
/// `repeatGap` seconds of silence between copies, which is how many
/// 433 MHz sensors send.
public struct PacketSpec: Codable, Sendable, Equatable {
    public enum Modulation: String, Codable, Sendable, CaseIterable {
        case ook, ask, fsk, bpsk
    }

    public enum LineCode: String, Codable, Sendable, CaseIterable {
        case nrz, manchester, pwm

        /// Chips for one frame bit (see the table on `PacketSpec`).
        public func chips(_ bit: Bool) -> [Bool] {
            switch self {
            case .nrz: return [bit]
            case .manchester: return bit ? [false, true] : [true, false]
            case .pwm: return bit ? [true, true, true, false] : [true, false, false, false]
            }
        }

        public var chipsPerBit: Int {
            switch self {
            case .nrz: return 1
            case .manchester: return 2
            case .pwm: return 4
            }
        }
    }

    public var id: String
    public var label: String?
    public var offsetHz: Double
    public var level: SignalLevel
    public var modulation: Modulation
    /// Chips per second.
    public var symbolRate: Double
    /// FSK peak deviation (default symbolRate, a modulation index of 2).
    public var deviationHz: Double?
    /// ASK modulation depth, 0 to 1 (default 0.5).
    public var askDepth: Double?
    /// Default NRZ.
    public var lineCode: LineCode?
    /// Alternating preamble bits, starting with 1 (default 16).
    public var preambleBits: Int?
    /// Sync word as hex (default "2DD4"; "" for none).
    public var syncWord: String?
    /// Payloads as hex strings; packet k sends payload k modulo the count.
    /// nil sends `payloadBytes` random bytes from the scene seed.
    public var payloads: [String]?
    /// Random payload length when `payloads` is nil (default 8).
    public var payloadBytes: Int?
    /// A CRC preset name from `CRCParameters.presets`, appended after the
    /// payload (default none).
    public var crc: String?
    /// Copies of each packet (default 1).
    public var repeats: Int?
    /// Silence between copies (default 10 chips).
    public var repeatGap: Double?
    /// Start of one packet (its first copy) to the next.
    public var packetInterval: Double
    public var firstPacketTime: Double?
    public var startTime: Double?
    public var endTime: Double?

    public init(
        id: String, label: String? = nil, offsetHz: Double, level: SignalLevel, modulation: Modulation, symbolRate: Double,
        deviationHz: Double? = nil, askDepth: Double? = nil, lineCode: LineCode? = nil, preambleBits: Int? = nil,
        syncWord: String? = nil, payloads: [String]? = nil, payloadBytes: Int? = nil, crc: String? = nil,
        repeats: Int? = nil, repeatGap: Double? = nil, packetInterval: Double, firstPacketTime: Double? = nil,
        startTime: Double? = nil, endTime: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.offsetHz = offsetHz
        self.level = level
        self.modulation = modulation
        self.symbolRate = symbolRate
        self.deviationHz = deviationHz
        self.askDepth = askDepth
        self.lineCode = lineCode
        self.preambleBits = preambleBits
        self.syncWord = syncWord
        self.payloads = payloads
        self.payloadBytes = payloadBytes
        self.crc = crc
        self.repeats = repeats
        self.repeatGap = repeatGap
        self.packetInterval = packetInterval
        self.firstPacketTime = firstPacketTime
        self.startTime = startTime
        self.endTime = endTime
    }

    /// Nominal occupied bandwidth: 2 x chip rate for OOK, ASK and BPSK (the
    /// main lobe of rectangular chips, null to null), and Carson's rule
    /// 2 deviation + chip rate for FSK.
    func nominalBandwidth(deviation: Double) -> Double {
        modulation == .fsk ? 2 * deviation + symbolRate : 2 * symbolRate
    }

    /// Frame bits for one payload: preamble, sync, payload, CRC.
    static func frameBits(preamble: Int, sync: [UInt8], payload: [UInt8], crc: CRCParameters?) -> [Bool] {
        var bits: [Bool] = (0..<preamble).map { $0 % 2 == 0 }
        for byte in sync + payload {
            for i in 0..<8 { bits.append((byte >> UInt8(7 - i)) & 1 == 1) }
        }
        if let crc { bits += crc.bits(of: crc.compute(payload)) }
        return bits
    }
}

/// Packet truth, alongside the per-copy `BurstTruth` (whose `bits` hold
/// each copy's frame bits).
public struct PacketTruth: Codable, Sendable, Equatable {
    public var modulation: PacketSpec.Modulation
    public var lineCode: PacketSpec.LineCode
    /// Chips per second.
    public var symbolRate: Double
    /// Frame bits per second (chip rate / chips per bit).
    public var bitRate: Double
    public var deviationHz: Double?
    public var askDepth: Double?
    public var preambleBits: Int
    /// Sync word as lowercase hex, empty for none.
    public var syncWord: String
    public var crc: String?
    public var repeats: Int
    public var repeatGap: Double
    public var packetInterval: Double
}

extension PacketSpec: EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter {
        let code = lineCode ?? .nrz
        let preamble = preambleBits ?? 16
        let copies = repeats ?? 1
        let deviation = deviationHz ?? symbolRate
        let depth = askDepth ?? 0.5
        guard symbolRate > 0, preamble >= 0, copies >= 1, (0...1).contains(depth), deviation > 0 else {
            throw SynthError.invalidEmitter(id: id, reason: "packets need a positive symbol rate and deviation, a preamble of 0 or more bits, at least one copy and an ASK depth of 0 to 1")
        }
        guard symbolRate * 4 <= context.sampleRate else {
            throw SynthError.invalidEmitter(id: id, reason: "the sample rate must be at least 4 times the symbol rate")
        }
        guard let sync = LoRaSpec.bytes(fromHex: syncWord ?? "2DD4") else {
            throw SynthError.invalidEmitter(id: id, reason: "the sync word must be hex")
        }
        var crcParameters: CRCParameters?
        if let crc {
            guard let preset = CRCParameters.preset(named: crc) else {
                throw SynthError.invalidEmitter(id: id, reason: "unknown CRC \(crc); use one of " + CRCParameters.presets.map(\.name).joined(separator: ", "))
            }
            crcParameters = preset
        }
        var fixedPayloads: [[UInt8]]?
        if let payloads {
            guard !payloads.isEmpty else {
                throw SynthError.invalidEmitter(id: id, reason: "payloads is empty; leave it out for random payloads")
            }
            fixedPayloads = try payloads.map { hex in
                guard let bytes = LoRaSpec.bytes(fromHex: hex), !bytes.isEmpty else {
                    throw SynthError.invalidEmitter(id: id, reason: "each payload must be at least one byte of hex")
                }
                return bytes
            }
        }
        let randomLength = payloadBytes ?? 8
        guard fixedPayloads != nil || randomLength >= 1 else {
            throw SynthError.invalidEmitter(id: id, reason: "random payloads need at least one byte")
        }

        let bandwidth = nominalBandwidth(deviation: deviation)
        try context.requireInBand(id: id, lowerOffsetHz: offsetHz - bandwidth / 2, upperOffsetHz: offsetHz + bandwidth / 2)
        let (amplitude, power) = try context.resolve(level, id: id)
        let interval = try context.activeInterval(id: id, start: startTime, end: endTime)
        let chip = 1 / symbolRate
        let gap = repeatGap ?? 10 * chip

        func payload(_ k: Int) -> [UInt8] {
            if let fixedPayloads { return fixedPayloads[k % fixedPayloads.count] }
            return (0..<randomLength).map { _ in UInt8(truncatingIfNeeded: random.next()) }
        }

        var bursts: [BurstTruth] = []
        var copiesToRender: [PacketRenderer.Copy] = []
        let first = firstPacketTime ?? interval.start
        var k = 0
        var start = first
        while start < interval.end {
            let bytes = payload(k)
            let bits = Self.frameBits(preamble: preamble, sync: sync, payload: bytes, crc: crcParameters)
            let chips = bits.flatMap { code.chips($0) }
            let copyDuration = Double(chips.count) * chip
            let total = Double(copies) * copyDuration + Double(copies - 1) * gap
            guard packetInterval > total else {
                throw SynthError.invalidEmitter(id: id, reason: String(format: "%d copies of %.6f s do not fit in a %.6f s packet interval", copies, copyDuration, packetInterval))
            }
            guard start + total <= interval.end else { break }
            if start >= interval.start {
                for c in 0..<copies {
                    let copyStart = start + Double(c) * (copyDuration + gap)
                    var burst = BurstTruth(index: bursts.count, start: copyStart, duration: copyDuration,
                                           startSample: copyStart * context.sampleRate, payloadSymbols: [])
                    burst.bits = bits.map { $0 ? "1" : "0" }.joined()
                    burst.payloadHex = bytes.map { String(format: "%02x", $0) }.joined()
                    burst.packetIndex = k
                    burst.copyIndex = c
                    bursts.append(burst)
                    copiesToRender.append(PacketRenderer.copy(start: copyStart, chips: chips, chip: chip, modulation: modulation, deviation: deviation))
                }
            }
            k += 1
            start = first + Double(k) * packetInterval
        }

        var truth = EmitterTruth(
            id: id, label: label ?? "Packet", kind: .packet, family: .burst,
            carrierHz: context.centerFrequencyHz + offsetHz, carrierOffsetHz: offsetHz, bandwidthHz: bandwidth,
            powerDBFS: power, snrDB: context.snrDB(powerDBFS: power),
            startTime: interval.start, endTime: interval.end
        )
        truth.packet = PacketTruth(
            modulation: modulation, lineCode: code, symbolRate: symbolRate, bitRate: symbolRate / Double(code.chipsPerBit),
            deviationHz: modulation == .fsk ? deviation : nil, askDepth: modulation == .ask ? depth : nil,
            preambleBits: preamble, syncWord: sync.map { String(format: "%02x", $0) }.joined(),
            crc: crcParameters?.name, repeats: copies, repeatGap: gap, packetInterval: packetInterval
        )
        truth.bursts = bursts
        let renderer = PacketRenderer(sampleRate: context.sampleRate, offsetHz: offsetHz, amplitude: amplitude,
                                      modulation: modulation, deviation: deviation, depth: depth, chip: chip, copies: copiesToRender)
        return PlannedEmitter(truth: truth, renderer: renderer)
    }
}

struct PacketRenderer: EmitterRenderer {
    struct Copy: Sendable {
        let start: Double
        let end: Double
        let chips: [Bool]
        /// Phase in cycles at the start of each chip (FSK), for continuity.
        let phases: [Double]
    }

    let sampleRate: Double
    let offsetHz: Double
    let amplitude: Double
    let modulation: PacketSpec.Modulation
    let deviation: Double
    let depth: Double
    let chip: Double
    let copies: [Copy]

    static func copy(start: Double, chips: [Bool], chip: Double, modulation: PacketSpec.Modulation, deviation: Double) -> Copy {
        var phases: [Double] = []
        if modulation == .fsk {
            phases.reserveCapacity(chips.count)
            var phase = 0.0
            for c in chips {
                phases.append(phase)
                phase = Phase.fraction(phase + (c ? deviation : -deviation) * chip)
            }
        }
        return Copy(start: start, end: start + Double(chips.count) * chip, chips: chips, phases: phases)
    }

    func add(startSample: Int, re: inout [Double], im: inout [Double]) {
        let blockStart = Double(startSample) / sampleRate
        let blockEnd = Double(startSample + re.count) / sampleRate
        for copy in copies where copy.end > blockStart && copy.start < blockEnd {
            let first = max(startSample, Int((copy.start * sampleRate - 1e-6).rounded(.up)))
            let last = min(startSample + re.count, Int((copy.end * sampleRate - 1e-6).rounded(.up)))
            guard first < last else { continue }
            for sample in first..<last {
                let t = Double(sample) / sampleRate
                let position = (t - copy.start) / chip
                let index = min(copy.chips.count - 1, max(0, Int((position + 1e-9).rounded(.down))))
                let on = copy.chips[index]
                let carrier = Phase.fraction(offsetHz * Double(sample) / sampleRate)
                switch modulation {
                case .ook:
                    if on { Phase.add(amplitude: amplitude, cycles: carrier, at: sample - startSample, re: &re, im: &im) }
                case .ask:
                    Phase.add(amplitude: amplitude * (on ? 1 : 1 - depth), cycles: carrier, at: sample - startSample, re: &re, im: &im)
                case .bpsk:
                    Phase.add(amplitude: amplitude, cycles: carrier + (on ? 0 : 0.5), at: sample - startSample, re: &re, im: &im)
                case .fsk:
                    let tau = max(0, t - (copy.start + Double(index) * chip))
                    let cycles = carrier + copy.phases[index] + (on ? deviation : -deviation) * tau
                    Phase.add(amplitude: amplitude, cycles: cycles, at: sample - startSample, re: &re, im: &im)
                }
            }
        }
    }
}
