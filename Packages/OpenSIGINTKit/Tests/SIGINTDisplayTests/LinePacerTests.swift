// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class LinePacerTests: XCTestCase {
    /// Feeds `seconds` of lines, each arriving when `arrival` says, and looks
    /// at the pacer 1,000 times a second. Returns when each line left.
    private func run(lines perSecond: Double, seconds: Double, arrival: (Double) -> Double) -> [(time: Double, left: Double)] {
        var pacer = LinePacer<Double>()
        let times = (1 ... Int(perSecond * seconds)).map { Double($0) / perSecond }
        var next = 0
        var left: [(time: Double, left: Double)] = []
        for step in 0 ..< Int((seconds + 1) * 1_000) {
            let now = Double(step) / 1_000
            while next < times.count, arrival(times[next]) <= now {
                pacer.add(times[next], time: times[next], now: now)
                next += 1
            }
            for time in pacer.take(now: now) { left.append((time, now)) }
        }
        return left
    }

    /// Pictures a second that show something new, at 58 a second.
    private func pictures(_ left: [(time: Double, left: Double)], from start: Double, to end: Double) -> Double {
        Double(Set(left.filter { $0.left >= start && $0.left < end }.map { Int($0.left * 58) }).count) / (end - start)
    }

    /// Samples in groups every 50 ms, every eighth group 45 ms late.
    private func grouped(_ time: Double) -> Double {
        let group = (time / 0.05 - 1e-9).rounded(.up)
        return group * 0.05 + (Int(group) % 8 == 0 ? 0.045 : 0)
    }

    func testLinesInGroupsLeaveOneByOne() {
        for (rate, wanted) in [(30.0, 29.5), (60.0, 50.0)] {
            let left = run(lines: rate, seconds: 10, arrival: grouped)
            XCTAssertEqual(left.map(\.time), left.map(\.time).sorted())
            XCTAssertEqual(left.count, Int(rate * 10), "no line is lost")
            XCTAssertGreaterThan(pictures(left, from: 2, to: 10), wanted)
            XCTAssertLessThan(left.map { $0.left - $0.time }.max() ?? 1, 0.1, "held no longer than the latest group needs")
        }
        // What it is for: as they arrive, the same lines make far fewer.
        let asTheyCome = (1 ... 300).map { (time: Double($0) / 30, left: grouped(Double($0) / 30)) }
        XCTAssertLessThan(pictures(asTheyCome, from: 2, to: 10), 21)
    }

    func testEvenLinesDoNotWait() {
        let left = run(lines: 30, seconds: 5) { $0 + 0.002 }
        XCTAssertLessThan(left.map { $0.left - $0.time }.max() ?? 1, 0.005)
    }

    func testOneLongHiccupDelaysOthersNoMoreThanTheLimitAndWearsOff() {
        let left = run(lines: 30, seconds: 20) { $0 > 5 && $0 < 5.6 ? 5.6 : $0 }
        XCTAssertEqual(left.count, 600)
        let after = left.filter { $0.time > 5.7 }.map { $0.left - $0.time }
        XCTAssertLessThanOrEqual(after.max() ?? 1, LinePacer<Double>.longestDelay + 0.002)
        XCTAssertLessThan(after.last ?? 1, 0.005)
    }

    func testACountThatStartsOverIsNotHeldBack() {
        var pacer = LinePacer<Int>()
        pacer.add(1, time: 100, now: 7)
        XCTAssertEqual(pacer.take(now: 7), [1])
        pacer.add(2, time: 0.02, now: 7.1)
        XCTAssertEqual(pacer.take(now: 7.1), [2])
        pacer.add(3, time: 0.05, now: 7.11)
        XCTAssertEqual(pacer.take(now: 7.11), [])
        XCTAssertEqual(pacer.nextDue ?? 0, 7.13, accuracy: 1e-9)
        XCTAssertEqual(pacer.takeAll(), [3])
        XCTAssertTrue(pacer.isEmpty)
    }

    /// Switching an RSPduo between its tuners starts the count of samples
    /// over in the same stream. A line still waiting then had its turn
    /// minutes away, and every later line waited behind it.
    func testLinesKeepComingWhenTheCountOfSamplesStartsOver() {
        var pacer = LinePacer<Int>()
        // Eight minutes in, lines in groups: the newest waits its turn.
        pacer.add(1, time: 490.00, now: 1_000)
        pacer.add(2, time: 490.03, now: 1_000)
        XCTAssertEqual(pacer.take(now: 1_000), [1])
        // The other tuner: the count starts at zero.
        pacer.add(3, time: 0.03, now: 1_000.5)
        pacer.add(4, time: 0.06, now: 1_000.5)
        XCTAssertEqual(pacer.take(now: 1_000.5), [2, 3], "the old line goes at once")
        XCTAssertEqual(pacer.take(now: 1_000.53), [4])
        // And back again.
        pacer.add(5, time: 0.09, now: 1_000.56)
        pacer.add(6, time: 0.12, now: 1_000.56)
        pacer.add(7, time: 0.03, now: 1_001)
        XCTAssertEqual(pacer.take(now: 1_001), [5, 6, 7])
        XCTAssertNil(pacer.nextDue)
    }
}
