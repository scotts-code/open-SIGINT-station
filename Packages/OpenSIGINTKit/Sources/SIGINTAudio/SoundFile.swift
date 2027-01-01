// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Writes sound to a WAV file on a queue of its own, so that a slow drive
/// never holds up the sound.
final class SoundFile: @unchecked Sendable {
    /// Most sound kept for a drive that doesn't keep up, seconds.
    static let maximumWait = 60.0

    private let writer: WAVWriter
    private let queue = DispatchQueue(label: "Sound file", qos: .utility)
    private let lock = NSLock()
    private var taken = 0
    private var waiting = 0
    private var failure: String?
    private let maximumWaiting: Int

    /// Makes the file at once, so that a folder that can't be written shows.
    init(url: URL, sampleRate: Int, maximumWait: Double = SoundFile.maximumWait) throws {
        writer = try WAVWriter(url: url, sampleRate: sampleRate)
        maximumWaiting = Int(maximumWait * Double(sampleRate))
    }

    /// Seconds taken in.
    var duration: Double { lock.withLock { Double(taken) / Double(writer.sampleRate) } }

    /// Why writing stopped, if it did.
    var problem: String? { lock.withLock { failure } }

    /// Takes samples to write. Returns at once.
    func append(_ samples: [Float]) {
        let take = lock.withLock { () -> Bool in
            guard failure == nil else { return false }
            guard waiting + samples.count <= maximumWaiting else {
                failure = "the drive can't keep up."
                // What was taken so far is a complete file.
                queue.async { [self] in try? writer.finish() }
                return false
            }
            waiting += samples.count
            taken += samples.count
            return true
        }
        guard take else { return }
        queue.async { [self] in
            do {
                try writer.append(samples)
            } catch {
                lock.withLock { failure = failure ?? error.localizedDescription }
                try? writer.finish()
            }
            lock.withLock { waiting -= samples.count }
        }
    }

    /// Writes what waits and closes the file.
    func finish() throws { try queue.sync { try writer.finish() } }
}
