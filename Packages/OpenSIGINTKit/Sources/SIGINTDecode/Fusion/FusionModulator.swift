// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A System Fusion transmission as complex baseband, to make test signals.
/// The voice fields hold filler bits. open-SIGINT-station never transmits.
enum FusionModulator {
    /// - Parameters:
    ///   - names: called, caller, downlink and uplink.
    ///   - frames: between the header and the terminator.
    static func bits(names: [String], call: UInt8 = 0, mode: FusionCodec.FrameInfo.Mode = .voiceAndData2, frames: Int, header: Bool = true) -> [UInt8] {
        let fields = names.map { Array($0.padding(toLength: 10, withPad: " ", startingAt: 0).utf8) }
        var filler: UInt32 = 0x1234_5678
        func frame(_ info: FusionCodec.FrameInfo, _ blocks: [[UInt8]]) -> [UInt8] {
            var payload = (0 ..< 720).map { _ in
                filler = filler &* 1_664_525 &+ 1_013_904_223
                return UInt8(filler >> 31)
            }
            for (channel, block) in blocks.enumerated() {
                var coded = FusionCodec.codeBlock(block)[...]
                for part in FusionCodec.parts(info, channel: channel) {
                    payload.replaceSubrange(part, with: coded.prefix(part.count))
                    coded = coded.dropFirst(part.count)
                }
            }
            return FusionCodec.sync + info.coded + payload
        }
        let ends = [fields[0] + fields[1], fields[2] + fields[3]]
        var out: [UInt8] = header ? frame(.init(part: .header, call: call, mode: mode), ends) : []
        for i in 0 ..< frames {
            let info = FusionCodec.FrameInfo(part: .communication, call: call, number: UInt8(i % 8), mode: mode)
            switch mode {
            case .voiceAndData2: out += frame(info, [i % 8 < 4 ? fields[i % 8] : [UInt8](repeating: 0x20, count: 10)])
            case .voiceAndData1: out += frame(info, [i % 8 < 2 ? ends[i % 8] : [UInt8](repeating: 0x20, count: 20)])
            default: out += frame(info, [])
            }
        }
        return header ? out + frame(.init(part: .terminator, call: call, mode: mode), ends) : out
    }

    private static let pulse = FourLevelModulator.pulse(edge: 0.6) { FourLevelModulator.raisedCosine($0).squareRoot() }

    /// `stepHz`: 900, or 450 for the narrow setting.
    static func waveform(bits: [UInt8], stepHz: Double = 900, offsetHz: Double = 0, sampleRate: Double, amplitude: Double = 1,
                         startTime: Double = 0, duration: Double) -> [Float] {
        FourLevelModulator.waveform(bits: bits, pulse: pulse, stepHz: stepHz, offsetHz: offsetHz, sampleRate: sampleRate, amplitude: amplitude,
                                    startTime: startTime, duration: duration)
    }
}
