// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTOperations
@testable import SIGINTUI
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@MainActor
final class AircraftOutputTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000_000)

    /// Connects to a port on this computer.
    private func connected(to port: UInt16) throws -> Int32 {
        #if canImport(Darwin)
        let s = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let s = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let ok = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        guard ok else { throw XCTSkip("could not connect") }
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        return s
    }

    /// What has arrived, waiting up to 5 s for `count` bytes.
    private func read(_ s: Int32, atLeast count: Int) async throws -> [UInt8] {
        var out: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 65_536)
        for _ in 0 ..< 500 {
            let got = recv(s, &buffer, buffer.count, 0)
            if got > 0 { out += buffer[0 ..< got] }
            if out.count >= count { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return out
    }

    /// An aircraft's messages as the live decoder gives them.
    private func heard() throws -> [HeardFrame] {
        let here = AircraftPosition(latitude: 52.25, longitude: 3.92)
        var tracker = AircraftTracker()
        let entries = try (0 ..< 6).map { i in
            let frame = try XCTUnwrap(ModeSModulator.airborne(address: 0xA061D9, position: here, odd: i % 2 == 1, altitudeFeet: 3_500))
            return DecodeLogEntry(id: i, time: t0.addingTimeInterval(0.5 * Double(i)), decoderID: "adsb", source: "ADS-B", frequencyHz: 1_090e6,
                                  snrDB: 20, text: "", fields: ["raw": frame.hex, "powerDBFS": "-20.0"])
        }
        return FrameLists.track(entries, in: &tracker)
    }

    func testOffUntilTurnedOn() async throws {
        let output = AircraftOutput()
        XCTAssertFalse(output.isOn)
        output.send(try heard())
        XCTAssertEqual(output.sent, 0)
        XCTAssertEqual(output.status(isLive: true, hasReceiver: true), "Off")
    }

    func testProgramsGetBothFormats() async throws {
        let output = AircraftOutput()
        output.beastPort = 0
        output.baseStationPort = 0
        XCTAssertNil(output.setOn(true))
        defer { output.setOn(false) }
        let raw = try connected(to: output.beastPort), text = try connected(to: output.baseStationPort)
        defer {
            close(raw)
            close(text)
        }
        let list = try heard()
        let expected = list.flatMap { AircraftFeedFormat.beast($0.frame, at: $0.time, powerDBFS: -20) }
        output.send(list)
        XCTAssertEqual(output.programs, 2)
        XCTAssertEqual(output.status(isLive: true, hasReceiver: true), "On, 2 programs connected, 6 messages sent")
        let beast = try await read(raw, atLeast: expected.count)
        XCTAssertEqual(beast, expected)
        let lines = String(decoding: try await read(text, atLeast: 300), as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 5, "the first message alone is held back")
        let last = try XCTUnwrap(lines.last).components(separatedBy: ",")
        XCTAssertEqual(last.count, 22)
        XCTAssertEqual(Array(last[0 ..< 6]), ["MSG", "3", "1", "1", "A061D9", "1"])
        XCTAssertEqual(last[11], "3500")
        XCTAssertEqual(Double(last[14]) ?? 0, 52.25, accuracy: 0.001)
        XCTAssertEqual(Double(last[15]) ?? 0, 3.92, accuracy: 0.001)
        XCTAssertEqual(last[21], "0")
    }

    func testAPortInUseIsReported() async throws {
        let taken = try LocalSampleServer(port: 0)
        let output = AircraftOutput()
        output.beastPort = 0
        output.baseStationPort = taken.port
        XCTAssertEqual(output.setOn(true), "Port \(taken.port) is in use by another program. Choose another port.")
        XCTAssertFalse(output.isOn)
    }

    func testARecordingIsNotSent() async throws {
        let controller = DecoderController(directory: nil)
        controller.aircraftOutput.beastPort = 0
        controller.aircraftOutput.baseStationPort = 0
        XCTAssertNil(controller.aircraftOutput.setOn(true))
        defer { controller.aircraftOutput.setOn(false) }
        let frame = try XCTUnwrap(heard().first?.frame)
        let entry = DecodeLogEntry(id: 0, time: t0, decoderID: "adsb", source: "ADS-B", frequencyHz: 1_090e6, snrDB: 20, text: "",
                                   fields: ["raw": frame.hex])
        controller.runner.apply([.decoded(jobID: "adsb@1090", [entry, entry])])
        XCTAssertEqual(controller.aircraft.count, 1)
        XCTAssertEqual(controller.aircraftOutput.sent, 0)
    }

    /// Not run by default: gives a real program an aircraft to show, on the
    /// usual ports, for the seconds in AIRCRAFT_OUTPUT_SECONDS.
    func testWithARealProgram() async throws {
        guard let seconds = ProcessInfo.processInfo.environment["AIRCRAFT_OUTPUT_SECONDS"].flatMap(Int.init) else {
            throw XCTSkip("needs AIRCRAFT_OUTPUT_SECONDS")
        }
        let output = AircraftOutput()
        XCTAssertNil(output.setOn(true))
        defer { output.setOn(false) }
        var tracker = AircraftTracker()
        for i in 0 ..< 2 * seconds {
            let now = Date()
            let here = AircraftPosition(latitude: 52.25 + 0.0005 * Double(i), longitude: 3.92)
            let frames = [ModeSModulator.airborne(address: 0xA061D9, position: here, odd: i % 2 == 1, altitudeFeet: 3_500),
                          ModeSFrame(hex: "8D4840D6202CC371C32CE0576098"), ModeSFrame(hex: "8D485020994409940838175B284F"),
                          ModeSModulator.frame([0x28, 0x00, 0x0A, 0x80], overlay: 0xA061D9)]
            let entries = frames.compactMap { $0 }.map {
                DecodeLogEntry(id: 0, time: now, decoderID: "adsb", source: "ADS-B", frequencyHz: 1_090e6, snrDB: 20, text: "",
                               fields: ["raw": $0.hex, "powerDBFS": "-20.0"])
            }
            output.send(FrameLists.track(entries, in: &tracker))
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
#endif
