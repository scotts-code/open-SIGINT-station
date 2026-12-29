// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore
@testable import SIGINTStation
import XCTest

final class ChannelizerTests: XCTestCase {
    private static let rate = 2e6

    /// A complex tone of amplitude `amplitude` at `offset` Hz.
    private static func tone(_ start: Int, count: Int, offset: Double, amplitude: Float = 0.5, center: Double = 10e6,
                             channel: Int = 0) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let phase = 2 * Double.pi * offset * Double(start + n) / rate
            samples[2 * n] = amplitude * Float(cos(phase))
            samples[2 * n + 1] = amplitude * Float(sin(phase))
        }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: start, channel: channel)
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Double {
        var sum = 0.0
        for v in samples { sum += Double(v) * Double(v) }
        return sqrt(sum / Double(max(samples.count / 2, 1)))
    }

    private static func run(_ tap: ChannelTap, offset: Double, blocks: Int = 40, size: Int = 50_000) -> [Float] {
        var out: [Float] = []
        for b in 0 ..< blocks {
            out += tap.process(tone(b * size, count: size, offset: offset))?.samples ?? []
        }
        return out
    }

    func testDecimationFavoursHalfBands() {
        // 3 kHz out of 2 MS/s: eight half-bands to 7.8 kS/s (at least 2.5
        // times the width), then the band-edge filter at that rate.
        XCTAssertEqual(dsp_ddc_preferred_decimation(Self.rate, 3_000, 7_500), 256)
        let tap = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        _ = tap.process(Self.tone(0, count: 1_000, offset: 0))
        XCTAssertEqual(tap.decimation, 256)
        XCTAssertEqual(tap.outputRate, Self.rate / 256)
        // A short last filter, where one full-rate filter needs thousands of taps.
        var config = dsp_ddc_config(input_rate: Self.rate, offset_hz: 0, bandwidth_hz: 3_000, decimation: 256)
        let handle = dsp_ddc_create(&config)!
        defer { dsp_ddc_destroy(handle) }
        XCTAssertEqual(dsp_ddc_halfbands(handle), 8)
        XCTAssertLessThan(dsp_ddc_taps(handle), 200)
    }

    func testToneInTheBandKeepsItsLevel() {
        let tap = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        let out = Self.run(tap, offset: 201_000)
        // Skip the start (filters filling).
        XCTAssertEqual(Self.rms(out[(out.count / 4)...]), 0.5, accuracy: 0.01)
    }

    func testToneOutsideTheBandIsRejected() {
        let tap = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        let out = Self.run(tap, offset: 210_000)
        let level = Self.rms(out[(out.count / 4)...]) / 0.5
        XCTAssertLessThan(20 * log10(max(level, 1e-12)), -60)
        // Far away (where the half-bands fold): rejected too.
        let far = Self.run(ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000), offset: 200_000 + 7_812)
        XCTAssertLessThan(20 * log10(max(Self.rms(far[(far.count / 4)...]) / 0.5, 1e-12)), -60)
    }

    /// Cut into blocks of any size, the output is the same as in one block.
    func testBlocksJoinSeamlessly() {
        let whole = Self.tone(0, count: 300_000, offset: 201_234)
        let a = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        let one = a.process(whole)!.samples
        let b = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        var pieces: [Float] = []
        var index = 0
        var size = 777
        while index < 300_000 {
            let n = min(size, 300_000 - index)
            let block = IQBlock(samples: Array(whole.samples[(2 * index) ..< (2 * (index + n))]), sampleRate: Self.rate,
                                centerFrequency: 10e6, startIndex: index, channel: 0)
            pieces += b.process(block)!.samples
            index += n
            size = size * 7 % 9_973 + 300
        }
        XCTAssertEqual(one.count, pieces.count)
        XCTAssertLessThan(zip(one, pieces).map { abs($0 - $1) }.max() ?? 1, 1e-5)
    }

    /// The capture index of each output sample takes the filters' delay out:
    /// an impulse comes out at its own capture index.
    func testCaptureIndexTakesTheDelayOut() {
        let tap = ChannelTap(centerFrequency: 10e6, bandwidth: 20_000)
        var samples = [Float](repeating: 0, count: 2 * 400_000)
        let impulse = 123_456
        samples[2 * impulse] = 1
        let out = tap.process(IQBlock(samples: samples, sampleRate: Self.rate, centerFrequency: 10e6, startIndex: 1_000,
                                      channel: 0))!
        var peak = 0
        for n in 0 ..< out.count where hypot(out.samples[2 * n], out.samples[2 * n + 1]) > hypot(out.samples[2 * peak], out.samples[2 * peak + 1]) {
            peak = n
        }
        let at = out.captureIndex + peak * out.decimation
        XCTAssertEqual(Double(at), Double(1_000 + impulse), accuracy: Double(out.decimation))
    }

    func testGapOrRetuneStartsAgain() {
        let tap = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        XCTAssertEqual(tap.process(Self.tone(0, count: 10_000, offset: 0))?.startIndex, 0)
        XCTAssertGreaterThan(tap.process(Self.tone(10_000, count: 10_000, offset: 0))?.startIndex ?? 0, 0)
        // A gap.
        XCTAssertEqual(tap.process(Self.tone(30_000, count: 10_000, offset: 0))?.startIndex, 0)
        // A retune of the capture.
        _ = tap.process(Self.tone(40_000, count: 10_000, offset: 0))
        let retuned = tap.process(Self.tone(50_000, count: 10_000, offset: 0, center: 10.1e6))
        XCTAssertEqual(retuned?.startIndex, 0)
        XCTAssertEqual(retuned?.captureIndex ?? 0, 50_000 - tap.delay)
        // Another tuner's block.
        XCTAssertNil(tap.process(Self.tone(0, count: 10_000, offset: 0, channel: 1)))
    }

    /// Moving the channel keeps it running: no new start, the tone that is
    /// now in the band comes through.
    func testMoveFollowsTheNewCentre() {
        let tap = ChannelTap(centerFrequency: 10.2e6, bandwidth: 3_000)
        _ = Self.run(tap, offset: 301_000, blocks: 10)
        tap.move(to: 10.3e6)
        var out: [Float] = []
        for b in 10 ..< 40 { out += tap.process(Self.tone(b * 50_000, count: 50_000, offset: 301_000))?.samples ?? [] }
        XCTAssertEqual(Self.rms(out[(out.count / 4)...]), 0.5, accuracy: 0.01)
    }

    func testChannelizerFeedsEachChannelOfItsTuner() {
        let channels = Channelizer()
        let tuner0 = TunerRef(source: SourceID("rsp"), tuner: 0)
        let tuner1 = TunerRef(source: SourceID("rsp"), tuner: 1)
        let a = channels.open(ChannelSpec(tuner: tuner0, centerFrequencyHz: 10.2e6, bandwidthHz: 3_000, outputRate: 0))
        let b = channels.open(ChannelSpec(tuner: tuner0, centerFrequencyHz: 10.1e6, bandwidthHz: 12_000, outputRate: 48_000))
        let c = channels.open(ChannelSpec(tuner: tuner1, centerFrequencyHz: 10.2e6, bandwidthHz: 3_000, outputRate: 0))
        let results = channels.process(Self.tone(0, count: 100_000, offset: 200_000))
        XCTAssertEqual(results.map(\.0), [a, b])
        XCTAssertGreaterThanOrEqual(results[1].1.sampleRate, 48_000)
        // Same width and rate, new centre: moved, not replaced.
        let tap = channels.tap(a)
        channels.open(ChannelSpec(tuner: tuner0, centerFrequencyHz: 10.25e6, bandwidthHz: 3_000, outputRate: 0), id: a)
        XCTAssertTrue(channels.tap(a) === tap)
        XCTAssertEqual(tap?.centerFrequency, 10.25e6)
        channels.close(b)
        XCTAssertEqual(channels.ids, [a, c])
    }
}
