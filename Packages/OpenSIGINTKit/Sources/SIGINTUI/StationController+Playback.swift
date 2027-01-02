// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources

/// The times shown for a place in an open recording.
public struct PlaybackClock: Equatable, Sendable {
    /// When the recording began, if it says.
    public var start: Date?
    /// Its length, seconds.
    public var duration: Double

    public init(start: Date?, duration: Double) {
        self.start = start
        self.duration = duration
    }

    /// "01:36:35" today, "Dec 29, 2026, 01:36:35" on another day.
    static func dated(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm:ss" : "MMM d, yyyy, HH:mm:ss"
        return formatter.string(from: date)
    }

    /// "Dec 29, 2026, 01:36:35 · 0:03.2 of 0:09.8".
    public func text(at fraction: Double, now: Date = Date()) -> String {
        let elapsed = elapsedText(fraction * duration) + " of " + elapsedText(duration)
        guard let start else { return elapsed }
        return Self.dated(start.addingTimeInterval(fraction * duration), now: now) + " · " + elapsed
    }

    /// "Back 4.2 s to 01:36:35", while the slider is dragged.
    public func moveText(from: Double, to: Double) -> String {
        let seconds = (to - from) * duration
        let destination = clockText(to * duration) ?? elapsedText(to * duration)
        // Less than the readout's tenth of a second.
        guard abs(seconds) >= 0.05 else { return "At " + destination }
        return (seconds < 0 ? "Back " : "Ahead ") + StationController.durationText(abs(seconds)) + " to " + destination
    }

    /// A text at least as long as any other.
    public var widestText: String {
        let longest = (seconds: duration, text: text(at: 1))
        let move = moveText(from: 0, to: 1)
        let minutes = longest.seconds >= 60 ? "Ahead 59 min 59 s to 00:00:00" : "Ahead 59.9 s to 00:00:00"
        return [longest.text, move, minutes].max { $0.count < $1.count } ?? longest.text
    }

    public var help: String {
        start == nil ? "Time played, of the recording's length. The recording does not say when it was made."
            : "When this part was recorded, in your local time, and the time played, of the recording's length."
    }

    private func clockText(_ seconds: Double) -> String? {
        start.map { Self.clock($0.timeIntervalSinceReferenceDate + seconds) }
    }

    /// Local time of day of seconds since 2001-01-01, as on the waterfall.
    static func clock(_ seconds: Double) -> String {
        clockFormatter.string(from: Date(timeIntervalSinceReferenceDate: seconds))
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// "0:03.2" in recordings under a minute, else "12:07" or "1:02:07".
    private func elapsedText(_ seconds: Double) -> String {
        let value = max(seconds, 0)
        if duration < 60 { return String(format: "0:%04.1f", (value * 10).rounded(.down) / 10) }
        let whole = Int(value)
        if duration < 3_600 { return String(format: "%d:%02d", whole / 60, whole % 60) }
        return String(format: "%d:%02d:%02d", whole / 3_600, whole / 60 % 60, whole % 60)
    }
}

/// A move of the open recording the waterfall has yet to reach.
struct PlaybackJump: Equatable {
    /// Stream indices of the sample it left at and the one it went to.
    var from: Int
    var to: Int
    var length: Int
    var sampleRate: Double
}

extension StationController {
    /// Times for the open recording, nil when none is open.
    public var playbackClock: PlaybackClock? {
        guard let recording = fileSource?.recording else { return nil }
        return PlaybackClock(start: recording.metadata.startDate, duration: recording.duration)
    }

    func notePlaybackJump(_ jump: FileSource.Jump, in recording: SigMFRecording) {
        // Moves while none of their lines has come (paused) are one move.
        let from = pendingPlaybackJump?.from ?? jump.from
        pendingPlaybackJump = PlaybackJump(from: from, to: jump.to, length: recording.sampleCount, sampleRate: recording.sampleRate)
    }

    /// The waiting move, if this line is the first one after it. Lines from
    /// before the move can still be on their way when it is made.
    func arrivedPlaybackJump(at row: WaterfallRow) -> PlaybackJump? {
        guard let jump = pendingPlaybackJump else { return nil }
        if jump.to < jump.from {
            let previous = displayHistory.newest
            guard previous.map({ row.sampleIndex < $0.sampleIndex }) ?? true else {
                // Moved by less than a line: nothing to mark.
                if row.sampleIndex > jump.from + Int(jump.sampleRate / 2) { pendingPlaybackJump = nil }
                return nil
            }
        } else if row.sampleIndex <= jump.to {
            return nil
        } else if jump.to > jump.from {
            // The raw signal starts over here, as after a move back.
            beginHistorySession()
        }
        pendingPlaybackJump = nil
        return jump.to == jump.from ? nil : jump
    }

    /// Marks the first line after a move, like a settings change.
    func markPlaybackJump(_ jump: PlaybackJump, line: Int) {
        guard let clock = playbackClock, jump.length > 0 else { return }
        let length = Double(jump.length)
        // Both lie in the same time round unless the recording looped
        // between two moves; then the place in the file is what counts.
        func fraction(_ index: Int) -> Double { Double(index % jump.length) / length }
        let to = fraction(jump.to), from = jump.from / jump.length == jump.to / jump.length ? fraction(jump.from) : to
        let note = clock.moveText(from: from, to: to)
        if settingsChanges.last != line { settingsChanges.append(line) }
        settingsChangeNotes[line] = note.prefix(1).lowercased() + note.dropFirst()
        playbackJumpLines.insert(line)
        lastRetuneLine = nil
    }

    // MARK: The recording's own times

    /// When the last sample of a line was received, for a recording.
    func recordedTime(ofLineAt sampleIndex: Int) -> RecordedTime? {
        guard let recording = fileSource?.recording, recording.sampleRate > 0, recording.sampleCount > 0 else { return nil }
        let last = max(sampleIndex - 1, 0)
        if let time = Self.recordedTime(ofSample: last, anchor: recordingAnchor, length: recording.sampleCount) {
            return RecordedTime(seconds: time, isClock: true)
        }
        return RecordedTime(seconds: Double(last % recording.sampleCount) / recording.sampleRate, isClock: false)
    }

    /// Whether this line is the first of another time round.
    func recordingStartsOver(at row: WaterfallRow) -> Bool {
        guard let recording = fileSource?.recording, recording.duration >= Self.shortestMarkedRound, let previous = displayHistory.newest,
              previous.session == streamSession, previous.recorded != nil else { return false }
        return max(row.sampleIndex - 1, 0) / recording.sampleCount > max(previous.sampleIndex - 1, 0) / recording.sampleCount
    }

    /// Recordings shorter than this, in seconds, start over without a mark:
    /// the marks would hide the signal.
    static let shortestMarkedRound = 1.0

    func markRecordingStart(line: Int, clock: RecordedTime?) {
        recordingStartLines.append(line)
        // A change of settings on the same line says more.
        if settingsChanges.last != line {
            settingsChangeNotes[line] = "recording starts over" + (clock.map { ", at " + Self.clockText($0.seconds, isClock: $0.isClock) } ?? "")
        }
    }

    nonisolated static func clockText(_ seconds: Double, isClock: Bool) -> String {
        if isClock { return PlaybackClock.clock(seconds) }
        let whole = Int(max(seconds, 0))
        if whole < 3_600 { return String(format: "%d:%02d", whole / 60, whole % 60) }
        return String(format: "%d:%02d:%02d", whole / 3_600, whole / 60 % 60, whole % 60)
    }

    /// The time shown for a line: when its signal was received.
    func clockText(of line: HistoryLine) -> String {
        Self.clockText(line.recorded?.seconds ?? line.time, isClock: line.recorded?.isClock ?? true)
    }

    func clockText(ofLine number: Int) -> String? { displayHistory.line(number: number).map(clockText(of:)) }

    /// A time beside a line, in the line's own clock.
    func clockText(_ seconds: Double, onLine number: Int) -> String {
        Self.clockText(seconds, isClock: displayHistory.line(number: number)?.recorded?.isClock ?? true)
    }

    /// When a box's signal begins. Worked out from its newest line, as
    /// `WaterfallRegion.between` does.
    func clockText(startOf region: WaterfallRegion) -> String {
        guard let newest = displayHistory.line(number: region.lines.upperBound), let end = newest.recorded, region.sampleRate > 0 else {
            return PlaybackClock.clock(region.time.lowerBound)
        }
        // A box over the place where the recording starts over begins near
        // the recording's end: its oldest line tells.
        if !region.restarted, let oldest = displayHistory.line(number: region.lines.lowerBound), let start = oldest.recorded {
            return Self.clockText(start.seconds - Double(oldest.sampleIndex - region.samples.lowerBound) / region.sampleRate, isClock: start.isClock)
        }
        return Self.clockText(end.seconds - Double(region.samples.count) / region.sampleRate, isClock: end.isClock)
    }

    /// When an event began.
    func clockText(startOf event: SpectrumEvent) -> String {
        guard let line = displayHistory.line(number: event.firstLine) ?? displayHistory.line(number: event.lastLine),
              let recorded = line.recorded else { return PlaybackClock.clock(event.startTime) }
        // Between two lines, the clock and the recording run alike.
        return Self.clockText(recorded.seconds - max(line.time - event.startTime, 0), isClock: recorded.isClock)
    }

    /// Lines (newest first) split where the shown time stops carrying on:
    /// between a receiver and a recording, and where a recording was moved
    /// or started over.
    nonisolated static func clockRuns(_ lines: [(number: Int, line: HistoryLine)]) -> [[(number: Int, time: Double)]] {
        var runs: [[(number: Int, time: Double)]] = []
        var newer: HistoryLine?
        for (number, line) in lines {
            let time = line.recorded?.seconds ?? line.time
            var joins = false
            if let newer {
                switch (newer.recorded, line.recorded) {
                case (nil, nil): joins = true
                case let (after?, before?): joins = newer.session == line.session && after.isClock == before.isClock && after.seconds >= before.seconds
                default: break
                }
            }
            if joins { runs[runs.count - 1].append((number, time)) } else { runs.append([(number, time)]) }
            newer = line
        }
        return runs
    }
}
#endif
