// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) || os(Linux)
import CSDRplayShim
import Foundation
import XCTest

/// The separate process that checks the SDRplay service after a stall.
final class ServiceCheckTests: XCTestCase {
    private func run(_ script: String, timeoutMS: Int32 = 5_000) throws -> oss_check_result {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return oss_run_check(file.path, "--argument", timeoutMS)
    }

    func testOnlyACleanExitPasses() throws {
        XCTAssertEqual(try run("[ \"$1\" = --argument ]"), OSS_CHECK_PASSED)
        XCTAssertEqual(try run("exit 2"), OSS_CHECK_FAILED)
        XCTAssertEqual(try run("kill -SEGV $$"), OSS_CHECK_FAILED, "a crash there stays there")
    }

    func testACheckThatHangsIsEnded() throws {
        let start = Date()
        XCTAssertEqual(try run("exec sleep 30", timeoutMS: 200), OSS_CHECK_TIMED_OUT)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testWithoutAProgramThereIsNoCheck() {
        XCTAssertEqual(oss_run_check("", "", 200), OSS_CHECK_UNAVAILABLE)
        XCTAssertNotEqual(oss_run_check("/no/such/program", "", 200), OSS_CHECK_PASSED)
    }
}
#endif
