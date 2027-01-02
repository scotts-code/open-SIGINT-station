// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Where a source puts its blocks.
public protocol BlockOutlet: AnyObject, Sendable {
    /// Hands over a block. Never waits, so a driver may call it from its
    /// own callback.
    func yield(_ block: IQBlock)
    /// No more blocks come.
    func finish()
    /// Runs `handler` once, when the blocks end: the source finished, or
    /// whoever takes them no longer wants any.
    func onTermination(_ handler: @escaping @Sendable () -> Void)
    /// Seconds of signal put in and not yet taken. A source that makes its
    /// samples can wait for its reader; a receiver can't.
    var secondsWaiting: Double { get }
}

extension BlockOutlet {
    /// Not known.
    public var secondsWaiting: Double { 0 }
}

/// Blocks waiting for a thread that takes them in order. Nothing here goes
/// through Swift's shared task threads, so blocks come through however busy
/// the decoders and analyses keep those.
public final class BlockQueue: BlockOutlet, @unchecked Sendable {
    /// Most signal kept waiting, over all tuners. Past it the oldest blocks
    /// are lost, and the gap shows in the sample numbers.
    public static let maximumSeconds = 5.0
    public static let maximumBytes = 256 << 20

    private let condition = NSCondition()
    private let limitSeconds: Double
    private let limitBytes: Int
    private var blocks: [IQBlock] = []
    /// The next block in `blocks`; those before it are taken.
    private var head = 0
    private var seconds = 0.0
    private var bytes = 0
    private var finished = false
    private var cancelled = false
    private var handler: (@Sendable () -> Void)?
    private var lostBlocks = 0

    public init(maximumSeconds: Double = BlockQueue.maximumSeconds, maximumBytes: Int = BlockQueue.maximumBytes) {
        limitSeconds = maximumSeconds
        limitBytes = maximumBytes
    }

    /// Blocks lost because they waited too long.
    public var lost: Int { condition.withLock { lostBlocks } }

    /// Over all tuners.
    public var secondsWaiting: Double { condition.withLock { seconds } }

    public func yield(_ block: IQBlock) {
        condition.withLock {
            guard !finished, !cancelled else { return }
            blocks.append(block)
            count(block, 1)
            // The newest always stays.
            while blocks.count - head > 1, seconds > limitSeconds || bytes > limitBytes {
                _ = removeFirst()
                lostBlocks += 1
            }
            condition.signal()
        }
    }

    /// Ends the blocks; those waiting are still taken.
    public func finish() { end { finished = true } }

    /// Whoever takes the blocks wants no more: those waiting are let go.
    public func cancel() {
        end {
            cancelled = true
            blocks = []
            head = 0
            seconds = 0
            bytes = 0
        }
    }

    public func onTermination(_ handler: @escaping @Sendable () -> Void) {
        let over = condition.withLock { () -> Bool in
            if finished || cancelled { return true }
            self.handler = handler
            return false
        }
        if over { handler() }
    }

    /// The next block, waiting for it; nil once there are no more. Only for
    /// a thread of its own, never the main thread or a Swift task.
    public func next() -> IQBlock? {
        condition.withLock {
            while head == blocks.count, !finished, !cancelled { condition.wait() }
            return head < blocks.count ? removeFirst() : nil
        }
    }

    private func end(_ change: () -> Void) {
        let handler = condition.withLock { () -> (@Sendable () -> Void)? in
            change()
            condition.broadcast()
            defer { self.handler = nil }
            return self.handler
        }
        // Outside the lock: it stops the source, which may wait for a
        // callback that is putting a block in here.
        handler?()
    }

    // Call with the lock held.
    private func removeFirst() -> IQBlock {
        let block = blocks[head]
        blocks[head].samples = []
        head += 1
        if head == blocks.count || head >= 256 {
            blocks.removeFirst(head)
            head = 0
        }
        count(block, -1)
        return block
    }

    // Call with the lock held.
    private func count(_ block: IQBlock, _ sign: Int) {
        bytes += sign * block.samples.count * MemoryLayout<Float>.size
        if block.sampleRate > 0 { seconds += Double(sign) * Double(block.count) / block.sampleRate }
        if head == blocks.count { seconds = 0 }
    }
}

/// Puts blocks into an `AsyncStream`, for tests and small tools that read a
/// source from a task.
private final class StreamOutlet: BlockOutlet {
    private let continuation: AsyncStream<IQBlock>.Continuation

    init(_ continuation: AsyncStream<IQBlock>.Continuation) { self.continuation = continuation }

    func yield(_ block: IQBlock) { continuation.yield(block) }
    func finish() { continuation.finish() }
    func onTermination(_ handler: @escaping @Sendable () -> Void) { continuation.onTermination = { _ in handler() } }
}

extension SignalSource {
    /// A source's blocks as a stream that keeps the newest `backlog`: what
    /// `makeBlockStream` is for a source that delivers to an outlet.
    public func blockStream(backlog: Int = 64) -> AsyncStream<IQBlock> {
        let (stream, continuation) = AsyncStream.makeStream(of: IQBlock.self, bufferingPolicy: .bufferingNewest(backlog))
        deliver(to: StreamOutlet(continuation))
        return stream
    }

    /// For a source that only makes a stream.
    public func deliver(to outlet: any BlockOutlet) {
        let stream = makeBlockStream()
        let task = Task.detached(priority: .userInitiated) {
            for await block in stream { outlet.yield(block) }
            outlet.finish()
        }
        outlet.onTermination { task.cancel() }
    }
}
