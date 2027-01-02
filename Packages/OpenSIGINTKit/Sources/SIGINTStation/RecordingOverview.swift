// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTSources

/// A small picture of a whole recording, time along it and frequency up it,
/// from short looks at evenly spaced places of the file. Of a long recording
/// it sees only a small part, so short bursts can be missing.
public struct RecordingOverview: Sendable, Equatable {
    /// Levels in dB by frequency, highest first, each from the recording's
    /// start to its end.
    public var rows: [[Float]]
    /// How much of the recording was looked at, 0 to 1.
    public var fraction: Double

    static let fftSize = 4_096
    static let looksPerColumn = 4

    /// Nil when the recording is too short, or can't be read.
    public static func make(of recording: SigMFRecording, columns: Int = 1_000, rows: Int = 32) throws -> RecordingOverview? {
        let size = fftSize, count = recording.sampleCount
        let columns = min(columns, count / size)
        guard columns > 0, rows > 0, rows <= size, SampleConverter.canConvert(recording.datatype),
              let analyzer = SpectrumAnalyzer(size: size, window: .hann) else { return nil }
        analyzer.averaging = 1
        let reader = try SigMFSampleReader(recording: recording)
        let looks = min(looksPerColumn, count / columns / size)
        var picture = [[Float]](repeating: [Float](repeating: -.infinity, count: columns), count: rows)
        for column in 0 ..< columns {
            try Task.checkCancellation()
            let start = Int(Double(count) * Double(column) / Double(columns))
            let length = Int(Double(count) * Double(column + 1) / Double(columns)) - start
            for look in 0 ..< looks {
                let place = start + length * look / looks
                let samples = try SampleConverter.complexFloats(from: reader.readRaw(at: place, count: size), datatype: recording.datatype)
                guard samples.count == 2 * size else { return nil }
                analyzer.reset()
                analyzer.accumulate(samples)
                guard let levels = analyzer.takeLine() else { return nil }
                // The strongest of each band and of each look, so that a
                // narrow or short signal is not averaged away.
                for row in 0 ..< rows {
                    let bins = levels.count * (rows - 1 - row) / rows ..< levels.count * (rows - row) / rows
                    picture[row][column] = max(picture[row][column], levels[bins].max() ?? -.infinity)
                }
            }
        }
        return RecordingOverview(rows: picture, fraction: min(Double(columns * looks * size) / Double(count), 1))
    }

    /// Darkest and brightest level: from the quiet parts to the strongest.
    public var levels: ClosedRange<Double> {
        let all = rows.joined().filter(\.isFinite).sorted()
        guard !all.isEmpty else { return -120 ... -20 }
        let low = Double(all[all.count / 5]), high = Double(all[all.count * 998 / 1_000])
        return low - 3 ... max(high, low + 20)
    }

    /// What is said beside it.
    public var title: String {
        if fraction > 0.95 { return "Overview" }
        let percent = fraction * 100
        return "Overview: samples " + (percent < 1 ? "under 1%" : "\(Int(percent.rounded()))%") + " of the file"
    }

    public var help: String {
        "The whole recording, from its start at the left to its end at the right, with the highest frequency at the top."
            + (fraction > 0.95 ? "" : "\nIt is made from short samples spread over the file, so short bursts can be missing.")
            + "\nClick or drag to go to a moment."
    }
}
