// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTStation
import XCTest

final class SampleIntakeTests: XCTestCase {
    /// Samples whose I value tells their index (mod 1000).
    private static func block(_ start: Int, count: Int = 1_000, rate: Double = 2e6) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count { samples[2 * n] = Float((start + n) % 1_000) / 1_000 }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: 10e6, startIndex: start)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    private func assertIntact(_ ring: SampleRing, _ range: Range<Int>, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ring.indexRange, range, file: file, line: line)
        let (samples, got) = ring.floats(range)
        XCTAssertEqual(got, range, file: file, line: line)
        let wrong = (0 ..< got.count).first { abs(samples[2 * $0] - Float((got.lowerBound + $0) % 1_000) / 1_000) > 1e-3 }
        XCTAssertNil(wrong, "sample after the start", file: file, line: line)
    }

    // MARK: The queue

    func testTheQueueKeepsOrderAndLosesTheOldestPastItsLimit() {
        let queue = BlockQueue(maximumSeconds: 0.002)
        for i in 0 ..< 10 { queue.yield(Self.block(i * 1_000)) }
        queue.finish()
        queue.yield(Self.block(99_000))
        XCTAssertEqual(queue.lost, 6)
        var starts: [Int] = []
        while let block = queue.next() { starts.append(block.startIndex) }
        XCTAssertEqual(starts, [6_000, 7_000, 8_000, 9_000])
        // A block longer than the limit still comes through.
        let long = BlockQueue(maximumSeconds: 0.002, maximumBytes: 100)
        long.yield(Self.block(0, count: 10_000))
        XCTAssertEqual(long.next()?.count, 10_000)
    }

    func testEndingTheQueueTellsTheSourceOnceAndWakesTheReader() {
        let ended = Counter(), woken = expectation(description: "reader woken")
        let queue = BlockQueue()
        queue.onTermination { [weak queue] in
            ended.add()
            // A source that stops finishes its outlet too.
            queue?.finish()
        }
        Thread { XCTAssertNil(queue.next()); woken.fulfill() }.start()
        queue.cancel()
        queue.cancel()
        wait(for: [woken], timeout: 20)
        XCTAssertEqual(ended.value, 1)
        queue.onTermination { ended.add() }
        XCTAssertEqual(ended.value, 2, "a source that asks too late is told at once")
    }

    /// A computer too slow for the simulated receiver's rate: its signal
    /// runs slow, and none of it is lost or comes seconds late.
    func testTheSimulatedReceiverWaitsForASlowReader() throws {
        let receiver = try SimulatedReceiver(settings: [ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z", modeName: "single tuner", gain: .fixed(dB: 40))],
                                             pacing: .accelerated(50))
        defer { receiver.close() }
        let queue = BlockQueue()
        receiver.deliver(to: queue)
        var next = 0
        for _ in 0 ..< 60 {
            guard let block = queue.next() else { return XCTFail("ended") }
            XCTAssertEqual(block.startIndex, next)
            next = block.startIndex + block.count
            Thread.sleep(forTimeInterval: 0.005)
            XCTAssertLessThan(queue.secondsWaiting, 0.5)
        }
        XCTAssertEqual(queue.lost, 0)
        queue.cancel()
    }

    // MARK: The thread

    /// Every one of Swift's shared threads is held up, as by heavy decoding:
    /// the samples still go into the buffer.
    func testSamplesComeInWhileEveryTaskThreadIsBusy() {
        let engine = SourceEngine(rollingSeconds: 1)
        let queue = BlockQueue(), release = DispatchSemaphore(value: 0)
        let tasks = ProcessInfo.processInfo.activeProcessorCount + 2
        for _ in 0 ..< tasks { Task.detached { Self.hold(release) } }
        defer { for _ in 0 ..< tasks { release.signal() } }
        let all = expectation(description: "every block taken"), ended = expectation(description: "ended")
        let taken = Counter()
        let intake = SampleIntake(queue: queue, engine: engine, stream: engine.beginStream(), taken: { _ in
            taken.add()
            if taken.value == 500 { all.fulfill() }
        }, ended: { ended.fulfill() })
        for i in 0 ..< 500 { queue.yield(Self.block(i * 1_000)) }
        wait(for: [all], timeout: 20)
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 500_000)
        XCTAssertEqual(engine.status().dropped, 0)
        intake.stop()
        wait(for: [ended], timeout: 20)
    }

    private static func hold(_ release: DispatchSemaphore) { release.wait() }

    // MARK: A new buffer length

    func testALongBufferTakesBlocksWhileItsLengthChanges() throws {
        let engine = SourceEngine(rollingSeconds: 0.5)
        var index = 0
        func ingest() { engine.ingest(Self.block(index)); index += 1_000 }
        for _ in 0 ..< 1_200 { ingest() }
        XCTAssertEqual(engine.sampleRange(channel: 0), 200_000 ..< 1_200_000)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 10)
        for seconds in [1.0, 0.25] {
            engine.setRollingDuration(seconds)
            let before = index, wanted = engine.capacity(sampleRate: 2e6)
            let limit = Date(timeIntervalSinceNow: 30)
            while engine.ring(channel: 0)?.capacity != wanted, Date() < limit {
                ingest()
                XCTAssertEqual(engine.sampleRange(channel: 0)?.upperBound, index, "no block waits for the copy")
                Thread.sleep(forTimeInterval: 0.0005)
            }
            let ring = try XCTUnwrap(engine.ring(channel: 0))
            XCTAssertEqual(ring.capacity, wanted)
            let range = ring.indexRange
            XCTAssertGreaterThan(range.count, min(wanted, 1_000_000) * 9 / 10, "the old samples came along")
            XCTAssertLessThan(range.lowerBound, before)
            assertIntact(ring, range)
        }
        XCTAssertEqual(ring(of: follower), index, "a follower reads on without a break")
    }

    /// Where a follower ends up, having read without a gap or a skip.
    private func ring(of follower: RingFollower) -> Int {
        var end: Int?
        while let block = follower.next() {
            if let end { XCTAssertEqual(block.startIndex, end) }
            end = block.startIndex + block.count
        }
        XCTAssertEqual(follower.skipped, 0)
        return end ?? 0
    }

    func testAResizeFollowsAWriterThatOvertakesItAndAStreamThatStartsOver() {
        let ring = SampleRing(storage: .int16, capacity: 200_000)
        for i in 0 ..< 200 { ring.append(Self.block(i * 1_000)) }
        // One chunk is copied, then the writer goes past the copy's place.
        let overtaken = SampleRing.Resize(ring, capacity: 300_000)
        overtaken.copy(until: 180_000)
        XCTAssertTrue(overtaken.isReady)
        for i in 200 ..< 300 { ring.append(Self.block(i * 1_000)) }
        assertIntact(overtaken.finish(), 100_000 ..< 300_000)
        // The stream starts over at a place the copy has passed.
        let restarted = SampleRing.Resize(ring, capacity: 50_000)
        restarted.copy(until: 20_000)
        for i in 0 ..< 3 { ring.append(Self.block(i * 1_000)) }
        assertIntact(restarted.finish(), 0 ..< 3_000)
        // Called off: never ready.
        let cancelled = SampleRing.Resize(ring, capacity: 50_000)
        cancelled.cancel()
        cancelled.copy(until: 0)
        XCTAssertFalse(cancelled.isReady)
    }

    // MARK: Times

    func testTimesRunEvenlyThoughBlocksComeInGroups() {
        var clock = SampleClock()
        // Blocks are noticed 0 to 50 ms late, and the receiver runs 50 ppm fast.
        let late = [0.0, 0.05, 0.02, 0.04, 0.01]
        var times: [Double] = []
        for line in 0 ..< 3_000 {
            let index = line * 1_000, rate = 30_000.0
            let seen = index / 30_000 * 30_000
            let real = 1_000 + Double(seen) / (rate * 1.00005) + late[(seen / 30_000) % late.count]
            times.append(clock.time(ofSample: index, rate: rate, seen: (seen, real)))
        }
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }
        XCTAssertEqual(steps.min() ?? 0, 1.0 / 30, accuracy: 1e-4)
        XCTAssertEqual(steps.max() ?? 0, 1.0 / 30, accuracy: 1e-4)
        XCTAssertEqual(times[2_999], 1_000 + 2_999_000 / (30_000 * 1.00005), accuracy: 0.05)
    }

    func testTheClockStartsOverAfterAPauseAndNeverGoesBack() {
        var clock = SampleClock()
        XCTAssertEqual(clock.time(ofSample: 0, rate: 1_000, seen: (0, 50)), 50)
        XCTAssertEqual(clock.time(ofSample: 1_000, rate: 1_000, seen: (0, 50)), 51)
        XCTAssertEqual(clock.time(ofSample: 2_000, rate: 1_000, seen: (2_000, 90)), 90, "paused for a while")
        XCTAssertEqual(clock.time(ofSample: 3_000, rate: 1_000, seen: (3_000, 90)), 90, "samples faster than real time")
        XCTAssertEqual(clock.time(ofSample: 10, rate: 1_000, seen: (10, 91)), 91, "the count started over")
        XCTAssertEqual(clock.time(ofSample: 20, rate: 1_000, seen: (20, 60)), 60, "the Mac's clock was set back")
    }
}
