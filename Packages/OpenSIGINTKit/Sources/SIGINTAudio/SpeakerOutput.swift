// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(AVFoundation)
import AVFoundation

/// Plays demodulated audio on the system's default output device.
public final class SpeakerOutput: @unchecked Sendable {
    public let buffer: AudioRingBuffer
    public let sampleRate: Double
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let lock = NSLock()
    private var gainValue: Float = 0.5

    public init(sampleRate: Double = 48_000, buffer: AudioRingBuffer = AudioRingBuffer()) {
        self.sampleRate = sampleRate
        self.buffer = buffer
    }

    /// Linear volume, 0 is silent.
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
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let buffer = self.buffer
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            let gain = self?.gain ?? 0
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for audio in buffers {
                guard let data = audio.mData?.assumingMemoryBound(to: Float.self) else { continue }
                buffer.read(into: data, frames: Int(frameCount), gain: gain)
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        source = node
        try engine.start()
    }

    public func stop() {
        engine.stop()
        buffer.removeAll()
    }
}
#endif
