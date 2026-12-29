// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import SIGINTMeasure

/// Turns display history, live or read from a saved file, into the numbers
/// the burst finder works on.
public enum HistoryBursts {
    /// One grid per stretch of lines made with the same settings. Times
    /// come from the sample count, because the wall-clock time is stamped
    /// when the screen takes a line. They are seconds after the first line
    /// of `lines`, by its wall clock, so stretches share one clock.
    public static func grids(_ lines: [HistoryLine]) -> [WaterfallGrid] {
        guard let origin = lines.first?.time else { return [] }
        var grids: [WaterfallGrid] = []
        var run: [HistoryLine] = []
        func close() {
            defer { run = [] }
            guard let first = run.first, let center = first.centerFrequency, first.sampleRate > 0, !first.levels.isEmpty else { return }
            let columns = first.levels.count
            var levels: [Float] = [], times: [Double] = []
            levels.reserveCapacity(columns * run.count)
            for line in run {
                for byte in line.levels { levels.append(DisplayHistory.level(byte: byte)) }
                times.append(first.time - origin + Double(line.sampleIndex - first.sampleIndex) / first.sampleRate)
            }
            let width = first.sampleRate / Double(columns)
            grids.append(WaterfallGrid(levels: levels, columns: columns, times: times,
                                       firstFrequency: center - first.sampleRate / 2 + width / 2, columnWidth: width))
        }
        for line in lines {
            if let last = run.last, last.segment != line.segment || last.session != line.session || last.channel != line.channel
                || last.levels.count != line.levels.count || last.centerFrequency != line.centerFrequency || line.sampleIndex <= last.sampleIndex {
                close()
            }
            run.append(line)
        }
        close()
        return grids
    }

    public static func schedule(_ lines: [HistoryLine], finder: BurstFinder = BurstFinder()) -> BurstSchedule {
        var blocks: [BurstBlock] = []
        for grid in grids(lines) { blocks += finder.blocks(in: grid) }
        return BurstSchedule(blocks: blocks)
    }
}
