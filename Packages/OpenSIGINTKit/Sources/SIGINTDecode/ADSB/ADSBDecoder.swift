// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// ADS-B and the other Mode S replies aircraft send on 1090 MHz, all of them
/// sent in the clear. One message per frame; `AircraftTracker` puts the
/// frames of each aircraft together.
public struct ADSBDecoder: SignalDecoder {
    public static let id = "adsb"
    public static let frequencyHz = 1_090e6
    /// The band given to the decoder.
    public static let band = 1_089e6 ... 1_091e6

    public let descriptor = DecoderDescriptor(
        id: Self.id, name: "ADS-B", modes: ["adsb"], minimumSampleRate: DSP_MODES_MINIMUM_RATE,
        summary: "Aircraft: flight, position, altitude and speed, from ADS-B and Mode S on 1090 MHz",
        allowedBands: [Self.band], allowedBandsName: "1089-1091 MHz"
    )

    private let memory = AddressMemory()

    public init() {}

    /// Most frames read from one input: far above what the channel can carry in a second.
    private static let framesPerSecond = 10_000.0

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        let block = input.block
        guard let center = block.centerFrequency, block.count > 0 else { return [] }
        let duration = Double(block.count) / block.sampleRate
        let start = input.startTime ?? 0
        let known = memory.addresses(at: start)
        var frames = [dsp_modes_frame](repeating: dsp_modes_frame(), count: Int(duration * Self.framesPerSecond) + 100)
        let count = block.samples.withUnsafeBufferPointer { iq in
            known.withUnsafeBufferPointer { known in
                frames.withUnsafeMutableBufferPointer { out in
                    dsp_modes_find(iq.baseAddress, block.count, block.sampleRate, known.baseAddress, known.count, out.baseAddress, out.count, nil)
                }
            }
        }
        // 1090 MHz should be at 0 Hz; a megahertz-wide pulse does not mind being a little off.
        guard abs(center - Self.frequencyHz) < 500e3 else { return [] }
        var messages: [DecodedMessage] = []
        messages.reserveCapacity(count)
        for found in frames.prefix(count) {
            let bytes = withUnsafeBytes(of: found.bytes) { Array($0.prefix(Int(found.length))) }
            guard let frame = ModeSFrame(bytes: bytes) else { continue }
            let offset = found.start / block.sampleRate
            // Addresses hidden in the parity prove nothing new, and neither does a repaired frame.
            if [11, 17, 18].contains(frame.format), found.corrected == 0 { memory.heard(found.address, at: start + offset) }
            var fields = ["raw": frame.hex, "address": Self.hex(found.address)]
            if found.corrected > 0 { fields["corrected"] = "1" }
            fields["powerDBFS"] = String(format: "%.1f", 10 * log10(Double(max(found.signal_power, 1e-20))))
            let snr = 10 * log10(Double(max(found.signal_power, 1e-20) / found.noise_power))
            messages.append(DecodedMessage(decoderID: Self.id, timeOffset: offset, frequencyHz: Self.frequencyHz, snrDB: snr,
                                           text: frame.summary, fields: fields))
        }
        return messages
    }

    static func hex(_ address: UInt32) -> String {
        let text = String(address, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 6 - text.count)) + text
    }
}

/// Addresses heard lately, kept from one stretch of signal to the next:
/// most replies can only be checked against them.
private final class AddressMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var lastHeard: [UInt32: Double] = [:]
    /// Seconds an address stays known.
    private static let life = 60.0

    func addresses(at time: Double) -> [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        // Another recording, or one that was wound back, starts afresh too.
        lastHeard = lastHeard.filter { abs(time - $0.value) < Self.life }
        return Array(lastHeard.keys)
    }

    func heard(_ address: UInt32, at time: Double) {
        lock.lock()
        defer { lock.unlock() }
        lastHeard[address] = time
    }
}

extension ModeSFrame {
    /// One line for the message log.
    public var summary: String {
        let who = ADSBDecoder.hex(address)
        func feet(_ n: Int?) -> String { n.map { "\($0) ft" } ?? "altitude unknown" }
        switch content {
        case let .flight(name, category): return "\(who): flight \(name)" + (category.map { ", \($0.lowercased())" } ?? "")
        case let .position(p, altitude, gps, _, _):
            return "\(who): position, half of a pair (\(p.odd ? "odd" : "even")), " + (p.onGround ? "on the ground" : feet(altitude) + (gps ? " by GPS" : ""))
        case let .velocity(v):
            let speed = v.knots.map { "\(Int($0.rounded())) knots" + (v.kind == .ground ? " over the ground" : " through the air") }
            let direction = v.direction.map { "direction \(Int($0.rounded()))°" }
            let climb = v.verticalRate.map { "\(Int(abs($0))) ft/min \($0 < 0 ? "down" : "up")" }
            return "\(who): " + ([speed, direction, climb].compactMap { $0 }.joined(separator: ", "))
        case let .squawk(code): return "\(who): squawk \(code)"
        case let .altitude(altitude): return "\(who): \(feet(altitude))"
        case .presence: return "\(who): heard"
        }
    }
}
