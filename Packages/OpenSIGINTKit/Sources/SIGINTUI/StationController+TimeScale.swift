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

    /// "4 s", "34 s", "9 min", "2.4 h".
    nonisolated static func durationText(_ seconds: Double) -> String {
        func number(_ value: Double) -> String { String(format: value < 9.95 && abs(value - value.rounded()) >= 0.05 ? "%.1f" : "%.0f", value) }
        if seconds < 99.5 { return number(seconds) + " s" }
        if seconds < 5_970 { return number(seconds / 60) + " min" }
        return number(seconds / 3_600) + " h"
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
