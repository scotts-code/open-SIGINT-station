// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources

/// Writes a live recording on its own thread, so a disk that pauses holds
/// up neither the stream nor the display. Blocks wait in memory up to
/// `limit` samples; past that they are left out, which the recorder notes
/// as a gap, and recording carries on once the disk catches up.
///
/// `append`, `settingsChanged` and the finishing calls come from one caller
/// at a time (the engine's write lock).
final class RecordingQueue: @unchecked Sendable {
    /// Blocks hold interleaved 32-bit floats.
    static let bytesPerSample = 8

    let channel: Int
    let sampleRate: Double
    let limit: Int

    /// Internal so tests can pause it, as a sleeping disk does.
    let queue = DispatchQueue(label: "open-SIGINT-station.recording", qos: .userInitiated)
    /// Only touched on `queue`.
    private let recorder: IQRecorder
    private let policy: PrivacyPolicy
    /// The last center found recordable.
    private var allowedCenter: Double?

    private let lock = NSLock()
    private var waitingSamples = 0
    private var acceptedSamples: Int
    private var skippedSamples = 0
    private var failure: Error?

    init(recorder: IQRecorder, limit: Int) {
        self.recorder = recorder
        self.limit = limit
        channel = recorder.channel
        policy = recorder.context.policy
        sampleRate = recorder.context.settings.sampleRate
        acceptedSamples = recorder.samplesWritten
    }

    var waiting: Int { lock.withLock { waitingSamples } }
    var skipped: Int { lock.withLock { skippedSamples } }
    /// Seconds taken in, written or about to be.
    var duration: Double { Double(lock.withLock { acceptedSamples }) / sampleRate }

    /// Why the recording must end at a new center: a private band. The
    /// recorder refuses it as well, but only once the disk has caught up.
    func refusal(center: Double?) -> String? {
        guard let center, center != allowedCenter else { return nil }
        do {
            try policy.requireRecordable(centerFrequency: center, sampleRate: sampleRate)
            allowedCenter = center
            return nil
        } catch {
            return "Recording stopped: \(error.localizedDescription)"
        }
    }

    /// Hands over a block. Returns a message when writing has failed: the
    /// recording is over then, and its file closed.
    func append(_ block: IQBlock) -> String? {
        let (failed, take) = lock.withLock { () -> (Error?, Bool) in
            if let failure { return (failure, false) }
            guard block.channel == channel, block.sampleRate == sampleRate else { return (nil, false) }
            // An empty queue takes any block, however long.
            guard waitingSamples == 0 || waitingSamples + block.count <= limit else {
                skippedSamples += block.count
                return (nil, false)
            }
            waitingSamples += block.count
            acceptedSamples += block.count
            return (nil, true)
        }
        if let failed { return "Recording stopped: \(failed.localizedDescription)" }
        guard take else { return nil }
        queue.async { [self] in
            perform { _ = try recorder.append(block) }
            lock.withLock { waitingSamples -= block.count }
        }
        return nil
    }

    /// Settings that apply from the next block on. The sample rate must be
    /// the recording's.
    func settingsChanged(_ settings: ReceiverSettings, antenna: AntennaProfile?) {
        queue.async { [self] in perform { _ = try recorder.settingsChanged(settings, antenna: .some(antenna)) } }
    }

    /// Writes what is waiting and closes the file.
    func finish() throws {
        try queue.sync {
            if let failure = lock.withLock({ failure }) { throw failure }
            _ = try recorder.finish()
        }
    }

    /// The same without waiting for it; `done` runs once the file is closed.
    func finishLater(done: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            perform { _ = try recorder.finish() }
            done()
        }
    }

    /// Waits for everything handed over so far.
    func waitUntilWritten() { queue.sync {} }

    private func perform(_ work: () throws -> Void) {
        guard lock.withLock({ failure == nil }) else { return }
        do {
            try work()
        } catch {
            // Close the file with its metadata if that is still possible, so
            // what was written before the error can be opened.
            _ = try? recorder.finish()
            lock.withLock { failure = error }
        }
    }
}
