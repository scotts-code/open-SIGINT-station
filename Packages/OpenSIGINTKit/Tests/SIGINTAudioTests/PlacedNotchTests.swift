// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTAudio
import XCTest

final class PlacedNotchTests: XCTestCase {
    private let rate = 24_000.0
    private let center = 432_001_500.0

    private func carrier(at frequency: Double, seconds: Double = 1, amplitude: Double = 0.1) -> [Float] {
        var out: [Float] = []
        for n in 0 ..< Int(seconds * rate) {
            let angle: Double = 2 * Double.pi * (frequency - center) * Double(n) / rate
            out.append(Float(amplitude * cos(angle)))
            out.append(Float(amplitude * sin(angle)))
        }
        return out
    }

    /// What is left of a carrier after the filter settles, dB.
    private func left(at frequency: Double, bands: [NotchBand], block: Int = 1_000) -> Double {
        let x = carrier(at: frequency)
        return 10 * log10(power(run(NotchFilter(), x, bands: bands, block: block)) / power(x))
    }

    private func run(_ filter: NotchFilter, _ x: [Float], bands: [NotchBand], block: Int = 1_000) -> [Float] {
        var out: [Float] = []
        for from in stride(from: 0, to: x.count, by: 2 * block) {
            out += filter.process(Array(x[from ..< min(from + 2 * block, x.count)]), sampleRate: rate, center: center, bands: bands)
        }
        return out
    }

    private func power(_ x: [Float]) -> Double {
        var sum = 1e-30
        for v in x.suffix(x.count / 2) { sum += Double(v) * Double(v) }
        return sum
    }

    func testTakesOutItsWidthAndNothingElse() {
        let band = NotchBand(frequency: 432_000_002, width: 120)
        XCTAssertLessThan(left(at: 432_000_002, bands: [band]), -80)
        XCTAssertLessThan(left(at: 432_000_022, bands: [band]), -35)
        XCTAssertEqual(left(at: 432_000_062, bands: [band]), -3, accuracy: 0.2)
        XCTAssertGreaterThan(left(at: 432_000_122, bands: [band]), -0.1)
        XCTAssertGreaterThan(left(at: 431_999_882, bands: [band]), -0.1)
        // The same distance on the other side of the channel's middle.
        XCTAssertGreaterThan(left(at: 432_002_998, bands: [band]), -0.01)
    }

    func testSeveralAndUnevenBlocks() {
        let bands = [NotchBand(frequency: 432_000_002, width: 60), NotchBand(frequency: 432_002_936, width: 300)]
        XCTAssertLessThan(left(at: 432_000_002, bands: bands, block: 37), -60)
        XCTAssertLessThan(left(at: 432_002_936, bands: bands, block: 37), -80)
        XCTAssertGreaterThan(left(at: 432_001_600, bands: bands, block: 37), -0.1)
    }

    func testNothingInsideTheChannelLeavesTheSamplesAlone() {
        let x = carrier(at: 432_001_600)
        XCTAssertTrue(run(NotchFilter(), x, bands: []) == x)
        XCTAssertTrue(run(NotchFilter(), x, bands: [NotchBand(frequency: 435_003_000, width: 120)]) == x)
    }

    /// Dragging an edge moves the filter on without the spike coming back.
    func testWideningGoesOnFromWhereItWas() {
        let filter = NotchFilter(), x = carrier(at: 432_000_002)
        _ = run(filter, x, bands: [NotchBand(frequency: 432_000_002, width: 100)])
        var loudest: Float = 0
        for width in stride(from: 100.0, through: 200.0, by: 10) {
            for v in run(filter, Array(x.prefix(480)), bands: [NotchBand(frequency: 432_000_002, width: width)]) { loudest = max(loudest, abs(v)) }
        }
        XCTAssertLessThan(loudest, 0.02)
    }

    func testTheNearestWinWhenThereAreTooMany() {
        let bands = (0 ..< 20).map { (i: Int) -> NotchBand in NotchBand(frequency: center + Double(i) * 500, width: 50) }
        let used = NotchFilter.inside(bands, center: center, sampleRate: rate)
        XCTAssertEqual(used.count, NotchFilter.mostBands)
        XCTAssertEqual(used.map(\.frequency).max(), center + 5_500)
    }

    func testWidthStaysInRange() {
        var notch = PlacedNotch(id: 1, frequency: 1e6, width: 1)
        XCTAssertEqual(notch.width, 10)
        notch.width = 1e6
        XCTAssertEqual(notch.width, 20_000)
        notch.width = .nan
        XCTAssertEqual(notch.width, PlacedNotch.defaultWidth)
    }
}
