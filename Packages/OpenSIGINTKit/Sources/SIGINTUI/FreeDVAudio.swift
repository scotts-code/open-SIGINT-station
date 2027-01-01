// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTFreeDV
import SIGINTStation

/// Carries FreeDV speech from the decoder into Listen, in place of the sound
/// the app demodulates: 16 kHz in, 48 kHz mono out. Between transmissions it
/// gives silence, or the ordinary sideband sound when asked to.
final class FreeDVAudio: ListenSoundSource, @unchecked Sendable {
    static let outputRate = 48_000.0
    /// Sound held before it starts playing, so small delays leave no gaps:
    /// 0.3 s. V1's speech comes 0.12 s at a time.
    static let startLevel = 14_400
    /// The most held, 2 s; older sound is dropped beyond it.
    static let maximumLevel = 96_000

    private let lock = NSLock()
    private var wanted = false
    private var ordinary = false
    private var resampler: StreamResampler?
    private var held: [Float] = []
    private var playing = false
    /// The transmission is over: play what is left, however little.
    private var finished = false

    /// FreeDV is the Listen mode.
    var enabled: Bool {
        get { lock.withLock { wanted } }
        set {
            lock.withLock {
                guard newValue != wanted else { return }
                wanted = newValue
                clear()
            }
        }
    }

    /// Play the sideband sound while there is no FreeDV speech.
    var playsOrdinarySound: Bool {
        get { lock.withLock { ordinary } }
        set { lock.withLock { ordinary = newValue } }
    }

    /// Listen is getting FreeDV speech now.
    var isPlaying: Bool { lock.withLock { playing } }

    /// Forgets the speech held, for another frequency.
    func begin() { lock.withLock { clear() } }

    private func clear() {
        resampler = StreamResampler(inputRate: FreeDVDecoder.speechRate, outputRate: Self.outputRate, cutoff: 7_200)
        held = []
        playing = false
        finished = false
    }

    /// Adds 16 kHz mono speech.
    func add(_ speech: [Float]) {
        guard !speech.isEmpty else { return }
        lock.withLock {
            guard wanted, let resampler else { return }
            finished = false
            var pairs = [Float](repeating: 0, count: 2 * speech.count)
            for k in speech.indices { pairs[2 * k] = min(max(speech[k], -1), 1) }
            let out = resampler.process(pairs)
            for k in 0 ..< out.count / 2 { held.append(out[2 * k]) }
            if held.count > Self.maximumLevel { held.removeFirst(held.count - Self.startLevel) }
        }
    }

    /// The transmission ended.
    func finish() { lock.withLock { finished = true } }

    /// The sound to play for a stretch whose ordinary sound is `analog`,
    /// fading in and out when speech starts or runs out.
    func replace(_ analog: [Float]) -> [Float] {
        lock.withLock {
            guard wanted, !analog.isEmpty else { return analog }
            var out = ordinary ? analog : [Float](repeating: 0, count: analog.count)
            let count = analog.count
            let starts = !playing && (held.count >= max(Self.startLevel, count) || (finished && !held.isEmpty))
            guard playing || starts else { return out }
            let take = min(count, held.count)
            for k in 0 ..< take {
                var share: Float = 1
                if starts { share = Float(k) / Float(take) }
                if take < count { share = min(share, 1 - Float(k) / Float(take)) }
                out[k] = share * held[k] + (1 - share) * out[k]
            }
            held.removeFirst(take)
            playing = take == count
            return out
        }
    }
}
