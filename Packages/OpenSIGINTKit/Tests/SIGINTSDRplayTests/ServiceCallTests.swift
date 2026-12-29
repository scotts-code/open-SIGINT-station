// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTSDRplay
import XCTest

/// A hung SDRplay service must not freeze the caller (after a service
/// timeout the app hung at launch with no window).
final class ServiceCallTests: XCTestCase {
    func testReturnsTheResultOfAQuickCall() throws {
        XCTAssertEqual(try ServiceCall.run(timeout: 2) { 42 }, 42)
    }

    func testStuckCallTimesOutAndBlocksNewCallsUntilItReturns() throws {
        let release = DispatchSemaphore(value: 0)
        let lateResult = DispatchSemaphore(value: 0)
        let start = Date()
        XCTAssertThrowsError(try ServiceCall.run(timeout: 0.2, abandoned: { (_: Int) in lateResult.signal() }) {
            release.wait()
            return 1
        })
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)

        // While the first call is stuck, a new one fails at once without running.
        let ran = LockedFlag()
        XCTAssertThrowsError(try ServiceCall.run(timeout: 2) { ran.set(); return 2 }) { error in
            XCTAssertTrue(error.localizedDescription.contains("not responding"))
        }
        XCTAssertFalse(ran.value)

        // Once it returns, its result goes to the abandoned handler and calls work again.
        release.signal()
        XCTAssertEqual(lateResult.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(try ServiceCall.run(timeout: 2) { 3 }, 3)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
