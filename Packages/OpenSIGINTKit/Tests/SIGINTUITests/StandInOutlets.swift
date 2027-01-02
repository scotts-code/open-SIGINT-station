// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

// Outlets for the tests' faulty receivers, which pass a simulated
// receiver's blocks on. They say how much signal waits behind them, so the
// simulated receiver slows down for a slow computer as it does on its own.

/// Passes on what `change` makes of each block; nil loses it.
final class ChangingOutlet: BlockOutlet, @unchecked Sendable {
    private let next: any BlockOutlet
    /// Called for one block at a time.
    private let change: (IQBlock) -> IQBlock?

    init(_ next: any BlockOutlet, change: @escaping (IQBlock) -> IQBlock?) {
        self.next = next
        self.change = change
    }

    func yield(_ block: IQBlock) { change(block).map(next.yield) }
    func finish() { next.finish() }
    func onTermination(_ handler: @escaping @Sendable () -> Void) { next.onTermination(handler) }
    var secondsWaiting: Double { next.secondsWaiting }
}

/// Passes each block on a while later.
final class LateOutlet: BlockOutlet {
    private let next: any BlockOutlet
    private let seconds: Double
    private let queue = DispatchQueue(label: "late outlet", qos: .userInitiated)

    init(_ next: any BlockOutlet, seconds: Double) {
        self.next = next
        self.seconds = seconds
    }

    func yield(_ block: IQBlock) { queue.asyncAfter(deadline: .now() + seconds) { [next] in next.yield(block) } }
    func finish() { queue.asyncAfter(deadline: .now() + seconds) { [next] in next.finish() } }
    func onTermination(_ handler: @escaping @Sendable () -> Void) { next.onTermination(handler) }
    var secondsWaiting: Double { next.secondsWaiting }
}
