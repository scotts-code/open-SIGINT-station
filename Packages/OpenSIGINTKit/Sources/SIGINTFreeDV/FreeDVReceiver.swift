// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CFreeDV
import Foundation

/// The two versions of RADE, FreeDV's way of sending voice. Neither can read
/// the other.
public enum FreeDVVersion: Int, CaseIterable, Sendable {
    /// 1500 Hz wide, up to FreeDV 2.
    case v1 = 1
    /// 820 Hz wide, with the call sign sent all through; from FreeDV 3.
    case v2 = 2
}

/// One RADE receiver, tuned to one place in the channel. Not thread-safe.
final class FreeDVReceiver {
    static let inputRate = Double(OSS_FREEDV_INPUT_RATE)
    static let speechRate = Double(OSS_FREEDV_SPEECH_RATE)
    /// Where the library expects the middle of the signal, Hz.
    static let nominalCenterHz = 1_500.0

    struct Step {
        var synced = false
        var ended = false
        var snrDB = 0.0
        var offsetHz = 0.0
        var speech: [Float] = []
        var text: String?
    }

    let version: FreeDVVersion
    /// The middle of the signal it is tuned to, Hz from 0 Hz of its input.
    let centerHz: Double
    private let models: FreeDVModels
    private let handle: OpaquePointer
    private var waiting: [Float] = []
    private var phase = 0.0
    private var speech = [Float](repeating: 0, count: Int(OSS_FREEDV_MAX_SPEECH))

    init?(version: FreeDVVersion, centerHz: Double, models: FreeDVModels) {
        guard let handle = oss_freedv_rx_open(models.handle, Int32(version.rawValue)) else { return nil }
        self.version = version
        self.centerHz = centerHz
        self.models = models
        self.handle = handle
    }

    deinit { oss_freedv_rx_close(handle) }

    /// Takes interleaved I and Q at 8 kHz, any amount, and calls `each` after
    /// every piece the receiver works on (20 ms, or 120 ms for V1).
    func process(_ iq: [Float], each: (Step) -> Void) {
        append(iq)
        var used = 0
        while true {
            let count = 2 * Int(oss_freedv_rx_needed(handle))
            guard count > 0, waiting.count - used >= count else { break }
            let result = waiting.withUnsafeBufferPointer { samples in
                speech.withUnsafeMutableBufferPointer { oss_freedv_rx_process(handle, samples.baseAddress! + used, $0.baseAddress!) }
            }
            used += count
            var step = Step(synced: result.synced, ended: result.ended, snrDB: Double(result.snr_db), offsetHz: Double(result.offset_hz))
            if result.speech_count > 0 { step.speech = Array(speech.prefix(Int(result.speech_count))) }
            step.text = Self.text(result)
            each(step)
        }
        waiting.removeFirst(used)
    }

    /// Moves the signal to where the library looks for it.
    private func append(_ iq: [Float]) {
        let turn = -2 * Double.pi * (centerHz - Self.nominalCenterHz) / Self.inputRate
        waiting.reserveCapacity(waiting.count + iq.count)
        for k in 0 ..< iq.count / 2 {
            let c = Float(cos(phase)), s = Float(sin(phase))
            let i = iq[2 * k], q = iq[2 * k + 1]
            waiting.append(i * c - q * s)
            waiting.append(i * s + q * c)
            phase += turn
            if abs(phase) > 2 * .pi { phase.formTruncatingRemainder(dividingBy: 2 * .pi) }
        }
    }

    /// The call sign, which came over the air: letters, digits and strokes only.
    private static func text(_ result: oss_freedv_result) -> String? {
        let bytes = withUnsafeBytes(of: result.text) { Array($0.prefix { $0 != 0 }) }
        let text = String(decoding: bytes.filter { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || $0 == 47 }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }
}
