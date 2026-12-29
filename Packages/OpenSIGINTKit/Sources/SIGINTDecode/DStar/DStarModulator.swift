// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A D-STAR DV transmission as complex baseband (GMSK, 4800 bit/s,
/// BT = 0.5), to make test signals. open-SIGINT-station never transmits.
public enum DStarModulator {
    /// The bits of a whole transmission. The voice fields hold filler
    /// bits, not speech.
    /// - Parameters:
    ///   - message: up to 20 characters, sent as slow data.
    ///   - data: sent as slow data, 5 bytes a block, after the message.
    ///   - repeatsMessage: send the message in every superframe, not only the first.
    ///   - repeatsHeader: also send the header as slow data, in every superframe after the message.
    static func bits(header: DStarHeader, message: String? = nil, data payload: [UInt8] = [], superframes: Int = 3,
                     repeatsMessage: Bool = false, repeatsHeader: Bool = true) -> [UInt8] {
        var out = [UInt8]()
        for i in 0 ..< 40 { out.append(UInt8(1 - i % 2)) }  // the rest of the 64 alternating bits is in headerSync
        out += DStarCodec.headerSync
        out += DStarCodec.encodeHeader(header)
        var voice: UInt32 = 0x1234_5678
        var left = payload[...]
        for superframe in 0 ..< superframes {
            var blocks: [[UInt8]] = []
            if superframe == 0 || repeatsMessage, let message {
                blocks = DStarCodec.messageBlocks(message)
            } else if !left.isEmpty {
                while !left.isEmpty, blocks.count < 10 {
                    let part = Array(left.prefix(5))
                    left = left.dropFirst(5)
                    blocks.append(DStarCodec.block(type: 0x30, part))
                }
            } else if repeatsHeader {
                blocks = DStarCodec.headerBlocks(header)
            }
            while blocks.count < 10 { blocks.append([UInt8](repeating: DStarCodec.filler, count: DStarCodec.blockBytes)) }
            let data = blocks.flatMap { DStarCodec.unpack($0) }
            for frame in 0 ..< DStarCodec.framesPerSuperframe {
                for _ in 0 ..< DStarCodec.voiceBits {
                    voice = voice &* 1_664_525 &+ 1_013_904_223
                    out.append(UInt8(voice >> 31))
                }
                if frame == 0 {
                    out += DStarCodec.dataSync
                } else {
                    let at = (frame - 1) * DStarCodec.dataBits
                    for i in 0 ..< DStarCodec.dataBits { out.append(data[at + i] ^ DStarCodec.dataScrambler[i]) }
                }
            }
        }
        return out + DStarCodec.endPattern
    }

    /// Interleaved IQ of one transmission starting `startTime` seconds into
    /// a buffer of `duration` seconds.
    public static func waveform(header: DStarHeader, message: String? = nil, data: [UInt8] = [], superframes: Int = 3,
                                repeatsMessage: Bool = false, repeatsHeader: Bool = true,
                                offsetHz: Double = 0, sampleRate: Double, amplitude: Double = 1, startTime: Double = 0,
                                duration: Double) -> [Float] {
        let bits = bits(header: header, message: message, data: data, superframes: superframes,
                        repeatsMessage: repeatsMessage, repeatsHeader: repeatsHeader)
        let n = Int((duration * sampleRate).rounded())
        var out = [Float](repeating: 0, count: 2 * n)
        let deviation = DStarCodec.symbolRate / 4
        let c = Double.pi * (2 / log(2.0)).squareRoot() * 0.5
        func pulse(_ t: Double) -> Double { 0.5 * (erf(c * (t + 0.5)) - erf(c * (t - 0.5))) }
        let first = Int((startTime * sampleRate).rounded())
        let count = Int(Double(bits.count) * sampleRate / DStarCodec.symbolRate)
        var theta = 0.7
        for k in 0 ..< count where first + k >= 0 && first + k < n {
            let t = Double(k) * DStarCodec.symbolRate / sampleRate
            let i = Int(t)
            var level = 0.0
            for j in max(0, i - 2) ... min(bits.count - 1, i + 2) {
                level += (bits[j] == 1 ? 1 : -1) * pulse(t - Double(j) - 0.5)
            }
            theta += 2 * Double.pi * (offsetHz + level * deviation) / sampleRate
            out[2 * (first + k)] = Float(amplitude * cos(theta))
            out[2 * (first + k) + 1] = Float(amplitude * sin(theta))
        }
        return out
    }
}
