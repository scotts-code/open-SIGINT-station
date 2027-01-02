// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One listener's sound on its way to the speakers and its sound file, fed
/// from the sound thread and controlled from the main actor. The file and
/// `onSound` get the sound as it was made, before volume and mute, which are
/// the gain of `input`.
public final class AudioSink: @unchecked Sendable {
    public struct Status {
        public var levelDB: Double
        /// Whether the listener carries a signal now.
        public var squelchOpen: Bool
        public var recordedSeconds: Double
        public var problem: String?
    }

    /// Its place in the mixer.
    public let input = SoundMixer.Input()
    private let lock = NSLock()
    private var file: SoundFile?
    private var listener: (@Sendable ([Float]) -> Void)?
    private var levelDB = -200.0
    private var open = true
    private var received = 0
    private var audible = 0

    public init() {}

    /// Called with each stretch of sound, 48,000 samples a second, on the
    /// sound thread: it must not wait.
    public var onSound: (@Sendable ([Float]) -> Void)? {
        get { lock.withLock { listener } }
        set { lock.withLock { listener = newValue } }
    }

    public func receive(_ samples: [Float], toSpeakers: Bool, levelDB: Double, squelchOpen: Bool) {
        if toSpeakers { input.write(samples) }
        let sounding = samples.reduce(into: 0) { count, sample in if sample != 0 { count += 1 } }
        let listener = lock.withLock {
            received += samples.count
            audible += sounding
            self.levelDB = levelDB
            open = squelchOpen
            file?.append(samples)
            return self.listener
        }
        listener?(samples)
    }

    public func startFile(url: URL, sampleRate: Int) throws {
        let new = try SoundFile(url: url, sampleRate: sampleRate)
        let old = lock.withLock {
            defer { file = new }
            return file
        }
        try old?.finish()
    }

    /// Returns once the file is complete.
    public func stopFile() throws {
        let old = lock.withLock {
            defer { file = nil }
            return file
        }
        try old?.finish()
    }

    public func clearSpeakers() {
        input.removeAll()
    }

    /// Audio samples taken since launch, and how many of them were not silence.
    public func totals() -> (received: Int, audible: Int) {
        lock.withLock { (received, audible) }
    }

    public func status() -> Status {
        lock.withLock {
            Status(levelDB: levelDB, squelchOpen: open, recordedSeconds: file?.duration ?? 0,
                   problem: file?.problem.map { "Audio recording stopped: \($0)" })
        }
    }
}
