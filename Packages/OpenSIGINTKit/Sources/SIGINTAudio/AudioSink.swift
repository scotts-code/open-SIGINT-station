// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Demodulated audio on its way to the speakers and the WAV file, fed from
/// the sound thread and controlled from the main actor.
public final class AudioSink: @unchecked Sendable {
    public struct Status {
        public var levelDB: Double
        public var squelchOpen: Bool
        public var recordedSeconds: Double
        public var problem: String?
    }

    public let speakerBuffer = AudioRingBuffer()
    private let lock = NSLock()
    private var writer: WAVWriter?
    private var problem: String?
    private var levelDB = -200.0
    private var open = true
    private var received = 0
    private var audible = 0

    public init() {}

    public func receive(_ samples: [Float], toSpeakers: Bool, levelDB: Double, squelchOpen: Bool) {
        if toSpeakers { speakerBuffer.write(samples) }
        let sounding = samples.reduce(into: 0) { count, sample in if sample != 0 { count += 1 } }
        lock.withLock {
            received += samples.count
            audible += sounding
            self.levelDB = levelDB
            open = squelchOpen
            guard let writer else { return }
            do {
                try writer.append(samples)
            } catch {
                self.writer = nil
                problem = "Audio recording stopped: \(error.localizedDescription)"
            }
        }
    }

    public func startFile(url: URL, sampleRate: Int) throws {
        let new = try WAVWriter(url: url, sampleRate: sampleRate)
        try lock.withLock {
            try writer?.finish()
            writer = new
            problem = nil
        }
    }

    public func stopFile() throws {
        try lock.withLock {
            defer { writer = nil }
            try writer?.finish()
        }
    }

    public func clearSpeakers() {
        speakerBuffer.removeAll()
    }

    /// Audio samples taken since launch, and how many of them were not silence.
    public func totals() -> (received: Int, audible: Int) {
        lock.withLock { (received, audible) }
    }

    public func status() -> Status {
        lock.withLock { Status(levelDB: levelDB, squelchOpen: open, recordedSeconds: writer?.duration ?? 0, problem: problem) }
    }
}
