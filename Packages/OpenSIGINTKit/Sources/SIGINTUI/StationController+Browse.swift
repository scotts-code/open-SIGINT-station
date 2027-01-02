// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation

/// The open recording while the playback slider is dragged: the waterfall
/// and the spectrum show the place the slider is at, drawn from the file.
@MainActor
final class PlaybackBrowse {
    /// Play on when let go.
    var playsOn: Bool
    /// Where the slider was picked up, in the file's samples and as a
    /// fraction of its length.
    let origin: (sample: Int, fraction: Double)
    /// Where it is now; nil until it moves.
    var target: Int?
    var released: Date?
    /// The lines from before, while `displayHistory` shows the file's.
    var saved: DisplayHistory?
    var lines: RecordingLines?
    /// What has been made so far, by the file's line numbers.
    var made: [Int: RecordingLines.Line] = [:]
    /// The newest line on screen with every bin.
    var top: (number: Int, row: WaterfallRow)?
    var work: Task<Void, Never>?
    /// How long the slider has stood still.
    var movedAt = Date()
    var failed = false

    init(playsOn: Bool, origin: (sample: Int, fraction: Double)) {
        self.playsOn = playsOn
        self.origin = origin
    }

    /// Lines in `window` still to be made: one FFT each first, a few spread
    /// over the view before the rest, then the sharp ones from the top.
    func next(in window: Range<Int>, sharpen: Bool, workers: Int) -> Batch? {
        guard let newest = window.last else { return nil }
        var step = 32
        while step >= 1 {
            var numbers: [Int] = []
            var number = newest
            while number >= window.lowerBound, numbers.count < 50 * workers {
                if made[number] == nil { numbers.append(number) }
                number -= step
            }
            if top?.number != newest, !numbers.contains(newest) { numbers.insert(newest, at: 0) }
            if !numbers.isEmpty { return Batch(numbers: numbers, sharp: false) }
            step /= 2
        }
        guard sharpen, let first = window.last(where: { made[$0]?.isSharp == false }) else { return nil }
        let each = lines.map { min(max(Int(1_500_000 / $0.samplesPerLine), 2), 16) } ?? 16
        return Batch(numbers: Array(max(first + 1 - each * workers, window.lowerBound) ..< first + 1), sharp: true)
    }

    struct Batch {
        var numbers: [Int]
        var sharp: Bool
    }

    /// Keeps what a batch made, and forgets lines far from `window`.
    func keep(_ found: [RecordingLines.Line], around window: Range<Int>) {
        for line in found {
            if line.isSharp || made[line.number]?.isSharp != true { made[line.number] = line }
            if let row = line.full { top = (line.number, row) }
            made[line.number]?.full = nil
        }
        let limit = 4 * window.count + 4_000
        guard made.count > limit else { return }
        let near = (window.lowerBound - limit / 4) ..< (window.upperBound + limit / 4)
        made = made.filter { near.contains($0.key) }
    }
}

extension StationController {
    /// Most lines drawn from the file for one view.
    static let mostDrawnLines = 12_000
    /// Longest wait, in seconds, for the picture after the slider is let go.
    static let longestBrowseWait = 0.6

    /// The playback slider was picked up. The recording is held until it is
    /// let go.
    public func beginBrowsing() {
        if let browse {
            // Picked up again before the last move was done.
            browse.released = nil
            return
        }
        guard let fileSource else { return }
        let status = fileSource.status
        browse = PlaybackBrowse(playsOn: status.isPlaying, origin: (status.position, fileProgress))
        fileSource.pause()
    }

    /// The slider is at a fraction (0 to 1) of the recording: shows that place.
    public func browse(toFraction fraction: Double) {
        guard let browse, let recording = fileSource?.recording else { return }
        let sample = Int(Double(recording.sampleCount) * min(max(fraction, 0), 1))
        guard sample != browse.target else { return }
        if browse.saved == nil { openBrowsing(browse, recording) }
        browse.target = sample
        browse.movedAt = Date()
        browse.failed = false
        showBrowsedLines()
        workOnBrowsing()
    }

    /// The slider was let go: the recording goes on from there, playing or
    /// paused as it was.
    public func endBrowsing() {
        guard let browse, let fileSource else { return }
        guard let target = browse.target else {
            self.browse = nil
            if browse.playsOn { fileSource.play() }
            return
        }
        browse.released = Date()
        fileProgress = Double(target) / Double(max(fileSource.recording.sampleCount, 1))
        workOnBrowsing()
    }

    /// Moves the recording at once (the slider's keyboard steps).
    public func movePlayback(toFraction fraction: Double) {
        beginBrowsing()
        browse(toFraction: fraction)
        endBrowsing()
    }

    /// Leaves the drag without moving the recording (it is being closed).
    func abandonBrowsing() {
        sharpening?.cancel()
        sharpening = nil
        guard let browse else { return }
        browse.work?.cancel()
        self.browse = nil
        if let saved = browse.saved {
            displayHistory = saved
            showChangedHistory(top: nil)
        }
        if browse.playsOn { fileSource?.play() }
    }

    private func openBrowsing(_ browse: PlaybackBrowse, _ recording: SigMFRecording) {
        sharpening?.cancel()
        sharpening = nil
        settleLineAnalysis()
        // Nothing found in the lines so far goes on past the move.
        beginHistorySession()
        goLive()
        resetPeaks()
        browse.saved = displayHistory
        browse.lines = RecordingLines(recording: recording, config: waterfall.lineConfig, visible: detailRangeWanted)
    }

    /// The file's lines on screen with the slider where it is.
    private func browsedWindow(_ browse: PlaybackBrowse) -> Range<Int> {
        guard let lines = browse.lines, let target = browse.target else { return 0 ..< 0 }
        let end = lines.line(endingBy: target) + 1
        // One more than fits, for the time labels.
        let count = min(linesOnScreen + 1, displayHistory.capacity, Self.mostDrawnLines)
        return max(end - count, lines.firstLine, 0) ..< max(end, lines.firstLine, 0)
    }

    /// Puts what there is of the place on screen.
    private func showBrowsedLines() {
        guard let browse, let saved = browse.saved else { return }
        let window = browsedWindow(browse)
        // Until its own line is there, each place shows the nearest one.
        var nearest = [Int?](repeating: nil, count: window.count)
        var seen: Int?
        for (i, number) in window.enumerated() {
            if browse.made[number] != nil { seen = number }
            nearest[i] = seen
        }
        seen = nil
        for (i, number) in window.enumerated().reversed() {
            if browse.made[number] != nil { seen = number }
            if let after = seen, nearest[i].map({ after - number < number - $0 }) ?? true { nearest[i] = after }
        }
        if !window.isEmpty, nearest[0] == nil { return } // Nothing yet: leave the picture.
        let count = window.count
        var shown = saved.newestFirst(limit: max(linesOnScreen + 1 - count, 0))
        shown.reverse()
        let times = drawnTimes(count, after: saved.newest)
        for (i, number) in window.enumerated() {
            if let from = nearest[i], let made = browse.made[from], let end = browse.lines?.end(ofLine: number) {
                shown.append(historyLine(made.row, end: end, time: times[i]))
            }
        }
        displayHistory = DisplayHistory(lines: shown, appendedCount: saved.appendedCount + count, capacity: saved.capacity)
        showChangedHistory(top: browse.top?.row)
    }

    /// Times for lines drawn all at once: in order, between the last line
    /// before them and now. What is shown is the recording's own time.
    private func drawnTimes(_ count: Int, after last: HistoryLine?) -> [Double] {
        let now = Date().timeIntervalSinceReferenceDate
        let start = min(last?.time ?? now - 1, now)
        return (0 ..< count).map { start + (now - start) * Double($0 + 1) / Double(count) }
    }

    private func historyLine(_ row: RecordingLines.Stored, end: Int, time: Double) -> HistoryLine {
        let index = (fileSource?.streamOffset ?? 0) + end
        let scale = coarseScale
        var line = HistoryLine(time: time, sampleIndex: index, samplesPerLine: row.bins, channel: displayedChannel, session: streamSession,
                               centerFrequency: row.centerFrequency, sampleRate: fileSource?.recording.sampleRate ?? 0, levels: row.levels,
                               floorDB: scale.floorDB, ceilingDB: scale.ceilingDB, segment: historySegment,
                               recorded: recordedTime(ofLineAt: index))
        if let span = row.detailSpan {
            let fine = detailScale ?? scale
            line.detail = HistoryDetail(span: span, levels: row.detailLevels, floorDB: fine.floorDB, ceilingDB: fine.ceilingDB)
        }
        return line
    }

    /// Makes the lines the place needs, the newest wishes first, until the
    /// picture is complete; then finishes if the slider was let go.
    private func workOnBrowsing() {
        guard let browse, browse.work == nil else { return }
        browse.work = Task { [weak self] in
            while !Task.isCancelled, let self, self.browse === browse {
                let window = self.browsedWindow(browse)
                let rested = browse.released == nil && Date().timeIntervalSince(browse.movedAt) > 0.15
                let batch = browse.failed ? nil : browse.next(in: window, sharpen: rested, workers: Self.browseWorkers)
                if let released = browse.released, batch == nil || Date().timeIntervalSince(released) > Self.longestBrowseWait {
                    browse.work = nil
                    self.finishBrowsing(browse, window)
                    return
                }
                if let batch, let lines = browse.lines {
                    let target = browse.target
                    if let found = await Self.make(batch, lines, whole: window.last, workers: Self.browseWorkers) {
                        // Abandoned meanwhile.
                        guard !Task.isCancelled, self.browse === browse else { return }
                        browse.keep(found, around: self.browsedWindow(browse))
                        // A file that ends early: those lines will not come.
                        if found.isEmpty, target == browse.target { browse.failed = true }
                        self.showBrowsedLines()
                    } else {
                        browse.failed = true
                    }
                } else if rested || browse.failed {
                    // All there. The next move starts again.
                    browse.work = nil
                    return
                } else {
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
        }
    }

    nonisolated static var browseWorkers: Int { min(max(ProcessInfo.processInfo.activeProcessorCount - 2, 1), 6) }

    /// Makes a batch on several threads; nil when the file can't be read.
    private nonisolated static func make(_ batch: PlaybackBrowse.Batch, _ lines: RecordingLines, whole: Int?,
                                         workers: Int) async -> [RecordingLines.Line]? {
        let size = max((batch.numbers.count + workers - 1) / workers, 1)
        return await Task.detached(priority: .userInitiated) { () -> [RecordingLines.Line]? in
            try? await withThrowingTaskGroup(of: [RecordingLines.Line].self) { group in
                for start in stride(from: 0, to: batch.numbers.count, by: size) {
                    let part = Array(batch.numbers[start ..< min(start + size, batch.numbers.count)])
                    group.addTask {
                        guard batch.sharp, let first = part.first, let last = part.last else { return try lines.quick(part, whole: whole) }
                        return try lines.sharp(first ..< last + 1, whole: whole)
                    }
                }
                var all: [RecordingLines.Line] = []
                for try await found in group { all += found }
                return all
            }
        }.value
    }

    /// The recording goes to where the slider was let go, and the lines
    /// drawn for that place join the history.
    private func finishBrowsing(_ browse: PlaybackBrowse, _ window: Range<Int>) {
        guard let fileSource, let saved = browse.saved, let target = browse.target else { return }
        self.browse = nil
        displayHistory = saved
        // Without gaps, down from the newest.
        var first = window.upperBound
        while first > window.lowerBound, browse.made[first - 1] != nil { first -= 1 }
        let numbers = first ..< window.upperBound
        let times = drawnTimes(numbers.count, after: saved.newest)
        let begin = displayHistory.appendedCount
        for (i, number) in numbers.enumerated() {
            if let made = browse.made[number] { displayHistory.append(historyLine(made.row, end: made.row.end, time: times[i])) }
        }
        let jump = fileSource.seek(toSample: target)
        pendingPlaybackJump = nil
        if numbers.isEmpty {
            // The very start, or a file that can't be read: marked when its
            // first line comes.
            notePlaybackJump(.init(from: jump.to - target + browse.origin.sample, to: jump.to), in: fileSource.recording)
        } else {
            drawnLines.append(begin ... displayHistory.appendedCount - 1)
            if let oldest = displayHistory.oldestNumber { drawnLines.removeAll { $0.upperBound < oldest } }
            markDrawnPlace(line: begin, from: browse.origin.sample, to: target, in: fileSource.recording)
        }
        playsOnFrom = (jump.to, Date().addingTimeInterval(3))
        showChangedHistory(top: numbers.isEmpty ? nil : browse.top?.row)
        sideRefresh += 1
        if browse.playsOn { fileSource.play() }
        if let lines = browse.lines { sharpen(numbers.filter { browse.made[$0]?.isSharp != true }, lines, numberedFrom: begin - first) }
    }

    private func markDrawnPlace(line: Int, from: Int, to: Int, in recording: SigMFRecording) {
        let seconds = Double(to - from) / recording.sampleRate
        if settingsChanges.last != line { settingsChanges.append(line) }
        settingsChangeNotes[line] = abs(seconds) < 0.05 ? "recording moved"
            : "recording moved " + (seconds < 0 ? "back " : "ahead ") + Self.durationText(abs(seconds))
        playbackJumpLines.insert(line)
        lastRetuneLine = nil
    }

    /// Replaces quickly made lines in the history with ones made from every
    /// sample, newest first, while the recording plays on.
    private func sharpen(_ rough: [Int], _ lines: RecordingLines, numberedFrom offset: Int) {
        guard !rough.isEmpty else { return }
        let each = min(max(Int(1_500_000 / lines.samplesPerLine), 2), 16)
        sharpening = Task { [weak self] in
            var left = rough
            while !left.isEmpty, !Task.isCancelled {
                let numbers = Array(left.suffix(2 * each))
                left.removeLast(numbers.count)
                guard let first = numbers.first, let last = numbers.last,
                      let found = await Self.make(.init(numbers: Array(first ... last), sharp: true), lines, whole: nil, workers: 2) else { return }
                guard let self, !Task.isCancelled else { return }
                for made in found {
                    guard let old = self.displayHistory.line(number: made.number + offset) else { continue }
                    var line = self.historyLine(made.row, end: made.row.end, time: old.time)
                    line.session = old.session
                    line.sampleIndex = old.sampleIndex
                    line.recorded = old.recorded
                    (line.floorDB, line.ceilingDB, line.segment) = (old.floorDB, old.ceilingDB, old.segment)
                    self.displayHistory.replace(number: made.number + offset, with: line)
                }
                self.linesRedrawn()
            }
        }
    }

    /// Whether a box lies on lines drawn without playing.
    func isDrawn(_ region: WaterfallRegion) -> Bool { drawnLines.contains { $0.overlaps(region.lines) } }

    /// Whether a line that came belongs on the waterfall now: none does while
    /// the slider shows another place, nor one from before the last move.
    func isWanted(_ row: WaterfallRow) -> Bool {
        if browse?.saved != nil { return false }
        guard let from = playsOnFrom else { return true }
        if Date() < from.until, row.sampleIndex <= from.sample || row.sampleIndex > from.sample + Int(2 * row.sampleRate) { return false }
        playsOnFrom = nil
        return true
    }
}
#endif
