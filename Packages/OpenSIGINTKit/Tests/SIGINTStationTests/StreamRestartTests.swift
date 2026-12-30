// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
@testable import SIGINTStation
import XCTest

final class StreamRestartTests: XCTestCase {
    private func block(_ start: Int, level: Float) -> IQBlock {
        IQBlock(samples: [Float](repeating: level, count: 2_000), sampleRate: 2e6, centerFrequency: 100e6, startIndex: start, channel: 0)
    }

    /// A block the old stream's reader still held arrives after a restart,
    /// on the same frequency and rate: it must not get between the new ones.
    func testABlockOfTheOldStreamIsLeftOut() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        let old = engine.beginStream()
        engine.ingest(block(500_000, level: 0.5), stream: old)
        let new = engine.beginStream()
        engine.ingest(block(0, level: 0.25), stream: new)
        engine.ingest(block(501_000, level: 0.5), stream: old)
        engine.ingest(block(1_000, level: 0.25), stream: new)
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 2_000)
        XCTAssertEqual(engine.status().dropped, 0)
        let slice = try XCTUnwrap(engine.slice(channel: 0, range: 0 ..< 2_000))
        XCTAssertTrue(slice.samples.allSatisfy { abs($0 - 0.25) < 1e-3 })
    }

    /// What was wrong: without the stream's number the ring starts over
    /// twice, and the first new samples are gone.
    func testWithoutTheNumberTheSamplesMix() {
        let engine = SourceEngine(rollingSeconds: 1)
        for start in [500_000, 0, 501_000, 1_000] { engine.ingest(block(start, level: 0.5)) }
        XCTAssertEqual(engine.sampleRange(channel: 0), 1_000 ..< 2_000)
    }
}
