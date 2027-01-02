// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Takes a source's blocks into the sample rings on a thread that does
/// nothing else. The receiver's own callback puts each block in a queue and
/// this thread takes it from there, so samples reach the buffer, recordings
/// and every follower however busy the screen, the decoders and Swift's
/// shared task threads are.
public final class SampleIntake: Sendable {
    private let queue: BlockQueue

    /// - Parameters:
    ///   - queue: what the source delivers to.
    ///   - taken: gets every block, on this thread, once it is in its ring.
    ///     Must be quick.
    ///   - ended: runs on this thread when no more blocks come, also after
    ///     `stop`.
    public init(queue: BlockQueue, engine: SourceEngine, stream: Int, taken: @escaping @Sendable (IQBlock) -> Void,
                ended: @escaping @Sendable () -> Void) {
        self.queue = queue
        let thread = Thread {
            while let block = queue.next() {
                engine.ingest(block, stream: stream)
                taken(block)
            }
            ended()
        }
        thread.name = "Sample intake"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Takes no more blocks, and has the source stop. Returns at once, apart
    /// from what stopping the source takes.
    public func stop() { queue.cancel() }
}
