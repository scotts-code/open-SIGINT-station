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

    /// "01:36:35 · 0:03.2 of 0:09.8".
    public func text(at fraction: Double) -> String {
        let elapsed = elapsedText(fraction * duration) + " of " + elapsedText(duration)
        guard let clock = clockText(fraction * duration) else { return elapsed }
        return clock + " · " + elapsed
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
        guard let start else { return "Time played, of the recording's length. The recording does not say when it was made." }
        let day = start.formatted(date: .long, time: .omitted)
        return "When this part was recorded (your local time, recording of \(day)), and the time played, of the recording's length."
    }

    private func clockText(_ seconds: Double) -> String? {
        start.map { Self.clockFormatter.string(from: $0.addingTimeInterval(seconds)) }
    }

    /// The waterfall's own clock format.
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
}
#endif
