// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import SIGINTCore
@testable import SIGINTDecode
import SIGINTOperations
import SIGINTStation
@testable import SIGINTUI
import XCTest

final class ChannelLinkTests: XCTestCase {
    /// A stand-in for the user's decoder: connects and reads what comes.
    private final class Program {
        let socket: Int32

        init?(port: UInt16) {
            #if canImport(Darwin)
            let kind = SOCK_STREAM
            #else
            let kind = Int32(SOCK_STREAM.rawValue)
            #endif
            #if canImport(Darwin)
            socket = Darwin.socket(AF_INET, kind, 0)
            #else
            socket = Glibc.socket(AF_INET, kind, 0)
            #endif
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
            let s = socket
            let ok = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            guard ok else { return nil }
            _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        }

        deinit { close(socket) }

        /// Everything that has arrived.
        func read() -> Data {
            var out = Data()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let got = recv(socket, &buffer, buffer.count, 0)
                guard got > 0 else { return out }
                out.append(contentsOf: buffer[0 ..< got])
            }
        }

        /// Adds what arrives until `data` holds this many seconds. A busy
        /// computer can deliver it late, so only its absence for 30 s ends
        /// the wait early.
        func read(into data: inout Data, seconds: Double) async throws {
            let limit = ContinuousClock.now + .seconds(30)
            data += read()
            while Double(data.count / 8) / 48_000 < seconds, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(2))
                data += read()
            }
        }
    }

    private let rate = 240_000.0

    /// Runs a signal through the raw buffer and the link in 0.1 s steps.
    private func run(centerHz: Double, listenHz: Double) async throws -> (data: Data, last: ChannelLink.State, rate: Double?) {
        let server = try LocalSampleServer(port: 0)
        let program = try XCTUnwrap(Program(port: server.port))
        let engine = ChannelLinkEngine(server: server)
        let iq = DStarModulator.waveform(header: DStarHeader(caller: "N0CALL"), message: "HELLO", offsetHz: listenHz - centerHz,
                                         sampleRate: rate, startTime: 0.4, duration: 2.4)
        let capture = SourceEngine(rollingSeconds: 5)
        var data = Data()
        var result = ChannelLinkEngine.StepResult(state: .off)
        let block = 24_000
        for at in stride(from: 0, to: iq.count / 2, by: block) {
            capture.ingest(IQBlock(samples: Array(iq[(2 * at) ..< (2 * (at + block))]), sampleRate: rate, centerFrequency: centerHz, startIndex: at))
            result = await engine.step(capture: capture, channel: 0, listenHz: listenHz, usableHalfWidth: 100_000, policy: .usDefault)
            try await Task.sleep(for: .milliseconds(2))
            data += program.read()
        }
        if case .sending = result.state { try await program.read(into: &data, seconds: Double(iq.count / 2) / rate - 0.01) }
        return (data, result.state, result.sampleRate)
    }

    func testAProgramGetsADecodableChannel() async throws {
        let (data, state, outputRate) = try await run(centerHz: 145.7e6, listenHz: 145.67e6)
        XCTAssertEqual(state, .sending(frequencyHz: 145.67e6, programs: 1))
        XCTAssertEqual(outputRate, 48_000)
        XCTAssertEqual(data.count % 8, 0, "whole samples")
        XCTAssertEqual(Double(data.count / 8) / 48_000, 2.4, accuracy: 0.05)
        var samples = [Float](repeating: 0, count: data.count / 4)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        let block = IQBlock(samples: samples, sampleRate: 48_000, centerFrequency: 145.67e6, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: 145.66e6, upperHz: 145.68e6, startTime: nil)
        let decoded = DecoderRegistry(decoders: [DStarDecoder()]).run(DStarDecoder.id, on: input).messages
        XCTAssertEqual(decoded.map(\.text), ["N0CALL to CQCQCQ, direct", "N0CALL: \"HELLO\""])
    }

    /// Two links on one receiver, each with its own port and frequency.
    func testTwoChannelsAreSentAtOnce() async throws {
        let center = 145.7e6, heard = [145.67e6, 145.73e6], calls = ["N0CALL", "N0ABC"]
        let servers = [try LocalSampleServer(port: 0), try LocalSampleServer(port: 0)]
        XCTAssertNotEqual(servers[0].port, servers[1].port)
        let programs = try servers.map { try XCTUnwrap(Program(port: $0.port)) }
        let engines = servers.map { ChannelLinkEngine(server: $0) }
        var iq: [Float] = []
        for (hz, call) in zip(heard, calls) {
            let one = DStarModulator.waveform(header: DStarHeader(caller: call), message: "HELLO", offsetHz: hz - center, sampleRate: rate,
                                              startTime: 0.4, duration: 2.4)
            iq = iq.isEmpty ? one : zip(iq, one).map { $0 + $1 }
        }
        let capture = SourceEngine(rollingSeconds: 5), block = 24_000
        var data = [Data(), Data()]
        for at in stride(from: 0, to: iq.count / 2, by: block) {
            capture.ingest(IQBlock(samples: Array(iq[(2 * at) ..< (2 * (at + block))]), sampleRate: rate, centerFrequency: center, startIndex: at))
            for i in 0 ..< 2 {
                let result = await engines[i].step(capture: capture, channel: 0, listenHz: heard[i], usableHalfWidth: 100_000, policy: .usDefault)
                XCTAssertEqual(result.state, .sending(frequencyHz: heard[i], programs: 1))
                data[i] += programs[i].read()
            }
        }
        for i in 0 ..< 2 {
            try await programs[i].read(into: &data[i], seconds: 2.39)
            var samples = [Float](repeating: 0, count: data[i].count / 4)
            _ = samples.withUnsafeMutableBytes { data[i].copyBytes(to: $0) }
            let block = IQBlock(samples: samples, sampleRate: 48_000, centerFrequency: heard[i], startIndex: 0)
            let input = DecoderInput(block: block, lowerHz: heard[i] - 10_000, upperHz: heard[i] + 10_000, startTime: nil)
            let decoded = DecoderRegistry(decoders: [DStarDecoder()]).run(DStarDecoder.id, on: input).messages
            XCTAssertEqual(decoded.first?.text, "\(calls[i]) to CQCQCQ, direct")
        }
    }

    /// The receiver retunes and loses samples while the channel is sent.
    func testLostSamplesKeepTheRateAndARetuneStartsAfresh() async throws {
        let server = try LocalSampleServer(port: 0)
        let program = try XCTUnwrap(Program(port: server.port))
        let engine = ChannelLinkEngine(server: server)
        let capture = SourceEngine(rollingSeconds: 5)
        var data = Data()
        func step() async throws -> ChannelLink.State {
            let state = await engine.step(capture: capture, channel: 0, listenHz: 145.67e6, usableHalfWidth: 100_000, policy: .usDefault).state
            try await Task.sleep(for: .milliseconds(2))
            data += program.read()
            return state
        }
        let count = 24_000
        let quiet = [Float](repeating: 0.001, count: 2 * count)
        for i in 0 ..< 10 where i != 5 {
            capture.ingest(IQBlock(samples: quiet, sampleRate: rate, centerFrequency: 145.7e6, startIndex: i * count))
            let state = try await step()
            XCTAssertEqual(state, .sending(frequencyHz: 145.67e6, programs: 1))
        }
        try await program.read(into: &data, seconds: 0.99)
        XCTAssertEqual(Double(data.count / 8) / 48_000, 1, accuracy: 0.02, "the lost block was sent as silence")
        // A new center: still sent, from there on only.
        data = Data()
        for i in 10 ..< 15 {
            capture.ingest(IQBlock(samples: quiet, sampleRate: rate, centerFrequency: 145.65e6, startIndex: i * count))
            _ = try await step()
        }
        try await program.read(into: &data, seconds: 0.49)
        XCTAssertEqual(Double(data.count / 8) / 48_000, 0.5, accuracy: 0.02)
    }

    func testAPrivateBandIsNeverSent() async throws {
        let (data, state, _) = try await run(centerHz: 881.5e6, listenHz: 881.53e6)
        XCTAssertTrue(data.isEmpty)
        guard case let .waiting(reason) = state else { return XCTFail("\(state)") }
        XCTAssertTrue(reason.hasPrefix("Not sent: touches"), reason)
    }

    func testOutsideTheCaptureNothingIsSent() async throws {
        let (data, state, _) = try await run(centerHz: 145.7e6, listenHz: 145.79e6)
        XCTAssertTrue(data.isEmpty)
        XCTAssertEqual(state, .waiting("The Listen frequency is outside what the receiver hears."))
    }

    func testAPortInUseIsReported() async throws {
        let first = try LocalSampleServer(port: 0)
        XCTAssertThrowsError(try LocalSampleServer(port: first.port)) { error in
            XCTAssertEqual((error as? LocalSampleServer.Failure)?.text,
                           "Port \(first.port) is in use by another program. Choose another port.")
        }
    }

    func testProgramsThatLeaveOrStallAreDropped() async throws {
        let server = try LocalSampleServer(port: 0, maximumWaiting: 100_000)
        var leaves = Program(port: server.port)
        let stalls = try XCTUnwrap(Program(port: server.port))
        XCTAssertNotNil(leaves)
        server.acceptWaiting()
        XCTAssertEqual(server.clientCount, 2)
        leaves = nil
        try await Task.sleep(for: .milliseconds(20))
        server.send(Data(count: 1_000))
        XCTAssertEqual(server.clientCount, 1)
        for _ in 0 ..< 200 where server.clientCount > 0 { server.send(Data(count: 100_000)) }
        XCTAssertEqual(server.clientCount, 0, "it never reads")
        _ = stalls
    }

    func testRatesAndCommand() async {
        XCTAssertEqual(ChannelLinkEngine.decimation(sampleRate: 2e6), 40)
        XCTAssertEqual(ChannelLinkEngine.decimation(sampleRate: 2.048e6), 40)
        XCTAssertEqual(ChannelLinkEngine.decimation(sampleRate: 48_000), 1)
        XCTAssertNil(ChannelLinkEngine.decimation(sampleRate: 32_000))
        XCTAssertEqual(ChannelLink.command(mode: .p25Phase1, port: 7_355, sampleRate: 50_000, frequencyHz: 155.01e6),
                       "./dsd-neo.sh -f1 -i iqtcp:127.0.0.1:7355:50000:cf32:155010000")
    }
}
#endif
