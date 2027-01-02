// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation) && (os(macOS) || os(Linux))
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTOperations
import SIGINTSources
import SIGINTStation
@testable import SIGINTUI
import XCTest

final class HDRadioTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hdradio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// A stand-in for nrsc5: a script that logs a station, plays one second
    /// of a constant level and keeps what it is given.
    private func standIn(_ body: String? = nil) throws -> URL {
        let url = folder.appendingPathComponent("nrsc5")
        let usual = """
        echo "$@" >> "$0.args"
        echo "20:18:00 Synchronized" >&2
        echo "20:18:00 Station name: TEST" >&2
        echo "20:18:01 Audio program 1: restricted, type: Rock, sound experience 0" >&2
        head -c 176400 /dev/zero | tr '\\000' '\\040'
        cat > "$0.input"
        """
        try Data(("#!/bin/sh\n" + (body ?? usual) + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Feeds a tone 150 kHz above the station through the engine in 0.1 s steps.
    private func feed(_ engine: HDRadioEngine, decoder: URL, program: Int = 0, centerHz: Double = 104.784e6, listenHz: Double = 105.12e6,
                      blocks: Int = 10, rate: Double = 1e6) async throws -> (state: HDRadio.State, info: HDRadioInfo) {
        let capture = SourceEngine(rollingSeconds: 2)
        let count = Int(rate / 10)
        var last: (HDRadio.State, HDRadioInfo) = (.off, HDRadioInfo())
        let step = 2 * Double.pi * (105.1e6 + 150_000 - centerHz) / rate
        for b in 0 ..< blocks {
            var samples = [Float](repeating: 0, count: 2 * count)
            for k in 0 ..< count {
                let phase = step * Double(b * count + k)
                samples[2 * k] = Float(cos(phase))
                samples[2 * k + 1] = Float(sin(phase))
            }
            capture.ingest(IQBlock(samples: samples, sampleRate: rate, centerFrequency: centerHz, startIndex: b * count))
            last = await engine.step(capture: capture, channel: 0, listenHz: listenHz, usableHalfWidth: 0.55 * rate, policy: .usDefault,
                                     decoder: decoder, program: program)
            try await Task.sleep(for: .milliseconds(20))
        }
        return last
    }

    func testTheLogIsRead() {
        var info = HDRadioInfo()
        let log = """
        20:20:21 Synchronized
        20:20:21 Audio program 2: public, type: Talk, sound experience 0
        20:20:21 Audio program 3: public, type: None, sound experience 0
        20:20:21 Audio program 0: public, type: Adult Hits, sound experience 0
        20:20:21 Station name: TEST-FM
        20:20:21 Slogan: Time: 10:30
        20:20:22 Title: First
        20:20:22 Artist: Someone
        20:20:22 MER: 9.1 dB (lower), -4.0 dB (upper)
        20:20:22 BER: 0.021060, avg: 0.022189, min: 0.015280, max: 0.030175
        20:20:22 Audio bit rate: 30.2 kbps
        20:20:22 Data component: id=2 port=1005
        """
        for line in log.split(separator: "\n") { info.read(String(line)) }
        XCTAssertTrue(info.synchronized)
        XCTAssertEqual(info.stationName, "TEST-FM")
        XCTAssertEqual(info.slogan, "Time: 10:30")
        XCTAssertEqual(info.programs.map(\.name), ["HD1", "HD3", "HD4"])
        XCTAssertEqual(info.programs.last?.type, "", "a station with no type sends None")
        XCTAssertEqual(info.programs.first?.type, "Adult Hits")
        XCTAssertEqual(info.artist, "Someone")
        XCTAssertEqual(info.lowerMERDB, 9.1)
        XCTAssertEqual(info.upperMERDB, -4)
        XCTAssertEqual(info.bitErrorRate, 0.02106)
        XCTAssertEqual(info.audioKbps, 30.2)
        info.read("20:20:30 Title: Second")
        XCTAssertNil(info.artist, "belonged to the title before")
        info.read("20:20:31 Lost synchronization")
        XCTAssertFalse(info.synchronized)
        XCTAssertNil(info.lowerMERDB)
        XCTAssertEqual(info.stationName, "TEST-FM")
    }

    func testStationsAndRates() {
        XCTAssertEqual(HDRadioEngine.station(near: 105.12e6) ?? 0, 105.1e6, accuracy: 1)
        XCTAssertEqual(HDRadioEngine.station(near: 87.9e6) ?? 0, 87.9e6, accuracy: 1)
        XCTAssertNil(HDRadioEngine.station(near: 108.2e6))
        XCTAssertNil(HDRadioEngine.station(near: 14e6))
        XCTAssertEqual(HDRadioEngine.decimation(sampleRate: 2e6), 4)
        XCTAssertNil(HDRadioEngine.decimation(sampleRate: 250_000))
    }

    func testTheDecoderGetsTheStationAtItsRate() async throws {
        let decoder = try standIn()
        let audio = HDRadioAudio()
        audio.enabled = true
        let engine = HDRadioEngine(audio: audio, confined: false)
        let (state, info) = try await feed(engine, decoder: decoder)
        XCTAssertEqual(state, .decoding(stationHz: 105.1e6))
        XCTAssertTrue(info.synchronized)
        XCTAssertEqual(info.stationName, "TEST")
        XCTAssertEqual(info.programs, [HDRadioInfo.Program(number: 1, type: "Rock", restricted: true)])
        // Its sound, 0x2020 in every sample, replaces Listen's.
        let sound = audio.replace([Float](repeating: 0, count: 4_800)) + audio.replace([Float](repeating: 0, count: 4_800))
        XCTAssertEqual(sound[9_000], 8_224.0 / 32_768, accuracy: 0.002)

        _ = try await feed(engine, decoder: decoder, program: 1, blocks: 2)
        await engine.stop()
        let arguments = try String(contentsOf: folder.appendingPathComponent("nrsc5.args"), encoding: .utf8)
        XCTAssertEqual(arguments, "-r - --iq-input-format cf32 -t raw -o - 0\n-r - --iq-input-format cf32 -t raw -o - 1\n")
    }

    func testTheSignalIsCenteredAndUnbroken() async throws {
        let decoder = try standIn()
        let engine = HDRadioEngine(audio: HDRadioAudio(), confined: false)
        _ = try await feed(engine, decoder: decoder)
        let data = try Data(contentsOf: folder.appendingPathComponent("nrsc5.input"))
        let floats = data.count / 4 & ~1
        XCTAssertGreaterThan(floats / 2, 600_000)
        var samples = [Float](repeating: 0, count: floats)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        // Every sample turns by 150 kHz at nrsc5's rate, with no jumps.
        let turn = 2 * Double.pi * 150_000 / HDRadioProcess.sampleRate
        var worst = 0.0
        for k in 1_000 ..< floats / 2 {
            let a = (Double(samples[2 * k - 2]), Double(samples[2 * k - 1])), b = (Double(samples[2 * k]), Double(samples[2 * k + 1]))
            let angle = atan2(b.1 * a.0 - b.0 * a.1, b.0 * a.0 + b.1 * a.1)
            worst = max(worst, abs(angle - turn))
        }
        XCTAssertLessThan(worst, 0.01)
    }

    func testReasonsItWaits() async throws {
        let decoder = try standIn()
        let engine = HDRadioEngine(audio: HDRadioAudio(), confined: false)
        let outside = try await feed(engine, decoder: decoder, centerHz: 14e6, listenHz: 14.1e6, blocks: 1).state
        XCTAssertEqual(outside, .waiting("The Listen frequency is outside the FM broadcast band, 87.9 to 107.9 MHz."))
        let edge = try await feed(engine, decoder: decoder, centerHz: 104.7e6, blocks: 1).state
        guard case let .waiting(reason) = edge else { return XCTFail("\(edge)") }
        XCTAssertTrue(reason.hasPrefix("The receiver does not hear all of"), reason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: decoder.path + ".args"), "never started")
    }

    func testAStationWithoutHDIsSaidToHaveNone() async throws {
        // Takes the signal and never finds anything in it.
        let engine = HDRadioEngine(audio: HDRadioAudio(), confined: false)
        let decoder = try standIn("cat > /dev/null")
        let early = try await feed(engine, decoder: decoder, blocks: 45)
        XCTAssertEqual(early.state, .decoding(stationHz: 105.1e6))
        XCTAssertFalse(early.info.notFound, "still looking")
        await engine.stop()
        let late = try await feed(engine, decoder: decoder, blocks: 55)
        XCTAssertEqual(late.state, .decoding(stationHz: 105.1e6), "one that turns up later is still taken")
        XCTAssertTrue(late.info.notFound)
        var info = late.info
        info.read("20:18:00 Synchronized")
        XCTAssertFalse(info.notFound)
        await engine.stop()
        // The usual stand-in finds one at once.
        let found = try await feed(engine, decoder: try standIn(), blocks: 55)
        XCTAssertFalse(found.info.notFound)
        await engine.stop()
    }

    func testADecoderThatQuitsIsReported() async throws {
        let decoder = try standIn("echo \"unknown option\" >&2; exit 1")
        let engine = HDRadioEngine(audio: HDRadioAudio(), confined: false)
        let state = try await feed(engine, decoder: decoder).state
        XCTAssertEqual(state, .waiting("nrsc5 quit: unknown option"))
    }

    /// One that takes no signal and ignores the request to quit.
    func testADecoderThatHangsIsEnded() async throws {
        let decoder = try standIn("trap '' TERM; while :; do sleep 0.1; done")
        let process = try HDRadioProcess(executable: decoder, program: 0, confined: false) { _ in }
        let second = Data(count: Int(HDRadioProcess.sampleRate) * 8)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(process.send(second))
        XCTAssertTrue(process.send(second))
        XCTAssertFalse(process.send(second), "more than two seconds behind")
        process.stop()
        for _ in 0 ..< 50 where process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(process.isRunning)
    }

    func testMemoryInUseIsRead() throws {
        let own = try XCTUnwrap(ConfinedProgram.memoryInUse(pid: ProcessInfo.processInfo.processIdentifier))
        XCTAssertGreaterThan(own, 1_000_000)
        XCTAssertLessThan(own, 100_000_000_000)
    }

    #if os(macOS)
    /// Runs a program of the system's, confined or not. Gives its exit code and output.
    private func run(_ path: String, _ arguments: [String], confined: Bool) throws -> (code: Int32, output: String) {
        let process = Process(), out = Pipe()
        let command = confined ? ConfinedProgram.command(URL(fileURLWithPath: path), arguments)
            : (executable: URL(fileURLWithPath: path), arguments: arguments)
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = ConfinedProgram.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testAConfinedProgramRunsButReachesNothing() throws {
        let hello = try run("/bin/echo", ["hello"], confined: true)
        XCTAssertEqual(hello.code, 0, hello.output)
        XCTAssertEqual(hello.output, "hello\n")

        let file = folder.appendingPathComponent("private.txt")
        try Data("secret".utf8).write(to: file)
        XCTAssertEqual(try run("/bin/cat", [file.path], confined: false).output, "secret")
        let read = try run("/bin/cat", [file.path], confined: true)
        XCTAssertNotEqual(read.code, 0)
        XCTAssertFalse(read.output.contains("secret"))

        let made = folder.appendingPathComponent("made")
        XCTAssertNotEqual(try run("/usr/bin/touch", [made.path], confined: true).code, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
        XCTAssertEqual(try run("/usr/bin/touch", [made.path], confined: false).code, 0)

        let server = try LocalSampleServer(port: 0)
        let connect = ["-z", "-w", "2", "127.0.0.1", String(server.port)]
        XCTAssertEqual(try run("/usr/bin/nc", connect, confined: false).code, 0)
        XCTAssertNotEqual(try run("/usr/bin/nc", connect, confined: true).code, 0)

        XCTAssertEqual(try run("/usr/bin/env", ["/bin/echo", "started"], confined: false).output, "started\n")
        XCTAssertFalse(try run("/usr/bin/env", ["/bin/echo", "started"], confined: true).output.contains("started\n"), "another program")
    }
    #endif

    func testListenFadesBetweenFMAndHDRadio() {
        let audio = HDRadioAudio()
        let fm = [Float](repeating: 0.5, count: 4_800)
        let run = audio.begin()
        let second = Data(count: 176_400)
        audio.add(second, run: run)
        XCTAssertEqual(audio.replace(fm), fm, "off")
        audio.enabled = true
        let first = audio.replace(fm)
        XCTAssertEqual(first[0], 0.5)
        XCTAssertEqual(first[4_799], 0, accuracy: 0.001)
        XCTAssertTrue(audio.isPlaying)
        // It runs out during a block: FM fades back in.
        var last: [Float] = []
        for _ in 0 ..< 20 where audio.isPlaying { last = audio.replace(fm) }
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(last.last, 0.5)
        XCTAssertEqual(audio.replace(fm), fm)
        audio.add(second, run: run - 1)
        XCTAssertEqual(audio.replace(fm), fm, "sound from an earlier run is ignored")
    }

    func testFindingTheDecoder() throws {
        XCTAssertNil(HDRadioLocator.find(chosen: nil, folders: [folder.path], path: nil))
        let decoder = try standIn()
        XCTAssertEqual(HDRadioLocator.find(chosen: nil, folders: ["/nowhere", folder.path], path: nil)?.path, decoder.path)
        XCTAssertEqual(HDRadioLocator.find(chosen: nil, folders: [], path: "/nowhere:\(folder.path)")?.path, decoder.path)
        XCTAssertNil(HDRadioLocator.find(chosen: folder.path, folders: [folder.path], path: nil), "a folder is not a program")
    }

    /// With the real nrsc5 and a SigMF recording of a station, at its own
    /// speed. Runs only when both are named:
    /// `HDRADIO_NRSC5=path HDRADIO_RECORDING=base HDRADIO_LISTEN_MHZ=105.1`.
    func testARecordingWithTheRealDecoder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let program = environment["HDRADIO_NRSC5"], let base = environment["HDRADIO_RECORDING"],
              let listenMHz = environment["HDRADIO_LISTEN_MHZ"].flatMap(Double.init) else {
            throw XCTSkip("needs nrsc5 and a recording")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: base + ".sigmf-data"), options: .mappedIfSafe)
        let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: base + ".sigmf-meta"))) as? [String: Any]
        let rate = try XCTUnwrap((meta?["global"] as? [String: Any])?["core:sample_rate"] as? Double)
        let center = try XCTUnwrap((meta?["captures"] as? [[String: Any]])?.first?["core:frequency"] as? Double)
        let audio = HDRadioAudio()
        audio.enabled = true
        let engine = HDRadioEngine(audio: audio), capture = SourceEngine(rollingSeconds: 3)
        let count = Int(rate / 10)
        var info = HDRadioInfo(), played = 0, blocks = 0, foundAt: Int?, notFoundAt: Int?, loud: Float = 0, busy = 0.0
        let start = ContinuousClock.now
        for at in stride(from: 0, through: data.count / 8 - count, by: count) {
            var samples = [Float](repeating: 0, count: 2 * count)
            _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0, from: (8 * at) ..< (8 * (at + count))) }
            capture.ingest(IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: at))
            let before = ContinuousClock.now
            info = await engine.step(capture: capture, channel: 0, listenHz: listenMHz * 1e6, usableHalfWidth: rate / 2, policy: .usDefault,
                                     decoder: URL(fileURLWithPath: program), program: 0).1
            busy += Double((ContinuousClock.now - before).components.attoseconds) / 1e18
            loud = max(loud, audio.replace([Float](repeating: 0, count: 4_800)).map(abs).max() ?? 0)
            if audio.isPlaying { played += 1 }
            if info.synchronized, foundAt == nil { foundAt = blocks }
            if info.notFound, notFoundAt == nil { notFoundAt = blocks }
            blocks += 1
            try await Task.sleep(until: start + .milliseconds(100 * blocks), clock: .continuous)
        }
        print("HD Radio: \(info)\nplayed \(played) of \(blocks) blocks, loudest \(loud), \(busy / Double(blocks) * 1_000) ms a block; found at block \(foundAt ?? -1), given up at \(notFoundAt ?? -1)")
        XCTAssertNotNil(info.stationName)
        XCTAssertGreaterThan(played, blocks / 2)
        XCTAssertGreaterThan(loud, 0.05)
    }
}

@MainActor
final class HDRadioControllerTests: XCTestCase {
    func testTheSwitchAndTheChosenDecoder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hdradio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let station = StationController(drivers: [], profileDirectory: folder.appendingPathComponent("Profiles"),
                                        recordingsDirectory: folder.appendingPathComponent("Recordings"), historyRows: 16,
                                        sessionURL: folder.appendingPathComponent("session.json"))
        defer { station.close() }
        let hd = station.decoders.hdRadio
        XCTAssertFalse(hd.isOn, "off at launch")
        XCTAssertFalse(station.hdRadioAudio.enabled)
        hd.chooseDecoder(folder.appendingPathComponent("nrsc5"))
        XCTAssertNil(hd.decoder, "nothing there")
        XCTAssertEqual(hd.menuTitle, "Live HD Radio (Needs an Add-In)")
        hd.setOn(true)
        XCTAssertTrue(station.hdRadioAudio.enabled)
        await hd.step()
        XCTAssertEqual(hd.state, .waiting(HDRadio.needsAddIn))
        // Any program will do for being found.
        hd.chooseDecoder(URL(fileURLWithPath: "/bin/sh"))
        XCTAssertEqual(hd.decoder?.path, "/bin/sh")
        XCTAssertEqual(hd.menuTitle, "Live HD Radio")
        // It looks only on an FM station in WFM, and stays on meanwhile.
        station.setVFO(90.9e6)
        for mode in [ListenMode.analog(.cw), .digital(.dstar)] {
            station.setListenMode(mode)
            await hd.step()
            XCTAssertTrue(hd.isPaused)
            XCTAssertTrue(hd.isOn)
            XCTAssertFalse(hd.droppedOut)
            XCTAssertEqual(hd.listenStatus, "Not looking for HD: it needs the WFM mode. It starts again when you pick WFM.")
        }
        station.setListenMode(.analog(.wfm))
        station.setVFO(162.4e6)
        await hd.step()
        XCTAssertTrue(hd.listenStatus.hasPrefix("Not looking for HD: the Listen frequency is outside"), hd.listenStatus)
        station.setVFO(90.9e6)
        await hd.step()
        XCTAssertFalse(hd.isPaused)
        XCTAssertEqual(hd.state, .waiting("Waiting for a receiver or a recording."))
        hd.playsInListen = false
        XCTAssertFalse(station.hdRadioAudio.enabled)
        hd.playsInListen = true
        hd.setOn(false)
        XCTAssertEqual(hd.state, .off)
        XCTAssertFalse(station.hdRadioAudio.enabled)
    }
}
#endif
