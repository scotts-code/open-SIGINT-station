// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// Hands waterfall lines from the processing task to the main actor
/// without the processing task ever waiting for it.
///
/// The processing task used to `await` the main actor for every line. While
/// the main thread was busy (scrolling the history, dragging the tuner,
/// redrawing), the task stopped reading the receiver's stream, the stream's
/// small buffer filled and the receiver dropped samples. Now the task posts
/// the line here and carries straight on; the main actor collects what has
/// arrived when it next gets the chance. If the main thread falls far
/// behind, the oldest waiting lines are skipped (only the display loses
/// them: the raw IQ was already stored).
final class RowMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [WaterfallRow] = []
    private var drainScheduled = false
    private var skipped = 0
    /// Most lines kept waiting; older ones are skipped beyond this.
    let capacity: Int

    init(capacity: Int = 256) {
        self.capacity = max(capacity, 1)
    }

    /// Leaves a line. Returns true when the caller should schedule a drain
    /// (none is pending yet).
    func post(_ row: WaterfallRow) -> Bool {
        lock.withLock {
            rows.append(row)
            if rows.count > capacity {
                let excess = rows.count - capacity
                rows.removeFirst(excess)
                skipped += excess
            }
            if drainScheduled { return false }
            drainScheduled = true
            return true
        }
    }

    /// Everything waiting, oldest first; the next post schedules a new drain.
    func take() -> [WaterfallRow] {
        lock.withLock {
            drainScheduled = false
            defer { rows.removeAll(keepingCapacity: true) }
            return rows
        }
    }

    /// Lines skipped because the main thread fell behind.
    var skippedLines: Int { lock.withLock { skipped } }
}
