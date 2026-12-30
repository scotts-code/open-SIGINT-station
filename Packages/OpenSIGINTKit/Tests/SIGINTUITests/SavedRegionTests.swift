// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
import SIGINTSources
import XCTest
@testable import SIGINTUI

/// Boxes on a saved region that is played back. Its file is sampled faster
/// than the region is wide, so its outer part holds only what the filter
/// left, 100 dB under the noise: that must not count as the noise.
final class SavedRegionTests: XCTestCase {
    private struct Source: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 32) | (state << 32)
        }
        mutating func normal() -> Double {
            (-2 * log(Double.random(in: 1e-12 ..< 1, using: &self))).squareRoot() * cos(2 * .pi * Double.random(in: 0 ..< 1, using: &self))
        }
    }

    private let center = 146_000_000.0
    private let density = 1e-12

    private func box(_ frequency: ClosedRange<Double>, _ slice: RollingIQBuffer.Slice, savedBand: ClosedRange<Double>?) throws -> ExtractedRegion {
        let region = WaterfallRegion(channel: 0, frequency: frequency, lines: 0 ... 10, time: 0 ... slice.duration, samples: 0 ..< slice.count,
                                     sampleRate: slice.sampleRate)
        return try XCTUnwrap(ExtractedRegion(region: region, slice: slice, savedBand: savedBand) { Double($0) / slice.sampleRate })
    }

    private func slice(_ samples: [Float], rate: Double, center: Double) -> RollingIQBuffer.Slice {
        // As the raw signal buffer keeps it for a 14-bit receiver.
        RollingIQBuffer.Slice(samples: samples.map { ($0 * 32_768).rounded() / 32_768 }, sampleRate: rate, centerFrequency: center, startIndex: 0,
                              channel: 0, missingSamples: 0, tooOldSamples: 0, retuned: false)
    }

    /// Noise with a weak line that bends down 1.5 kHz, on nearly all the time.
    private func capture(seconds: Double) -> RollingIQBuffer.Slice {
        let rate = 200_000.0, count = Int(seconds * rate)
        var random = Source(state: 5), x = [Float](), phase = 0.0
        x.reserveCapacity(2 * count)
        let sigma = (density * rate / 2).squareRoot(), level = (density * 1_000).squareRoot()
        for i in 0 ..< count {
            let t = Double(i) / rate, on = t > 0.3 ? level : 0
            phase += 2 * .pi * (3_000 + 1_500 * exp(-t)) / rate
            x.append(Float(sigma * random.normal() + on * cos(phase)))
            x.append(Float(sigma * random.normal() + on * sin(phase)))
        }
        return slice(x, rate: rate, center: center)
    }

    private func save(_ region: ExtractedRegion) throws -> SigMFRecording {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let context = RecordingContext(receiver: .conservativeDefault(sampleRate: region.sampleRate),
                                       settings: ReceiverSettings(sampleRate: region.sampleRate, centerFrequencyHz: center))
        return try region.save(baseURL: folder.appendingPathComponent("region"), context: context)
    }

    func testABoxOnASavedRegionMeasuresTheSignalAndItsDrift() throws {
        let seconds = 6.0
        let first = try box((center - 20_000) ... (center + 20_000), capture(seconds: seconds), savedBand: nil)
        let file = try save(first)
        let band = try XCTUnwrap(SavedBand.limits(of: file.metadata))
        XCTAssertEqual(band.lowerBound, center - 20_000, accuracy: 0.01)
        XCTAssertEqual(band.upperBound, center + 20_000, accuracy: 0.01)

        let played = slice(first.samples, rate: first.sampleRate, center: first.centerFrequency)
        let half = first.sampleRate / 2
        for (name, reach) in [("whole file", half), ("wider", 0.8 * half), ("the band", 20_000), ("inside", 7_000)] {
            let region = try box((center - reach) ... (center + reach), played, savedBand: band)
            XCTAssertEqual(region.bandwidth, 2 * min(reach, 20_000), accuracy: 0.01, name)
            XCTAssertEqual(region.notes.contains { $0.contains("holds only") }, reach > 20_000, name)
            XCTAssertEqual(10 * log10(try XCTUnwrap(region.noise).density), -120, accuracy: 1, name)
            let result = RegionMeasurement.measure(region, receiver: nil, settings: nil, antenna: nil)
            let line = try XCTUnwrap(result.reports.first { $0.family == .continuous }, name)
            XCTAssertEqual(result.reports.filter { $0.family != .impulsive }.count, 1, name)
            XCTAssertEqual(line.power.value?.value ?? 0, -90, accuracy: 1.5, name)
            let drift = try XCTUnwrap(line.drift, name)
            XCTAssertEqual(drift.highest - drift.lowest, 1_100, accuracy: 150, name)
            XCTAssertLessThan(line.bandwidth?.occupied99.value?.value ?? 0, 400, name)
        }

        // Saved again from a box that reaches past the band: only the overlap.
        let again = try save(box((center - 5_000) ... (center + half), played, savedBand: band))
        let overlap = try XCTUnwrap(SavedBand.limits(of: again.metadata))
        XCTAssertEqual(overlap.lowerBound, center - 5_000, accuracy: 0.01)
        XCTAssertEqual(overlap.upperBound, center + 20_000, accuracy: 0.01)
        // And beside it there is nothing, which is said.
        XCTAssertTrue(try box((center + 25_000) ... (center + half), played, savedBand: band).notes.contains { $0.contains("outside the band") })
    }

    #if canImport(Observation)
    @MainActor
    func testThePlayingFilesBandIsKnownUntilItCloses() throws {
        let region = try box((center - 20_000) ... (center + 20_000), capture(seconds: 0.5), savedBand: nil)
        let file = try save(region).metadataURL, folder = file.deletingLastPathComponent()
        let controller = StationController(drivers: [], profileDirectory: folder.appendingPathComponent("Profiles"),
                                           recordingsDirectory: folder)
        controller.openRecording(url: file)
        XCTAssertEqual(try XCTUnwrap(controller.savedBand).lowerBound, center - 20_000, accuracy: 0.01)
        controller.close()
        XCTAssertNil(controller.savedBand)
    }

    /// The signal kept for a paused view outlives its recording, and keeps
    /// the band that recording held.
    @MainActor
    func testAPausedViewKeepsTheBandOfItsOwnRecording() async throws {
        let region = try box((center - 20_000) ... (center + 20_000), capture(seconds: 4), savedBand: nil)
        let file = try save(region).metadataURL, folder = file.deletingLastPathComponent()
        let controller = StationController(drivers: [], profileDirectory: folder.appendingPathComponent("Profiles"),
                                           recordingsDirectory: folder, historyRows: 64)
        defer { controller.close() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0 ..< 1_500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition())
        }
        controller.openRecording(url: file)
        try await wait { controller.displayHistory.count >= 20 }
        let band = try XCTUnwrap(controller.savedBand)
        controller.holdViewForSelection()
        try await wait { !controller.pausedSignals.isEmpty }
        let top = try XCTUnwrap(controller.historyAnchor)

        controller.close()
        XCTAssertNil(controller.savedBand)
        let late = try XCTUnwrap(controller.region(fromLine: top - 6, toLine: top, frequencies: center - 10_000, center + 10_000))
        let found = await controller.rawSignal(of: late)
        XCTAssertEqual(try XCTUnwrap(found).savedBand, band)

        // The next recording starts live, so nothing of this one is kept for it.
        controller.openRecording(url: file)
        XCTAssertTrue(controller.pausedSignals.isEmpty)
    }
    #endif

    /// The Radar Analysis window reads the raw samples itself.
    func testRadarPulsesInASavedRegionStandOverItsOwnNoise() throws {
        let rate = 400_000.0, count = 400_000
        var random = Source(state: 9), x = [Float]()
        let sigma = (density * rate / 2).squareRoot(), level = 30 * sigma
        for i in 0 ..< count {
            let on = i % 400 < 20 ? level : 0
            x.append(Float(sigma * random.normal() + on))
            x.append(Float(sigma * random.normal()))
        }
        let cut = try XCTUnwrap(Channel(from: x, sampleRate: rate, offset: 0, bandwidth: 100_000, decimation: 1))
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: rate), settings: ReceiverSettings(sampleRate: rate, centerFrequencyHz: center),
                                       antenna: nil)
        let band = AnalysisBand(mode: .manual(lower: center - 150_000, upper: center + 150_000))
        let result = try RadarAnalyzer().analyze(samples: slice(cut.samples, rate: rate, center: center).samples, sampleRate: rate, centerFrequency: center,
                                                 band: band, recorded: (center - 50_000) ... (center + 50_000), accuracy: accuracy).get()
        XCTAssertEqual(result.emitters.count, 1)
        XCTAssertEqual(result.emitters.first?.report.pulses?.pri.meanPRI.value?.value ?? 0, 0.001, accuracy: 1e-6)
    }

    func testLimitsOfOlderRegionsComeFromTheDescription() {
        func metadata(_ text: String?, _ more: [String: JSONValue] = [:]) -> SigMFMetadata {
            var global = more
            if let text { global["core:description"] = .string(text) }
            return SigMFMetadata(global: global, captures: [["core:sample_start": 0, "core:frequency": .double(146_686_179.5)]], annotations: [])
        }
        let old = "Region 119.488 kHz wide around 146.686 MHz, cut from the 2.000 MS/s capture"
        XCTAssertEqual(SavedBand.limits(of: metadata(old)), 146_626_435.5 ... 146_745_923.5)
        XCTAssertEqual(SavedBand.limits(of: metadata(old, SavedBand.fields(1 ... 2))), 1 ... 2)
        XCTAssertNil(SavedBand.limits(of: metadata(nil)))
        XCTAssertNil(SavedBand.limits(of: metadata("Region 5 of my notes")))
    }

    func testSmallUncertaintiesAndStaggersReadClearly() {
        func u(_ value: Double, _ unit: ParameterUnit) -> String { RegionMeasurement.formatUncertainty(value, unit) }
        XCTAssertEqual(u(0.3, .decibels), "0.3 dB")
        XCTAssertEqual(u(0.012, .dBFS), "0.01 dB")
        XCTAssertEqual(u(4e-9, .seconds), "0.004 µs")
        XCTAssertEqual(u(1e-6, .hertz), "<0.001 Hz")
        XCTAssertEqual(u(0.02, .percent), "0.02%")
        let levels = [1e-3, 1.15e-3, 800.1e-6].map { MeasuredValue($0, uncertainty: 1e-7, unit: .seconds) }
        XCTAssertEqual(RegionMeasurement.staggerRows(levels, signal: "").map(\.value), ["1000.0 µs", "1150.0 µs", "800.1 µs"])
    }
}
