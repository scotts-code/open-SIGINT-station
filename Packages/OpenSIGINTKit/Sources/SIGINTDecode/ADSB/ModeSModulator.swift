// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Makes Mode S test signals. For tests only: the app never transmits.
enum ModeSModulator {
    /// Adds the parity to a frame's first 4 or 11 bytes; `overlay` is mixed into it.
    static func frame(_ body: [UInt8], overlay: UInt32 = 0) -> ModeSFrame? {
        let bytes = body + [0, 0, 0]
        let check = bytes.withUnsafeBufferPointer { dsp_modes_parity($0.baseAddress, Int32(bytes.count)) } ^ overlay
        return ModeSFrame(bytes: body + [UInt8(check >> 16 & 255), UInt8(check >> 8 & 255), UInt8(check & 255)])
    }

    /// An ADS-B frame (format 17) with this 56-bit message.
    static func adsb(address: UInt32, message: UInt64) -> ModeSFrame? {
        var body: [UInt8] = [0x8D, UInt8(address >> 16 & 255), UInt8(address >> 8 & 255), UInt8(address & 255)]
        for i in 0 ..< 7 { body.append(UInt8(message >> UInt64(48 - 8 * i) & 255)) }
        return frame(body)
    }

    static func airborne(address: UInt32, position: AircraftPosition, odd: Bool, altitudeFeet: Int) -> ModeSFrame? {
        let p = CompactPositionReporting.encode(position, odd: odd)
        let n = (altitudeFeet + 1000) / 25
        let altitude = UInt64((n & 0x7F0) << 1 | 0x10 | n & 0xF)
        var message = UInt64(11) << 51 | altitude << 36
        message |= UInt64(odd ? 1 : 0) << 34 | UInt64(p.latitude) << 17 | UInt64(p.longitude)
        return adsb(address: address, message: message)
    }

    /// Adds a frame starting at `start` seconds to interleaved IQ, its pulses
    /// limited to about 2 MHz by averaging within each sample.
    static func add(_ frame: ModeSFrame, to iq: inout [Float], sampleRate: Double, start: Double, amplitude: Double, offsetHz: Double = 0,
                    phase: Double = 0) {
        var on: [(Double, Double)] = [0.0, 1.0, 3.5, 4.5].map { ($0 * 1e-6, ($0 + 0.5) * 1e-6) }
        for i in 0 ..< 8 * frame.bytes.count {
            let one = frame.bytes[i / 8] >> UInt8(7 - i % 8) & 1 == 1
            let t = (8 + Double(i) + (one ? 0 : 0.5)) * 1e-6
            on.append((t, t + 0.5e-6))
        }
        for (from, to) in on {
            let a = (start + from) * sampleRate, b = (start + to) * sampleRate
            for n in Int(a.rounded(.down)) ... Int(b.rounded(.down)) where n >= 0 && 2 * n + 1 < iq.count {
                let share = min(b, Double(n) + 1) - max(a, Double(n))
                guard share > 0 else { continue }
                let angle = phase + 2 * Double.pi * offsetHz * Double(n) / sampleRate
                iq[2 * n] += Float(amplitude * share * cos(angle))
                iq[2 * n + 1] += Float(amplitude * share * sin(angle))
            }
        }
    }
}
