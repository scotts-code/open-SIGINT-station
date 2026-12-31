// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Demodulates a captured stretch of I/Q (an inspector's box, a saved
/// region) to audio in one go, for playing it back, and reads its CTCSS
/// tone on narrowband FM. The privacy policy applies as it does live:
/// a blocked band gives silence.
public struct CapturedAudio: Sendable {
    public var audio: [Float]
    public var audioRate: Double
    /// The CTCSS tone, when the mode is NFM and the reader was sure of it.
    public var tone: Double?
    /// The band is one where listening is blocked.
    public var blocked: Bool

    public var seconds: Double { Double(audio.count) / audioRate }

    public static func demodulate(samples: [Float], sampleRate: Double, centerFrequency: Double?,
                                  settings: DemodSettings, audioRate: Double = 48_000,
                                  policy: PrivacyPolicy = .usDefault) -> CapturedAudio {
        let demod = AudioDemodulator(settings: settings, audioRate: audioRate, policy: policy)
        let reader = settings.mode == .nfm ? CTCSSReader(inputRate: audioRate) : nil
        var audio: [Float] = []
        var tone: Double?
        let count = samples.count / 2
        let block = 16_384
        var start = 0
        while start < count {
            let end = min(start + block, count)
            let iq = IQBlock(samples: Array(samples[(2 * start) ..< (2 * end)]), sampleRate: sampleRate,
                             centerFrequency: centerFrequency, startIndex: start)
            let out = demod.process(iq)
            audio += out
            // A tone heard anywhere in the clip counts (the tail after the
            // voice is often where it is clearest).
            if let reader, let heard = reader.process(out) { tone = heard }
            start = end
        }
        return CapturedAudio(audio: audio, audioRate: audioRate, tone: tone, blocked: demod.isBlocked)
    }
}
