// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Makes radiosonde test signals. For tests only: the app never transmits.
enum SondeModulator {
    /// A made-up RS41.
    struct RS41 {
        var serial = "T0000001"
        var place = EarthPlace(latitude: 10, longitude: 20, height: 5_000)
        var north = 3.0, east = 4.0, up = 5.0
        var encryption: UInt8 = 0
        /// 51 pieces of 16 bytes.
        var calibration = [UInt8](repeating: 0, count: 816)
        var measurements = [UInt8](repeating: 0, count: 42)

        /// The bytes as sent.
        func frame(number: Int, isLong: Bool = false) -> [UInt8] {
            func little(_ v: Int, _ count: Int) -> [UInt8] { (0 ..< count).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
            let piece = number % 51
            var status: [UInt8] = little(number, 2)
            status += serial.utf8.prefix(8)
            status += [28, 0, 0, 1, 0, encryption, 20, 0, 0, 0, 0, 7, 50]
            status.append(UInt8(piece))
            status += calibration[16 * piece ..< 16 * (piece + 1)]
            var position: [UInt8] = []
            for x in place.xyz { position += little(Int((x * 100).rounded()), 4) }
            for v in place.global(north: north, east: east, up: up) { position += little(Int((v * 100).rounded()), 2) }
            position += [9, 5, 20]
            let size = isLong ? RS41Frame.extendedBytes : RS41Frame.bytes
            var data = [UInt8](repeating: 0, count: RS41Frame.typeAt) + [isLong ? 0xF0 : 0x0F]
            func add(_ id: UInt8, _ body: [UInt8]) {
                data += [id, UInt8(body.count)] + body + little(Int(RS41Frame.checkSum(body)), 2)
            }
            add(RS41Frame.Block.status, status)
            add(RS41Frame.Block.measurements, measurements)
            add(RS41Frame.Block.position, position)
            if isLong { add(RS41Frame.Block.instruments, Array("0501000000".utf8)) }
            while size - data.count > 4 { add(RS41Frame.Block.filler, [UInt8](repeating: 0, count: min(255, size - data.count - 4))) }
            data += [UInt8](repeating: 0, count: size - data.count)
            data.replaceSubrange(0 ..< 8, with: RS41Frame.scramble([0x10, 0xB6, 0xCA, 0x11, 0x22, 0x96, 0x12, 0xF8]))
            for code in 0 ..< 2 {
                let message = stride(from: RS41Frame.typeAt + code, to: size, by: 2).map { data[$0] }
                let check = SondeReedSolomon.check(message + [UInt8](repeating: 0, count: 231 - message.count))
                data.replaceSubrange(8 + 24 * code ..< 32 + 24 * code, with: check)
            }
            return RS41Frame.scramble(data)
        }

        /// A frame's bits, with the tone change that leads in.
        func bits(number: Int, isLong: Bool = false) -> [UInt8] {
            (0 ..< 320).map { UInt8($0 % 2) } + RS41Frame.bits(of: frame(number: number, isLong: isLong))
        }
    }

    /// A made-up DFM.
    struct DFM {
        var serial: UInt64 = 1_000_001
        var latitude = 10.0, longitude = -20.0, height = 5_000.0
        var speed = 12.0, direction = 300.0, climb = 5.0
        var layout = 2
        /// Values of the thermistor and of the two references.
        var air = 9_000.0, zero = 1_000.0, span = 100_000.0

        /// Chips of a run of frames from the start of a round.
        func chips(frames: Int) -> [UInt8] {
            func place(_ long: Double, _ short: Double) -> UInt64 {
                UInt64(UInt32(bitPattern: Int32(long.rounded()))) << 16 | UInt64(UInt16(truncatingIfNeeded: Int((short * 100).rounded())))
            }
            let spots = [place(latitude * 1e7, layout == 2 ? speed : direction), place(longitude * 1e7, layout == 2 ? direction : climb),
                         place(height * 100, layout == 2 ? climb : 0)]
            func placeBlock(_ n: Int) -> DFMFrame.Block {
                let channel = n % 9, first = layout == 2 ? 2 : 1
                var value = UInt64(channel) << 20
                if channel == 0 { value = UInt64(layout) << 24 | UInt64(layout == 2 ? 0 : UInt16(speed * 100)) }
                if (first ..< first + 3).contains(channel) { value = spots[channel - first] }
                return DFMFrame.Block(channel: channel, value: value)
            }
            func sensor(_ x: Double) -> UInt64 { 2 << 20 | UInt64(x * 4) }
            return (0 ..< frames).flatMap { n -> [UInt8] in
                // Three sensors, then one of the other blocks in turn: two references, and the serial number in halves.
                let turn = n / 4 % 4
                let config: DFMFrame.Block
                switch (n % 4, turn) {
                case (0, _): config = DFMFrame.Block(channel: 0, value: sensor(air))
                case (1, _), (2, _): config = DFMFrame.Block(channel: n % 4, value: sensor(2_000))
                case (_, 0): config = DFMFrame.Block(channel: 3, value: sensor(zero))
                case (_, 1): config = DFMFrame.Block(channel: 4, value: sensor(span))
                case (_, 2): config = DFMFrame.Block(channel: 10, value: 0xC << 20 | (serial >> 16) << 4)
                default: config = DFMFrame.Block(channel: 10, value: 0xC << 20 | (serial & 0xFFFF) << 4 | 1)
                }
                return DFMFrame(config: config, places: [placeBlock(2 * n), placeBlock(2 * n + 1)]).chips
            }
        }
    }

    /// Adds bits to interleaved IQ as frequency shifts, smoothed by a
    /// Gaussian with a bandwidth of half the bit rate.
    /// - deviation: hertz; negative swaps the tones.
    static func add(_ bits: [UInt8], baud: Double, to iq: inout [Float], sampleRate: Double, start: Double, amplitude: Double,
                    offsetHz: Double = 0, deviation: Double = 2_400) {
        let sigma = (log(2.0)).squareRoot() / (2 * Double.pi * 0.5)
        // How far bit k has gone over from the one before at time t, in bits.
        func step(_ x: Double) -> Double { 0.5 * erfc(-x / (sigma * 2.0.squareRoot())) }
        let first = max(0, Int((start * sampleRate).rounded(.up)))
        let last = min(iq.count / 2, Int((start + Double(bits.count) / baud) * sampleRate))
        guard first < last else { return }
        var phase = 0.7
        for n in first ..< last {
            let t = (Double(n) / sampleRate - start) * baud
            let k = min(bits.count - 1, Int(t)), u = t - Double(k)
            func tone(_ i: Int) -> Double { bits[min(max(i, 0), bits.count - 1)] == 1 ? 1 : -1 }
            var x = tone(k)
            x += (tone(k - 1) - tone(k)) * (1 - step(u))
            x += (tone(k + 1) - tone(k)) * step(u - 1)
            phase += 2 * Double.pi * (offsetHz + deviation * x) / sampleRate
            iq[2 * n] += Float(amplitude * cos(phase))
            iq[2 * n + 1] += Float(amplitude * sin(phase))
        }
    }
}
