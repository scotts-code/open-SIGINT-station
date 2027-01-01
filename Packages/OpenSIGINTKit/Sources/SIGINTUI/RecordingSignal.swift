// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation

/// The raw signal of the open recording's lines, read from its file: all of
/// it is there, whatever the IQ buffer still holds and whether that part
/// has been played or only looked at with the slider.
struct RecordingSignal: Sendable {
    var recording: SigMFRecording
    /// The source's sample indices. They go on counting when the recording
    /// starts over, so a file sample is an index modulo the length.
    var samples: Range<Int>

    /// How it is kept: as in the file.
    var storage: SampleStorage { .fitting(datatype: recording.datatype) }
    var bytes: Int { samples.count * storage.bytesPerSample }

    /// Reads it. In memory, or in a file without a name in `directory`.
    func read(inFileAt directory: URL? = nil) throws -> SampleRing? {
        try SampleRing.read(recording, samples, storage: storage, inFileAt: directory)
    }
}

extension StationController {
    /// Makes the overview along the playback slider, in the background.
    func makeOverview(of recording: SigMFRecording) {
        overviewTask?.cancel()
        overview = nil
        overviewTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) { try? RecordingOverview.make(of: recording) }
            let made = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            self?.overview = made
        }
    }

    /// Whether a line is of the recording that is open now.
    func isOfOpenRecording(_ line: HistoryLine) -> Bool {
        guard let recording = fileSource?.recording, let first = recordingSession else { return false }
        return line.session >= first && line.recorded != nil && line.sampleRate == recording.sampleRate
    }

    /// The file's part of a region, when it has more than `coverage`.
    func signalInFile(of region: WaterfallRegion, beyond coverage: IQCoverage?) -> RecordingSignal? {
        guard coverage?.state != .full, let file = recordingSignal(of: region),
              IQCoverage(region: region, buffered: file.samples).availableSeconds > coverage?.availableSeconds ?? 0 else { return nil }
        return file
    }

    /// A box's raw signal in the open recording's file, with up to `margin`
    /// seconds around it: of a very long box the newest part, as much as the
    /// IQ buffer may hold, since the tools take it into memory. Nil for a box
    /// on other lines.
    func recordingSignal(of region: WaterfallRegion, margin: Double = 0) -> RecordingSignal? {
        guard let recording = fileSource?.recording, let line = displayHistory.line(number: region.lines.upperBound),
              isOfOpenRecording(line), !region.samples.isEmpty else { return nil }
        let more = Int(margin * recording.sampleRate)
        let width = SampleStorage.fitting(datatype: recording.datatype).bytesPerSample
        let most = max(capture.maximumBytesPerTuner / width, 1)
        let whole = max(region.samples.lowerBound - more, region.samples.upperBound - most, 0) ..< region.samples.upperBound + more
        guard more > 0 else { return RecordingSignal(recording: recording, samples: whole) }
        // Not past either end of the file.
        let first = region.samples.lowerBound / recording.sampleCount * recording.sampleCount
        let last = ((region.samples.upperBound - 1) / recording.sampleCount + 1) * recording.sampleCount
        return RecordingSignal(recording: recording, samples: whole.clamped(to: first ..< last))
    }

    /// Whether a recording's signal may be written to disk again: not when
    /// any of it is in a band the privacy policy blocks.
    func mayWriteToDisk(_ signal: RecordingSignal) -> Bool {
        let metadata = signal.recording.metadata, half = signal.recording.sampleRate / 2
        let centers = metadata.captures.map { $0["core:frequency"]?.doubleValue }
        return !centers.isEmpty && centers.allSatisfy { center in
            guard let center else { return false }
            return privacyPolicy.checkRecording(lowerHz: center - half, upperHz: center + half).isAllowed
        }
    }

    /// A region's raw signal with some around it, for trying decoders: from
    /// what is in memory if that has the region, else from the file.
    func signalAround(_ region: WaterfallRegion) async -> SampleRing? {
        let held = rawSignalRing(of: region)
        if let recent = recentSignal(of: region), recent.coverage.state == .full { return recent.ring }
        // FT8 works in periods of 15 s.
        let most = 400_000_000.0 / Double(SampleStorage.float32.bytesPerSample) / max(region.sampleRate, 1)
        guard let signal = recordingSignal(of: region, margin: min(15, most / 2)) else { return held }
        return await Task.detached(priority: .userInitiated) { try? signal.read() }.value ?? held
    }
}
#endif
