// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTStation

/// Carries HD Radio sound from the outside decoder into Listen, in place of
/// the sound the app demodulates: 44.1 kHz stereo in, 48 kHz mono out.
/// While there is not enough of it, the ordinary FM sound plays on.
final class HDRadioAudio: ListenSoundSource, @unchecked Sendable {
    static let inputRate = 44_100.0
    static let outputRate = 48_000.0
    /// Sound held before it starts playing, so small delays leave no gaps.
    static let startLevel = 19_200
    /// The most held; older sound is dropped beyond it.
    static let maximumLevel = 96_000

    private let lock = NSLock()
    private var run = 0
    private var wanted = false
    private var resampler: StreamResampler?
    private var held: [Float] = []
    private var leftover = Data()
    private var playing = false

    /// Play it in Listen (the user's choice).
    var enabled: Bool {
        get { lock.withLock { wanted } }
        set {
            lock.withLock {
                wanted = newValue
                if !newValue { playing = false }
            }
        }
    }

    /// Listen is getting HD Radio sound now.
    var isPlaying: Bool { lock.withLock { playing } }

    /// Starts over for a new decoder run; sound from earlier runs is ignored.
    func begin() -> Int {
        lock.withLock {
            run += 1
            resampler = StreamResampler(inputRate: Self.inputRate, outputRate: Self.outputRate, cutoff: 19_000)
            held = []
            leftover = Data()
            playing = false
            return run
        }
    }

    /// Adds sound from run `number`: 16-bit little-endian, left and right.
    func add(_ data: Data, run number: Int) {
        lock.withLock {
            guard number == run, let resampler else { return }
            leftover.append(data)
            let pairs = leftover.count / 4
            guard pairs > 0 else { return }
            var stereo = [Float](repeating: 0, count: 2 * pairs)
            leftover.withUnsafeBytes { bytes in
                for k in 0 ..< 2 * pairs {
                    stereo[k] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: 2 * k, as: Int16.self))) / 32_768
                }
            }
            leftover = Data(leftover.dropFirst(4 * pairs))
            let out = resampler.process(stereo)
            for k in 0 ..< out.count / 2 { held.append((out[2 * k] + out[2 * k + 1]) / 2) }
            if held.count > Self.maximumLevel { held.removeFirst(held.count - Self.startLevel) }
        }
    }

    /// The sound to play for a stretch whose ordinary sound is `analog`,
    /// fading between the two when HD Radio starts or runs out.
    func replace(_ analog: [Float]) -> [Float] {
        lock.withLock {
            guard wanted, !analog.isEmpty else { return analog }
            let count = analog.count
            let starts = !playing && held.count >= max(Self.startLevel, count)
            guard playing || starts else { return analog }
            let take = min(count, held.count)
            var out = analog
            for k in 0 ..< take {
                var share: Float = 1
                if starts { share = Float(k) / Float(count) } else if take < count { share = 1 - Float(k) / Float(take) }
                out[k] = share * held[k] + (1 - share) * analog[k]
            }
            held.removeFirst(take)
            playing = take == count
            return out
        }
    }
}
