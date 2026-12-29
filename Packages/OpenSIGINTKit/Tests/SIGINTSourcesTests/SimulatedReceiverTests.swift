// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTProfiles
@testable import SIGINTSources
import XCTest

final class SimulatedReceiverTests: XCTestCase {
    private let single = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z",
                                          modeName: "single tuner", gain: .fixed(dB: 40))

    private func dual(_ first: Double, _ second: Double) -> [ReceiverSettings] {
        [
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: first, inputName: "Tuner 1 50 ohm", modeName: "dual tuner"),
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: second, inputName: "Tuner 2 50 ohm", modeName: "dual tuner"),
        ]
    }

    /// Frequency offset of the strongest FFT bin.
    private func peakOffset(_ block: IQBlock, size: Int = 4_096) throws -> Double {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: .blackmanHarris))
        let spectrum = try XCTUnwrap(analyzer.process(Array(block.samples.prefix(2 * size))))
        let peak = try XCTUnwrap(spectrum.indices.max { spectrum[$0] < spectrum[$1] })
        return analyzer.binOffset(peak, sampleRate: block.sampleRate)
    }

    func testCarrierAppearsAtItsOffset() throws {
        let emitter = SimulatedEmitter(name: "tone", frequencyHz: 10.25e6, levelDBFS: -20)
        var generator = SimulatedSignalGenerator(emitters: [emitter], channelSettings: [single])
        let block = try XCTUnwrap(generator.nextBlocks(count: 4_096).first)
        XCTAssertEqual(block.centerFrequency, 10e6)
        XCTAssertEqual(try peakOffset(block), 250e3, accuracy: 2e6 / 4_096)
    }

    func testNoisePowerMatchesSetting() throws {
        var generator = SimulatedSignalGenerator(emitters: [], channelSettings: [single], noiseDBFS: -40)
        let block = try XCTUnwrap(generator.nextBlocks(count: 50_000).first)
        var power = 0.0
        for value in block.samples { power += Double(value * value) }
        power /= Double(block.count)
        XCTAssertEqual(10 * log10(power), -40, accuracy: 0.2)
    }

    func testSameSeedSameSamples() {
        var a = SimulatedSignalGenerator(emitters: SimulatedEmitter.hfScene, channelSettings: [single], seed: 7)
        var b = SimulatedSignalGenerator(emitters: SimulatedEmitter.hfScene, channelSettings: [single], seed: 7)
        XCTAssertEqual(a.nextBlocks(count: 1_000).first?.samples, b.nextBlocks(count: 1_000).first?.samples)
    }

    func testOutOfBandEmitterIsFilteredOut() throws {
        let far = SimulatedEmitter(name: "far", frequencyHz: 14e6, levelDBFS: 0)
        var generator = SimulatedSignalGenerator(emitters: [far], channelSettings: [single], noiseDBFS: -80)
        let block = try XCTUnwrap(generator.nextBlocks(count: 1_000).first)
        XCTAssertLessThan(block.samples.map { abs($0) }.max() ?? 1, 0.01)
    }

    func testPulsedEmitterIsGated() throws {
        // 1 ms pulses every 10 ms at 2 MS/s: 2,000 samples on in every 20,000.
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, modeName: "single tuner")
        let pulsed = SimulatedEmitter(name: "pulse", frequencyHz: 10e6, levelDBFS: 0, kind: .pulsed(periodSeconds: 0.01, widthSeconds: 0.001))
        var generator = SimulatedSignalGenerator(emitters: [pulsed], channelSettings: [settings], noiseDBFS: -100)
        let block = try XCTUnwrap(generator.nextBlocks(count: 40_000).first)
        var on = 0
        for n in 0 ..< block.count {
            let magnitude: Float = abs(block.samples[2 * n]) + abs(block.samples[2 * n + 1])
            if magnitude > 0.5 { on += 1 }
        }
        XCTAssertEqual(Double(on), 4_000, accuracy: 4)
    }

    func testDualTunerDeliversTwoIndependentChannels() throws {
        let tones = [
            SimulatedEmitter(name: "a", frequencyHz: 100.1e6, levelDBFS: -20),
            SimulatedEmitter(name: "b", frequencyHz: 433.42e6, levelDBFS: -20),
        ]
        var generator = SimulatedSignalGenerator(emitters: tones, channelSettings: dual(100e6, 433.92e6))
        let blocks = generator.nextBlocks(count: 4_096)
        XCTAssertEqual(blocks.map(\.channel), [0, 1])
        XCTAssertEqual(try peakOffset(blocks[0]), 100e3, accuracy: 2e6 / 4_096)
        XCTAssertEqual(try peakOffset(blocks[1]), -500e3, accuracy: 2e6 / 4_096)
    }

    func testRetuningKeepsSampleCount() throws {
        let tone = SimulatedEmitter(name: "tone", frequencyHz: 10.1e6, levelDBFS: -20)
        var generator = SimulatedSignalGenerator(emitters: [tone], channelSettings: [single])
        _ = generator.nextBlocks(count: 4_096)
        var moved = single
        moved.centerFrequencyHz = 10.3e6
        generator.update([moved])
        let block = try XCTUnwrap(generator.nextBlocks(count: 4_096).first)
        XCTAssertEqual(block.startIndex, 4_096)
        XCTAssertEqual(try peakOffset(block), -200e3, accuracy: 2e6 / 4_096)
    }

    func testValidationAgainstTheProfile() throws {
        let profile = ReceiverProfile.rspduo
        XCTAssertNoThrow(try profile.validate([single]))
        XCTAssertNoThrow(try profile.validate(dual(10e6, 20e6)))
        XCTAssertThrowsError(try profile.validate([dual(10e6, 20e6)[0]])) { error in
            XCTAssertEqual(error as? ReceiverError, .wrongChannelCount(expected: 2, got: 1))
        }
        var tooFast = dual(10e6, 20e6)
        tooFast[1].sampleRate = 6e6
        XCTAssertThrowsError(try profile.validate(tooFast))
        var hiZAtVHF = single
        hiZAtVHF.centerFrequencyHz = 145e6
        XCTAssertThrowsError(try profile.validate([hiZAtVHF])) { error in
            guard case .invalidSettings(let issues)? = error as? ReceiverError else { return XCTFail("\(error)") }
            XCTAssertEqual(issues.count, 1)
        }
        // AGC is a warning, not an error: allowed, but reported.
        var agc = single
        agc.gain = .agc
        XCTAssertNoThrow(try profile.validate([agc]))
        XCTAssertTrue(profile.issues(with: agc).contains(.agcInMeasurementMode))
    }

    func testStreamDeliversContiguousBlocksAndStops() async throws {
        let receiver = try SimulatedReceiver(settings: [single], pacing: .accelerated(20))
        XCTAssertEqual(receiver.state, .idle)
        XCTAssertEqual(receiver.info.kind, .receiver)
        let stream = receiver.makeBlockStream()
        XCTAssertEqual(receiver.state, .streaming)
        var next = 0
        var received = 0
        for await block in stream {
            XCTAssertEqual(block.startIndex, next)
            XCTAssertEqual(block.count, 40_000)
            next += block.count
            received += 1
            if received == 5 { break }
        }
        receiver.stop()
        XCTAssertEqual(receiver.state, .idle)
        receiver.close()
        XCTAssertEqual(receiver.state, .closed)
        XCTAssertThrowsError(try receiver.tune(to: 11e6))
    }

    /// On a busy computer the reader can fall seconds behind.
    func testAReaderThatFallsBehindLosesNothing() async throws {
        let slow = ReceiverSettings(sampleRate: 62_500, centerFrequencyHz: 10e6)
        let receiver = try SimulatedReceiver(profile: .synthetic(sampleRate: 62_500), settings: [slow], pacing: .accelerated(20))
        defer { receiver.close() }
        var next = 0
        for await block in receiver.makeBlockStream() {
            XCTAssertEqual(block.startIndex, next)
            next = block.startIndex + block.count
            // 3 s of signal at this pace, about 150 blocks.
            if block.startIndex == 0 { try await Task.sleep(for: .milliseconds(150)) }
            if next > 5 * 62_500 { break }
        }
    }

    func testTuneWhileStreaming() async throws {
        let receiver = try SimulatedReceiver(settings: [single], pacing: .accelerated(20))
        let stream = receiver.makeBlockStream()
        var sawNewFrequency = false
        var count = 0
        for await block in stream {
            count += 1
            if count == 2 { try receiver.tune(to: 10.5e6) }
            if block.centerFrequency == 10.5e6 { sawNewFrequency = true; break }
            // The stream may hold a full backlog made before the retune,
            // so a slow runner can see that many old blocks first.
            if count > SimulatedReceiver.backlog + 100 { break }
        }
        receiver.close()
        XCTAssertTrue(sawNewFrequency)
        XCTAssertEqual(receiver.settings.centerFrequencyHz, 10.5e6)
        XCTAssertThrowsError(try receiver.tune(to: 10e6, channel: 1))
    }

    func testCatalogListsTheSimulatedDriver() throws {
        let catalog = ReceiverCatalog(drivers: [SimulatedReceiverDriver()])
        let entries = catalog.scan()
        XCTAssertEqual(entries.count, 1)
        let device = try XCTUnwrap(entries.first?.devices.first)
        XCTAssertEqual(device.profileID, "sdrplay-rspduo")
        let driver = try XCTUnwrap(catalog.driver(named: device.driverName))
        let receiver = try driver.open(device, settings: [single], profile: nil)
        XCTAssertEqual(receiver.profile.id, "sdrplay-rspduo")
        receiver.close()
    }
}
