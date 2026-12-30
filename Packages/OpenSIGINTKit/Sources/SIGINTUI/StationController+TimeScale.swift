// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// The waterfall's time zoom: how much time the lines on screen cover.
/// Only the drawing changes; the lines in the history stay as received.
extension StationController {
    /// Lines the waterfall shows top to bottom.
    public var linesOnScreen: Int { timeScale.linesOnScreen(rows: history.capacity) }

    /// The line at the very top edge of the waterfall. With several lines to
    /// a row it can be a little newer than `topLineNumber`, even one still
    /// to come, since rows start at fixed line numbers.
    var topEdgeLine: Int? { topLineNumber.map(timeScale.topLine(holding:)) }

    /// Steps offered, most time on screen first: from the whole history down
    /// to lines stretched eightfold.
    public var timeSteps: [Int] {
        let most = TimeScale.largestUsefulStep(lines: displayHistory.capacity, rows: waterfallRows)
        return Array((-TimeScale.maximumStretch ... most).reversed())
    }

    public var canShowMoreTime: Bool { timeScale.step < (timeSteps.first ?? 0) }
    public var canShowLessTime: Bool { timeScale.step > -TimeScale.maximumStretch }

    /// Shows more time on the waterfall (positive steps, each twice as much)
    /// or less, keeping the line `fraction` of the way down in place. A live
    /// view stays live.
    public func changeTimeScale(by steps: Int, keeping fraction: Double = 0.5) {
        setTimeScale(step: timeScale.step + steps, keeping: fraction)
    }

    public func setTimeScale(step: Int, keeping fraction: Double = 0.5) {
        let scale = TimeScale(step: min(step, timeSteps.first ?? 0))
        guard scale != timeScale else { return }
        let fraction = min(max(fraction, 0), 1)
        let kept = isFollowingLive ? nil : lineNumber(atFraction: fraction)
        timeScale = scale
        if let kept { showHistory(topLine: kept + Int(fraction * Double(linesOnScreen))) }
        rebuildTraceRing()
        traceTick = 0
    }

    /// Seconds of waterfall a step puts on screen, at the lines per second set.
    public func secondsOnScreen(step: Int? = nil) -> Double {
        let scale = step.map(TimeScale.init(step:)) ?? timeScale
        return Double(scale.linesOnScreen(rows: waterfallRows)) / max(displayChoices.rowsPerSecond, 1)
    }

    /// A step's name: the lines in each row, which doubles from one step to
    /// the next, then the time that puts on screen, which depends on the
    /// waterfall's height. "4 lines/row (2 min 17 s)".
    public func timeStepText(_ step: Int? = nil) -> String {
        Self.rowText(step.map(TimeScale.init(step:)) ?? timeScale) + " (" + Self.durationText(secondsOnScreen(step: step)) + ")"
    }

    /// "4 lines/row", "1 line/row", or "1 line over 2 rows" when stretched.
    nonisolated static func rowText(_ scale: TimeScale) -> String {
        if scale.step < 0 { return "1 line over \(scale.rowsPerLine) rows" }
        return scale.linesPerRow == 1 ? "1 line/row" : "\(scale.linesPerRow) lines/row"
    }

    /// "4.3 s", "34 s", "2 min 17 s", "2 h 26 min".
    nonisolated static func durationText(_ seconds: Double) -> String {
        if seconds < 9.95, abs(seconds - seconds.rounded()) >= 0.05 { return String(format: "%.1f s", seconds) }
        /// The larger unit, and the rest when there is any.
        func pair(_ total: Int, _ large: String, _ small: String) -> String {
            "\(total / 60) " + large + (total % 60 == 0 ? "" : " \(total % 60) " + small)
        }
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        return whole < 3_600 ? pair(whole, "min", "s") : pair(Int((seconds / 60).rounded()), "h", "min")
    }

    /// Lines spread evenly over the view, newest first: every line, or one
    /// for each row when rows hold several, so a view of hours costs no more
    /// than one of seconds.
    func sampledLinesOnScreen() -> [(number: Int, line: HistoryLine)] {
        guard let newest = displayHistory.newestNumber, let edge = topEdgeLine else { return [] }
        var out: [(number: Int, line: HistoryLine)] = []
        for row in 0 ..< timeScale.shownRows(of: history.capacity) {
            let number = min(edge - row * timeScale.linesPerRow, newest)
            guard let line = displayHistory.line(number: number) else { break }
            out.append((number, line))
        }
        return out
    }

    /// The level drawn at `frequency` in the row that holds line `number`.
    func shownLevel(ofLine number: Int, at frequency: Double) -> Float? {
        let numbers = timeScale.lines(inRow: timeScale.step > 0 ? timeScale.row(ofLine: number) : number)
        return LineGroups.level(numbers, linesPerSecond: waterfall.rowsPerSecond) { number in
            displayHistory.line(number: number)?
                .placed(followingTuning: waterfall.historyFollowsTuning, currentCenter: captureCenter)
                .level(at: frequency, visible: viewport.visible)
        }
    }
}
