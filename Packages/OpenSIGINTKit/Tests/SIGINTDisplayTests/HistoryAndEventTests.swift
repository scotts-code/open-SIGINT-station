// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class HistoryAndEventTests: XCTestCase {
    /// A deterministic noise source (no Foundation randomness), so the tests
    /// give the same answer every run.
    private struct Noise {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float((state >> 40) & 0xFFFF) / 65_535
        }
    }

    private func line(_ number: Int, levels: [Float] = [-90, -80, -70], center: Double? = 10e6) -> HistoryLine {
        HistoryLine(time: Double(number), sampleIndex: number * 1_000, samplesPerLine: 256, centerFrequency: center,
                    sampleRate: 2e6, levels: DisplayHistory.quantize(levels), floorDB: -100, ceilingDB: -40)
    }

    func testHistoryNumbersLinesAndKeepsTheNewest() {
        var history = DisplayHistory(capacity: 4)
        for i in 0 ..< 10 { history.append(line(i)) }
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(history.oldestNumber, 6)
        XCTAssertEqual(history.newestNumber, 9)
        XCTAssertNil(history.line(number: 5))
        XCTAssertEqual(history.line(number: 7)?.time, 7)
        XCTAssertEqual(history.newestFirst(limit: 3).map(\.time), [9, 8, 7])
        XCTAssertEqual(history.number(atOrBefore: 8.5), 8)
        XCTAssertNil(history.number(atOrBefore: 2))

        history.resize(capacity: 2)
        XCTAssertEqual(history.newestFirst(limit: 10).map(\.time), [9, 8])
        history.append(line(10))
        XCTAssertEqual(history.oldestNumber, 9)
        history.resize(capacity: 5)
        history.append(line(11))
        XCTAssertEqual(history.newestFirst(limit: 10).map(\.time), [11, 10, 9])
        XCTAssertEqual(history.line(number: 10)?.time, 10)
    }

    func testQuantizationIsWithinHalfAStep() {
        for db in stride(from: Float(-169), through: -1, by: 3.7) {
            let back = DisplayHistory.level(byte: DisplayHistory.byte(level: db))
            XCTAssertEqual(back, db, accuracy: DisplayHistory.stepDB / 2 + 1e-4)
        }
        XCTAssertEqual(DisplayHistory.byte(level: -400), 0)
        XCTAssertEqual(DisplayHistory.byte(level: 20), 255)
        XCTAssertEqual(DisplayHistory.quantize([Float](repeating: -50, count: 32_768)).count, 4_096)
    }

    func testResampleKeepsPeaksAndPlacesOtherTunings() {
        var levels = [Float](repeating: -100, count: 1_000)
        levels[500] = -20
        let stored = line(0, levels: levels)
        // Whole span into 10 columns: the peak lands in column 5.
        let whole = DisplayHistory.resample(stored, visible: stored.span, columns: 10)
        XCTAssertEqual(whole[5], -20, accuracy: 0.7)
        XCTAssertEqual(whole[0], -100, accuracy: 0.7)
        // A line from another tuning, outside the view, draws as nothing.
        let elsewhere = line(1, levels: levels, center: 20e6)
        XCTAssertEqual(DisplayHistory.resample(elsewhere, visible: stored.span, columns: 4), [-300, -300, -300, -300])
        XCTAssertEqual(stored.level(at: 10e6 + 1) ?? 0, -20, accuracy: 0.7)
        XCTAssertNil(stored.level(at: 30e6))
    }

    func testCostEstimates() {
        // An hour at 30 lines/s at 4,096 columns is about 450 MB.
        let bytes = DisplayHistory.estimatedBytes(seconds: 3_600, linesPerSecond: 30)
        XCTAssertGreaterThan(bytes, 430_000_000)
        XCTAssertLessThan(bytes, 460_000_000)
        XCTAssertEqual(formattedBytes(442_000_000), "442 MB")
        XCTAssertEqual(formattedBytes(1_770_000_000), "1.8 GB")
    }

    // MARK: Events

    private struct Scene {
        var noise = Noise()
        var bins = 2_048
        var detector = SpectrumEventDetector()
        var list = SpectrumEventList()
        var line = 0

        mutating func step(impulse: Float = 0, from edge: Int = 0, carrierAt: Int? = nil, carrierLevel: Float = -50, steadyCarrier: Bool = true) {
            var spectrum = [Float](repeating: 0, count: bins)
            for i in 0 ..< bins { spectrum[i] = -100 + 6 * noise.next() + (i >= edge ? impulse : 0) }
            // A strong carrier that is always there: never an event.
            if steadyCarrier { spectrum[300] = -40 }
            if let c = carrierAt { spectrum[c] = carrierLevel; spectrum[c + 1] = carrierLevel }
            let changes = detector.process(spectrum, line: line, time: Double(line) / 30, sampleIndex: (line + 1) * 66_666,
                                           samplesPerLine: 4_096, channel: 0, centerFrequency: 10e6, sampleRate: 2e6,
                                           linesPerSecond: 30)
            list.apply(changes)
            line += 1
        }
    }

    func testMarksBroadbandImpulsesButNotSteadyCarriers() {
        var scene = Scene()
        for _ in 0 ..< 120 { scene.step() }
        XCTAssertTrue(scene.list.events.isEmpty, "\(scene.list.events)")
        for _ in 0 ..< 3 { scene.step(impulse: 8) }
        for _ in 0 ..< 60 { scene.step() }
        for _ in 0 ..< 2 { scene.step(impulse: 6) }
        for _ in 0 ..< 30 { scene.step() }
        let impulses = scene.list.events.filter { $0.kind == .impulse }
        XCTAssertEqual(impulses.count, 2)
        XCTAssertEqual(impulses.first?.lastLine, 122)
        XCTAssertEqual(impulses.first?.firstLine, 120)
        XCTAssertFalse(impulses.contains(where: \.isOpen))
        XCTAssertEqual(Double(impulses[0].peakExcessDB), 8, accuracy: 1)
        // It covers most of the 2 MHz (all but the roll-off edges).
        XCTAssertGreaterThan(impulses[0].bandwidth, 1.5e6)
        XCTAssertTrue(scene.list.events.allSatisfy { $0.kind == .impulse })
    }

    /// 881 MHz at 6 MS/s, as on Scott's RSPduo: a quiet gap lies between the
    /// wide carrier and another signal at the lower edge of the clean range.
    /// Bursts of both at once don't reach across the gap, so they are no
    /// impulse; a click that fills the gap is one.
    func testBurstsOfTwoSignalsAtOnceAreNoImpulse() {
        var detector = SpectrumEventDetector()
        detector.usableFraction = 0.8
        var list = SpectrumEventList()
        var random = SplitMix(seed: 11)
        func gauss() -> Float { Float((0 ..< 6).reduce(0.0) { sum, _ in sum + random.next01() } - 3) * 1.4 }
        var line = 0
        func step(lower: Float, main: Float, click: Float = -200) {
            let bins = (0 ..< 2_048).map { i -> Float in
                // 878.68, 880.31 and 882.7 MHz of 878 to 884.
                let level: Float = i < 232 ? -72 + lower : i < 788 ? -96 : i < 1_604 ? -80 + main : -84 + main / 2
                let power: Float = pow(10, level / 10) + pow(10, click / 10)
                return 10 * log10(power) + gauss()
            }
            list.apply(detector.process(bins, line: line, time: Double(line) / 30, sampleIndex: line * 200_000, samplesPerLine: 200_000,
                                        channel: 0, centerFrequency: 881e6, sampleRate: 6e6, linesPerSecond: 30))
            line += 1
        }
        for _ in 0 ..< 90 { step(lower: 0, main: 0) }
        for burst in 0 ..< 40 {
            for _ in 0 ..< 1 + burst % 4 { step(lower: burst % 3 == 0 ? 12 : 0, main: 8 + Float(burst % 3) * 4) }
            for _ in 0 ..< 5 + burst % 6 { step(lower: burst % 5 == 0 ? 12 : 0, main: 0) }
        }
        XCTAssertEqual(list.events.map(\.kind), [.burstySignal])
        XCTAssertEqual(list.events.first?.frequency.lowerBound ?? 0, 880.31e6, accuracy: 0.1e6)
        for _ in 0 ..< 2 { step(lower: 0, main: 0, click: -68) }
        for _ in 0 ..< 10 { step(lower: 0, main: 0) }
        XCTAssertEqual(list.events.map(\.kind), [.burstySignal, .impulse])
        // Weaker than the lower signal, which it can't lift: still an impulse.
        for _ in 0 ..< 2 { step(lower: 12, main: 0, click: -72) }
        for _ in 0 ..< 10 { step(lower: 0, main: 0) }
        XCTAssertEqual(list.events.map(\.kind), [.burstySignal, .impulse, .impulse])
    }

    /// Traffic on a wideband carrier whose lower edge is on screen, as at
    /// 881 MHz as Scott's RSPduo hears it: the carrier starts 0.1 MHz inside
    /// the clean range, its spill beside it rises with it (20 dB down), and
    /// the traffic changes the level and which part of the carrier is loud.
    func testACellularCarrierNearTheEdgeOfTheRangeIsOneSignal() {
        var detector = SpectrumEventDetector()
        detector.usableFraction = 0.8
        var list = SpectrumEventList()
        var random = SplitMix(seed: 7)
        func gauss() -> Float { Float((0 ..< 6).reduce(0.0) { sum, _ in sum + random.next01() } - 3) * 1.4 }
        var line = 0
        func step(load: Float, from: Int, to: Int, click: Float = -200) {
            let bins = (0 ..< 2_048).map { i -> Float in
                let own: Float = i < 317 ? -98 : -78
                let gain: Float = i < 317 || (from ..< to).contains(i) ? load : min(load, 0)
                let power: Float = pow(10, (own + gain) / 10) + pow(10, click / 10)
                return 10 * log10(power) + gauss()
            }
            list.apply(detector.process(bins, line: line, time: Double(line) / 30, sampleIndex: line * 66_667, samplesPerLine: 66_667,
                                        channel: 0, centerFrequency: 881e6, sampleRate: 2e6, linesPerSecond: 30))
            line += 1
        }
        for _ in 0 ..< 120 { step(load: 0, from: 317, to: 2_048) }
        for burst in 0 ..< 60 {
            // Now and then only the upper or the lower part is loaded.
            let part = burst % 5 == 3 ? (317, 1_500) : burst % 5 == 4 ? (700, 2_048) : (317, 2_048)
            for _ in 0 ..< 2 + burst % 5 { step(load: 6 + Float(burst % 3) * 7, from: part.0, to: part.1) }
            for _ in 0 ..< 6 + burst % 7 { step(load: burst % 4 == 0 ? -12 : 0, from: 317, to: 2_048) }
        }
        let bursty = list.events.filter { $0.kind == .burstySignal }
        XCTAssertEqual(bursty.count, 1)
        XCTAssertLessThanOrEqual(list.events.count, 3, "\(list.events.map(\.kind))")
        XCTAssertEqual(bursty.first?.frequency.lowerBound ?? 0, 880.31e6, accuracy: 60e3)
        // Lightning over the same carrier fills the whole range, the quiet
        // part too: still an impulse of its own.
        let before = list.events.count
        for _ in 0 ..< 60 { step(load: 0, from: 317, to: 2_048) }
        for _ in 0 ..< 3 { step(load: 0, from: 317, to: 2_048, click: -68) }
        for _ in 0 ..< 30 { step(load: 0, from: 317, to: 2_048) }
        XCTAssertEqual(list.events.count, before + 1)
        XCTAssertEqual(list.events.last?.kind, .impulse)
    }

    /// 881 MHz: one bursty signal, not a mark for every burst.
    func testARunOfRisesInOneBandIsOneBurstySignal() throws {
        var scene = Scene()
        for _ in 0 ..< 120 { scene.step() }
        for burst in 0 ..< 20 {
            for _ in 0 ..< 3 + burst % 4 { scene.step(impulse: 8, from: 600) }
            for _ in 0 ..< 12 { scene.step() }
            if burst == 3 { XCTAssertEqual(scene.list.events.map(\.kind), Array(repeating: .impulse, count: 4)) }
        }
        XCTAssertEqual(scene.list.events.map(\.kind), [.burstySignal])
        let signal = try XCTUnwrap(scene.list.events.first)
        XCTAssertTrue(signal.isOpen)
        XCTAssertEqual(signal.firstLine, 120)
        XCTAssertEqual(signal.bursts?.count, 20)
        XCTAssertEqual(try XCTUnwrap(signal.onShare), 4.5 / 16.5, accuracy: 0.06)
        // Column 600 of 2,048 over 2 MHz.
        XCTAssertEqual(signal.frequency.lowerBound, 9e6 + 600 * 2e6 / 2_048, accuracy: 60_000)
        XCTAssertGreaterThan(signal.frequency.upperBound, 10.8e6)
        // An impulse over the whole band meanwhile is still its own.
        for _ in 0 ..< 2 { scene.step(impulse: 9) }
        for _ in 0 ..< 60 { scene.step() }
        XCTAssertEqual(scene.list.events.map(\.kind), [.burstySignal, .impulse])
        // Off for ten seconds: over, and it ends with its last burst.
        for _ in 0 ..< 300 { scene.step() }
        let ended = try XCTUnwrap(scene.list.events.first)
        XCTAssertFalse(ended.isOpen)
        XCTAssertEqual(ended.lastLine, signal.lastLine)
    }

    /// Clicks across the whole band stay separate, however many.
    func testManyShortImpulsesStayImpulses() {
        var scene = Scene()
        for _ in 0 ..< 120 { scene.step() }
        for _ in 0 ..< 20 {
            for _ in 0 ..< 2 { scene.step(impulse: 8) }
            for _ in 0 ..< 13 { scene.step() }
        }
        XCTAssertEqual(scene.list.events.map(\.kind), Array(repeating: .impulse, count: 20))
    }

    /// 881.583 MHz at 2 MS/s: a cellular signal wider than the span, sloping
    /// 10 dB across it, with 4 short bursts a second. No edge shows, so it
    /// can't be told from noise, but it is no crowd of impulses.
    func testManyBurstsOfASignalWiderThanTheSpanAreOneEntry() throws {
        var detector = SpectrumEventDetector()
        detector.usableFraction = 0.8
        var list = SpectrumEventList()
        var random = SplitMix(seed: 5)
        func gauss() -> Float { Float((0 ..< 6).reduce(0.0) { sum, _ in sum + random.next01() } - 3) * 1.4 }
        var line = 0
        func step(_ load: Float, partly: Bool = false) {
            let bins = (0 ..< 2_048).map { i -> Float in
                let place = Float(i) / 2_048
                // The receiver's filter falls off at both edges.
                let edge = max(0, 0.08 - min(place, 1 - place)) * 300
                return -76 - 10 * place - edge + (partly && place > 0.7 ? 0 : load) + gauss()
            }
            list.apply(detector.process(bins, line: line, time: Double(line) / 30, sampleIndex: line * 66_666, samplesPerLine: 4_096,
                                        channel: 0, centerFrequency: 881.583e6, sampleRate: 2e6, linesPerSecond: 30))
            line += 1
        }
        for _ in 0 ..< 90 { step(0) }
        for burst in 0 ..< 90 {
            for _ in 0 ..< 1 + burst % 3 { step(6 + Float(burst % 5) * 3, partly: burst % 7 == 3) }
            for _ in 0 ..< 4 + burst % 4 { step(0) }
        }
        let first = try XCTUnwrap(list.events.first { $0.kind == .burstySignal })
        XCTAssertEqual(list.events.map(\.kind), [.burstySignal])
        XCTAssertEqual(first.bursts?.fillsSpan, true)
        XCTAssertGreaterThan(first.bursts?.count ?? 0, 80)
        XCTAssertGreaterThan(first.bandwidth, 1.5e6)
        XCTAssertEqual(first.name, "Bursts across the span")
        // Then quiet, and a click on its own is an impulse again.
        for _ in 0 ..< 330 { step(0) }
        for _ in 0 ..< 2 { step(9) }
        for _ in 0 ..< 10 { step(0) }
        XCTAssertEqual(list.events.map(\.kind), [.burstySignal, .impulse])
    }

    func testMarksANewCarrierOnceAndEndsItWhenItGoes() {
        var scene = Scene()
        for _ in 0 ..< 120 { scene.step() }
        for _ in 0 ..< 200 { scene.step(carrierAt: 1_400) }
        let open = scene.list.events.filter { $0.kind == .newCarrier }
        XCTAssertEqual(open.count, 1)
        XCTAssertTrue(open[0].isOpen)
        // Bin 1,400 of 2,048 across 9 to 11 MHz.
        let expected = 9e6 + 1_400.5 * 2e6 / 2_048
        XCTAssertEqual(open[0].centerFrequency, expected, accuracy: 3e3)
        for _ in 0 ..< 60 { scene.step() }
        let closed = scene.list.events.filter { $0.kind == .newCarrier }
        XCTAssertEqual(closed.count, 1)
        XCTAssertFalse(closed[0].isOpen)
        XCTAssertGreaterThan(closed[0].duration, 6)
    }

    func testDetectorsCanBeSwitchedOffAndNarrowCarriersIgnored() {
        // Impulses off: an impulse is not marked, a carrier still is.
        var scene = Scene()
        scene.detector.detectImpulses = false
        for _ in 0 ..< 120 { scene.step() }
        for _ in 0 ..< 3 { scene.step(impulse: 8) }
        for _ in 0 ..< 60 { scene.step(carrierAt: 1_400) }
        XCTAssertFalse(scene.list.events.contains { $0.kind == .impulse })
        XCTAssertEqual(scene.list.events.filter { $0.kind == .newCarrier }.count, 1)
        // Carriers switched off while one is open: it ends, and no new one starts.
        scene.detector.detectCarriers = false
        scene.step(carrierAt: 1_400)
        XCTAssertFalse(scene.list.events.contains(where: \.isOpen))
        for _ in 0 ..< 60 { scene.step(carrierAt: 600) }
        XCTAssertEqual(scene.list.events.filter { $0.kind == .newCarrier }.count, 1)
        // Impulses back on: marked again.
        scene.detector.detectImpulses = true
        for _ in 0 ..< 90 { scene.step() }
        for _ in 0 ..< 3 { scene.step(impulse: 8) }
        scene.step()
        XCTAssertEqual(scene.list.events.filter { $0.kind == .impulse }.count, 1)

        // A two-bin carrier is narrower than 10 kHz: not marked.
        var narrow = Scene()
        narrow.detector.carrierMinimumBandwidthHz = 10e3
        for _ in 0 ..< 120 { narrow.step() }
        for _ in 0 ..< 60 { narrow.step(carrierAt: 1_400) }
        XCTAssertTrue(narrow.list.events.isEmpty, "\(narrow.list.events)")
    }

    func testStepsThroughEventsAndSummarisesRepetition() {
        var list = SpectrumEventList()
        var events: [SpectrumEvent] = []
        for i in 0 ..< 6 {
            let start = Double(i) * 24 + (i % 2 == 0 ? 0.5 : -0.5)
            events.append(SpectrumEvent(id: i + 1, kind: .impulse, channel: 0, startTime: start, endTime: start + 0.03,
                                        firstLine: i * 720, lastLine: i * 720 + 1, firstSample: 0, lastSample: 0, sampleRate: 2e6,
                                        frequency: 9e6 ... 11e6, peakExcessDB: 8, peakLevelDB: -60, isOpen: false))
        }
        list.apply(events)
        XCTAssertEqual(list.step(from: nil, forward: false, kinds: [.impulse])?.id, 6)
        XCTAssertEqual(list.step(from: 3, forward: true, kinds: [.impulse])?.id, 4)
        XCTAssertNil(list.step(from: 6, forward: true, kinds: [.impulse]))
        XCTAssertNil(list.step(from: nil, forward: true, kinds: [.newCarrier]))
        list.prune(before: 1_500)
        XCTAssertEqual(list.events.first?.id, 4)

        let summary = RepetitionSummary(events)
        XCTAssertEqual(summary?.count, 6)
        XCTAssertEqual(summary?.medianInterval ?? 0, 23, accuracy: 1.01)
        XCTAssertEqual(summary?.longestDuration ?? 0, 0.03, accuracy: 1e-9)
        XCTAssertNil(RepetitionSummary(Array(events.prefix(2))))
    }

    // MARK: Trace

    func testMedianTraceIgnoresCarriersAndOccupancySeesSmallRises() {
        var noise = Noise()
        var lines: [HistoryLine] = []
        for n in 0 ..< 200 {
            var levels = [Float](repeating: 0, count: 1_024)
            let rise: Float = n % 50 == 0 ? 2 : 0
            for i in 0 ..< 1_024 { levels[i] = -100 + 4 * noise.next() + rise }
            // A strong carrier switching on and off every few lines.
            if n % 7 < 3 { for i in 500 ..< 510 { levels[i] = -30 } }
            lines.append(line(n, levels: levels))
        }
        let band = lines[0].span
        let median = IntensityTrace(lines: lines, band: band, metric: .median)
        XCTAssertEqual(median.values.count, 200)
        // The carrier does not move the median; the 2 dB rise does.
        XCTAssertLessThan(abs(median.values[1] - median.values[3]), 0.8)
        XCTAssertGreaterThan(median.values[50] - median.values[51], 1.3)

        let total = IntensityTrace(lines: lines, band: band, metric: .totalPower)
        XCTAssertGreaterThan(total.values[1] - total.values[3], 10, "carriers dominate the plain integral")

        let occupancy = IntensityTrace(lines: lines, band: band, metric: .occupancy, occupancyThresholdDB: 1.5)
        XCTAssertGreaterThan(occupancy.values[100], 3 * occupancy.values[101])
        // A band away from everything shows nothing.
        let empty = IntensityTrace(lines: lines, band: 50e6 ... 51e6, metric: .median)
        XCTAssertTrue(empty.values.allSatisfy(\.isNaN))
    }

    func testPeriodicityFindsTheRepeat() {
        var noise = Noise()
        // A burst every 24 s, sampled at 30 lines/s for 3 minutes.
        let interval = 1.0 / 30
        var values: [Float] = []
        for n in 0 ..< 5_400 {
            let t = Double(n) * interval
            let phase = t.truncatingRemainder(dividingBy: 24)
            values.append(noise.next() + (phase < 0.05 ? 5 : 0))
        }
        let estimate = PeriodicityEstimate(values: values, interval: interval)
        XCTAssertEqual(estimate?.period ?? 0, 24, accuracy: 0.1)
        XCTAssertGreaterThan(estimate?.strength ?? 0, 0.3)
        XCTAssertEqual(estimate?.cycles ?? 0, 7.5, accuracy: 0.1)

        var flat: [Float] = []
        for _ in 0 ..< 2_000 { flat.append(noise.next()) }
        XCTAssertLessThan(PeriodicityEstimate(values: flat, interval: interval)?.strength ?? 0, 0.15)
    }
}

extension HistoryAndEventTests {
    func testAutoPicksQuietZonesAwayFromCarriersAndEdges() {
        var state: UInt64 = 7
        func noise() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float((state >> 40) & 0xFFFF) / 65_535
        }
        var lines: [HistoryLine] = []
        for n in 0 ..< 100 {
            var levels = [Float](repeating: 0, count: 1_024)
            for i in 0 ..< 1_024 { levels[i] = -100 + 3 * noise() }
            for i in 0 ..< 30 { levels[i] = -120 }           // roll-off edge
            for i in 400 ..< 420 { levels[i] = -50 }          // steady carrier
            if n % 3 == 0 { for i in 600 ..< 700 { levels[i] = -70 } } // bursty signal
            lines.append(HistoryLine(time: Double(n), sampleIndex: n, samplesPerLine: 1, centerFrequency: 10e6, sampleRate: 2e6,
                                     levels: DisplayHistory.quantize(levels), floorDB: -100, ceilingDB: -40))
        }
        let span = lines[0].span
        let zones = BackgroundZones.quiet(lines: lines, span: span, count: 4)
        XCTAssertFalse(zones.isEmpty)
        let carrier = (9e6 + 400 * 2e6 / 1_024) ... (9e6 + 420 * 2e6 / 1_024)
        let bursts = (9e6 + 600 * 2e6 / 1_024) ... (9e6 + 700 * 2e6 / 1_024)
        for zone in zones {
            XCTAssertFalse(zone.overlaps(carrier), "\(zone)")
            XCTAssertFalse(zone.overlaps(bursts), "\(zone)")
            XCTAssertGreaterThan(zone.lowerBound, 9e6 + 0.08 * 2e6 - 1)
        }
        // The pooled trace over the zones is flat: no bursts leak in.
        let trace = IntensityTrace(lines: lines, bands: zones, metric: .median)
        XCTAssertLessThan(abs(trace.values[0] - trace.values[1]), 0.8)
    }
}

/// Repeatable random numbers.
private struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next01() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}
