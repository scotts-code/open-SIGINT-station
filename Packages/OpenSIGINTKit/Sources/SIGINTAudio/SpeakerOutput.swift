// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(AVFoundation)
import AVFoundation

/// Plays sound on the system's default output device: everything in a mixer,
/// in stereo, or one queue of mono sound.
public final class SpeakerOutput: @unchecked Sendable {
    private enum Content {
        case mixer(SoundMixer)
        case queue(AudioRingBuffer)
    }

    public let sampleRate: Double
    private let content: Content
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let lock = NSLock()
    private var gainValue: Float = 0.5

    /// Plays what the mixer's inputs send, each at its own gain.
    public init(mixer: SoundMixer) {
        sampleRate = mixer.sampleRate
        content = .mixer(mixer)
    }

    /// Plays one queue, at `gain`.
    public init(sampleRate: Double = 48_000, buffer: AudioRingBuffer) {
        self.sampleRate = sampleRate
        content = .queue(buffer)
    }

    /// Linear volume of a single queue, 0 is silent.
    public var gain: Float {
        get { lock.withLock { gainValue } }
        set { lock.withLock { gainValue = max(0, newValue) } }
    }

    public var isRunning: Bool { engine.isRunning }

    public func start() throws {
        guard source == nil else {
            if !engine.isRunning { try engine.start() }
            return
        }
        let node: AVAudioSourceNode
        let format: AVAudioFormat
        switch content {
        case .mixer(let mixer):
            // Left and right in a buffer each (the standard format).
            guard let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
            format = stereo
            node = AVAudioSourceNode(format: stereo) { _, _, frameCount, audioBufferList -> OSStatus in
                let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
                guard buffers.count >= 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                      let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                mixer.render(left: left, right: right, frames: Int(frameCount))
                return noErr
            }
        case .queue(let buffer):
            guard let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
            format = mono
            node = AVAudioSourceNode(format: mono) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
                let gain = self?.gain ?? 0
                let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
                for audio in buffers {
                    guard let data = audio.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    buffer.read(into: data, frames: Int(frameCount), gain: gain)
                }
                return noErr
            }
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        source = node
        try engine.start()
    }

    /// Stops playing. A queue is emptied; a mixer's inputs belong to whoever
    /// fills them.
    public func stop() {
        engine.stop()
        if case .queue(let buffer) = content { buffer.removeAll() }
    }
}
#endif
