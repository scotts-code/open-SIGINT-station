// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(AVFoundation) && canImport(Observation)
import Foundation
import Observation
import SIGINTAudio

/// Plays a captured signal's audio (`CapturedAudio`) on the speakers,
/// beside whatever Listen is playing live: it has its own output, so the
/// live receiver keeps running.
@MainActor
@Observable
public final class CapturedSignalPlayer {
    public private(set) var isPlaying = false
    /// 0 to 1 through the clip.
    public private(set) var progress = 0.0
    @ObservationIgnored private var output: SpeakerOutput?
    @ObservationIgnored private var task: Task<Void, Never>?

    public init() {}

    /// Plays `clip` from the start, stopping any clip already playing.
    public func play(_ clip: CapturedAudio, volume: Float = 0.5) {
        stop()
        guard !clip.audio.isEmpty, !clip.blocked else { return }
        let buffer = AudioRingBuffer(capacity: Int(clip.audioRate), startLevel: Int(clip.audioRate * 0.1),
                                     maxLevel: Int(clip.audioRate * 0.5))
        let speaker = SpeakerOutput(sampleRate: clip.audioRate, buffer: buffer)
        speaker.gain = volume
        do { try speaker.start() } catch { return }
        output = speaker
        isPlaying = true
        progress = 0
        // A little silence at the end, so even a very short clip reaches
        // the level where the output starts playing.
        let audio = clip.audio + [Float](repeating: 0, count: Int(clip.audioRate * 0.15))
        let chunk = Int(clip.audioRate * 0.05)
        task = Task { [weak self] in
            var position = 0
            while position < audio.count, !Task.isCancelled {
                // Keep about a quarter second queued.
                while position < audio.count, buffer.level < Int(clip.audioRate * 0.25) {
                    let end = min(position + chunk, audio.count)
                    buffer.write(Array(audio[position ..< end]))
                    position = end
                }
                self?.progress = Double(position) / Double(audio.count)
                try? await Task.sleep(for: .milliseconds(40))
            }
            // Let the last of it play out.
            while buffer.level > 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
            if !Task.isCancelled { self?.stop() }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        output?.stop()
        output = nil
        isPlaying = false
    }
}
#endif
