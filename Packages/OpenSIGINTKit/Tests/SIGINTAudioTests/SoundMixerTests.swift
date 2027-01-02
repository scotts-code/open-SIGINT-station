// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
@testable import SIGINTAudio

final class SoundMixerTests: XCTestCase {
    private func tone(_ frequency: Double, _ range: Range<Int>, amplitude: Double = 0.25, rate: Double = 48_000) -> [Float] {
        range.map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    private func render(_ mixer: SoundMixer, _ frames: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: .nan, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in mixer.render(left: l.baseAddress!, right: r.baseAddress!, frames: frames) }
        }
        return (left, right)
    }

    private func largestStep(_ sound: [Float]) -> Float { zip(sound, sound.dropFirst()).map { abs($1 - $0) }.max() ?? 0 }

    /// Fills and plays `seconds` of sound in steps of 10 ms.
    private func play(_ mixer: SoundMixer, _ inputs: [(SoundMixer.Input, Double)], seconds: Double, amplitude: Double = 0.25,
                      from first: Int = 0) -> (left: [Float], right: [Float]) {
        var left: [Float] = [], right: [Float] = []
        for block in first ..< first + Int(seconds * 100) {
            for (input, frequency) in inputs { input.write(tone(frequency, block * 480 ..< (block + 1) * 480, amplitude: amplitude)) }
            let out = render(mixer, 480)
            left += out.left
            right += out.right
        }
        return (left, right)
    }

    func testASoundStartsOnceEnoughWaitsAndKeepsItsLevelAndPitch() {
        let mixer = SoundMixer(), input = SoundMixer.Input()
        mixer.add(input)
        input.write(tone(1_000, 0 ..< 4_000))
        XCTAssertEqual(render(mixer, 480).left, [Float](repeating: 0, count: 480), "silent until the start level waits")
        input.removeAll()
        let out = play(mixer, [(input, 1_000)], seconds: 2).left
        XCTAssertEqual(input.breaks, 0)
        let steady = out.suffix(48_000)
        let level = (steady.reduce(0) { $0 + $1 * $1 } / Float(steady.count)).squareRoot()
        XCTAssertEqual(level, 0.25 / Float(2).squareRoot(), accuracy: 0.001)
        let crossings = zip(steady, steady.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(crossings), 1_000, accuracy: 2)
        XCTAssertLessThan(largestStep(out), 0.034, "no step is larger than the tone's own")
    }

    func testEachSideHasItsOwnGainAndInputsAddUp() {
        let mixer = SoundMixer(), a = SoundMixer.Input(), b = SoundMixer.Input()
        a.gain = StereoGain(left: 1, right: 0)
        b.gain = StereoGain(left: 0.5, right: 0.5)
        mixer.add(a)
        mixer.add(b)
        mixer.add(b)
        a.write([Float](repeating: 0.4, count: 9_600))
        b.write([Float](repeating: 0.2, count: 9_600))
        let out = render(mixer, 2_400)
        XCTAssertEqual(out.left.last ?? 0, 0.5, accuracy: 1e-4)
        XCTAssertEqual(out.right.last ?? 0, 0.1, accuracy: 1e-4)
    }

    func testAGainChangeTakesTenMilliseconds() {
        let mixer = SoundMixer(), input = SoundMixer.Input()
        mixer.add(input)
        input.write([Float](repeating: 0.5, count: 9_600))
        _ = render(mixer, 1_200)
        input.gain = .silent
        let out = render(mixer, 1_200).left
        XCTAssertEqual(out.last, 0)
        XCTAssertLessThan(largestStep(out), 0.5 / 480 * 1.01)
        XCTAssertGreaterThan(out[240], 0.1, "it is still on its way down after 5 ms")
        XCTAssertEqual(input.gain, .silent)
        XCTAssertGreaterThan(input.level, 0, "a muted input keeps its place")
    }

    func testRunningDryFadesAndCountsOnce() {
        let mixer = SoundMixer(), input = SoundMixer.Input()
        mixer.add(input)
        input.write([Float](repeating: 0.5, count: 4_800))
        let out = render(mixer, 9_600).left
        XCTAssertEqual(out.max() ?? 0, 0.5, accuracy: 1e-3)
        XCTAssertLessThan(largestStep(out), 0.01)
        XCTAssertEqual(out.last, 0)
        _ = render(mixer, 9_600)
        XCTAssertEqual(input.breaks, 1)
        // Plays again once refilled, and dropping what waits fades too.
        input.write([Float](repeating: 0.5, count: 9_600))
        var again = render(mixer, 1_200).left
        XCTAssertEqual(again.last ?? 0, 0.5, accuracy: 1e-3)
        input.removeAll()
        again += render(mixer, 1_200).left
        XCTAssertLessThan(largestStep(again), 0.01)
        XCTAssertEqual(again.last, 0)
        XCTAssertEqual(input.breaks, 1, "stopping is not a break")
    }

    func testTooMuchWaitingSkipsAheadWithoutAClick() {
        let mixer = SoundMixer(), input = SoundMixer.Input()
        mixer.add(input)
        input.write([Float](repeating: 0.5, count: 30_000))
        XCTAssertEqual(input.level, 4_800)
        XCTAssertEqual(input.breaks, 0, "nothing played yet")
        var out = render(mixer, 1_200).left
        input.write([Float](repeating: 0.5, count: 30_000))
        XCTAssertEqual(input.level, 4_800)
        XCTAssertEqual(input.breaks, 1)
        out += render(mixer, 1_200).left
        XCTAssertLessThan(largestStep(out), 0.01)
        // More at once than there is room for.
        input.write([Float](repeating: 0.5, count: 200_000))
        XCTAssertEqual(input.level, 4_800)
    }

    func testARemovedInputFadesAndIsLetGo() {
        let mixer = SoundMixer()
        weak var held: SoundMixer.Input?
        do {
            let input = SoundMixer.Input()
            held = input
            mixer.add(input)
            input.write([Float](repeating: 0.5, count: 20_000))
            var out = render(mixer, 1_200).left
            mixer.remove(input)
            out += render(mixer, 1_200).left
            XCTAssertEqual(out.last, 0)
            XCTAssertLessThan(largestStep(out), 0.01)
            XCTAssertTrue(input.hasLeft)
            // Added again, it plays again.
            mixer.add(input)
            XCTAssertEqual(render(mixer, 1_200).left.last ?? 0, 0.5, accuracy: 1e-3)
            mixer.remove(input)
            _ = render(mixer, 1_200)
        }
        mixer.add(SoundMixer.Input())
        XCTAssertNil(held)
    }

    func testTheSumNeverClipsAndQuietSoundIsUntouched() {
        let mixer = SoundMixer()
        let inputs = [400.0, 1_234, 3_100, 7_777].map { (SoundMixer.Input(), $0) }
        for (input, _) in inputs { mixer.add(input) }
        let loud = play(mixer, inputs, seconds: 1.5, amplitude: 0.9).left
        XCTAssertLessThanOrEqual(loud.map(abs).max() ?? 2, 1)
        XCTAssertGreaterThan(loud.suffix(24_000).map(abs).max() ?? 0, 0.9, "it is held just under full level")
        // Held down by its gain, not cut off: no peak has a flat top.
        XCTAssertFalse(loud.indices.dropLast(2).contains { abs(loud[$0]) >= 1 && loud[$0] == loud[$0 + 1] && loud[$0] == loud[$0 + 2] })

        // At full level or below, a lone input comes through as it was sent,
        // apart from the limiter's delay.
        let plain = SoundMixer(), input = SoundMixer.Input()
        plain.add(input)
        let sent = tone(1_000, 0 ..< 24_000, amplitude: 1)
        var heard: [Float] = []
        input.write(Array(sent[..<4_800]))
        for block in 10 ..< 50 {
            heard += render(plain, 480).left
            input.write(Array(sent[block * 480 ..< (block + 1) * 480]))
        }
        let worst = (1_000 ..< 19_000).map { abs(heard[$0 + 63] - sent[$0]) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-5)
    }

    func testBadSamplesAreSilence() {
        let mixer = SoundMixer(), input = SoundMixer.Input()
        mixer.add(input)
        var sound = [Float](repeating: 0.1, count: 9_600)
        sound[2_000] = .nan
        sound[2_100] = .infinity
        input.write(sound)
        let out = render(mixer, 4_800).left
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertEqual(out.last ?? 0, 0.1, accuracy: 1e-4)
    }

    /// Two receivers whose clocks are 50 ppm apart, and a sound card that
    /// agrees with neither, for an hour: no queue runs dry or overflows.
    func testAnHourWithClocksApart() {
        for ppm in [25.0, -25, 200] {
            var pace = QueuePace(), waiting = 4_800.0, lowest = waiting, highest = waiting, owed = 0.0, late = 0.0
            let frames = 512.0, seconds = frames / 48_000
            let steps = Int(3_600 / seconds)
            for n in 0 ..< steps {
                // Sound comes in pieces of 40 ms.
                owed += frames * (1 + ppm * 1e-6)
                if owed >= 1_920 {
                    waiting += 1_920
                    owed -= 1_920
                }
                let rate = pace.rate(waiting: Int(waiting), target: 4_800, sampleRate: 48_000, seconds: seconds)
                XCTAssertLessThanOrEqual(abs(rate - 1), QueuePace.limit)
                waiting -= frames * rate
                if n >= steps / 2 { late += rate }
                if n > 60 { (lowest, highest) = (min(lowest, waiting), max(highest, waiting)) }
            }
            XCTAssertGreaterThan(lowest, 1_500, "\(ppm) ppm")
            XCTAssertLessThan(highest, 9_000, "\(ppm) ppm")
            XCTAssertEqual((late / Double(steps - steps / 2) - 1) * 1e6, ppm, accuracy: 3, "the rate matches the clock")
        }
    }

    /// The same with real sound for 20 s and clocks far apart, so that the
    /// queue is read between samples throughout.
    func testTwoClocksPlayTogetherWithoutABreak() {
        let mixer = SoundMixer(), fast = SoundMixer.Input(), slow = SoundMixer.Input()
        fast.gain = StereoGain(left: 1, right: 0)
        slow.gain = StereoGain(left: 0, right: 1)
        mixer.add(fast)
        mixer.add(slow)
        var sent = (0, 0), left: [Float] = [], right: [Float] = []
        for block in 1 ... 2_000 {
            let due = (Int(480 * Double(block) * 1.0004), Int(480 * Double(block) * 0.9996))
            fast.write(tone(1_000, sent.0 ..< due.0))
            slow.write(tone(1_000, sent.1 ..< due.1))
            sent = due
            let out = render(mixer, 480)
            left += out.left
            right += out.right
        }
        XCTAssertEqual(fast.breaks + slow.breaks, 0)
        for side in [left, right] {
            XCTAssertLessThan(largestStep(side), 0.034)
            XCTAssertEqual(side.suffix(480).max() ?? 0, 0.25, accuracy: 0.002)
        }
    }

    // MARK: The sink

    func testTheFileGetsTheSoundBeforeVolumeAndMute() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = AudioSink(), heard = Heard()
        sink.input.gain = .silent
        sink.onSound = { heard.add($0.count) }
        try sink.startFile(url: url, sampleRate: 48_000)
        for _ in 0 ..< 100 { sink.receive([Float](repeating: 0.5, count: 480), toSpeakers: true, levelDB: -20, squelchOpen: true) }
        XCTAssertEqual(sink.status().recordedSeconds, 1, accuracy: 1e-9)
        try sink.stopFile()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 96_000)
        XCTAssertEqual(Int16(bitPattern: UInt16(data[44]) | UInt16(data[45]) << 8), 16_383)
        XCTAssertEqual(data[40 ..< 44].reversed().reduce(0) { ($0 << 8) | Int($1) }, 96_000, "the header is complete")
        XCTAssertEqual(heard.count, 48_000)
        XCTAssertEqual(sink.status().recordedSeconds, 0)
        XCTAssertNil(sink.status().problem)
    }

    func testADriveThatDoesNotKeepUpEndsTheFileWithWhatItHas() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try SoundFile(url: url, sampleRate: 48_000, maximumWait: 0.1)
        file.append([Float](repeating: 0.5, count: 4_000))
        // More than may ever wait.
        file.append([Float](repeating: 0.5, count: 5_000))
        XCTAssertNotNil(file.problem)
        file.append([Float](repeating: 0.5, count: 100))
        XCTAssertEqual(file.duration, 4_000.0 / 48_000)
        try file.finish()
        XCTAssertEqual(try Data(contentsOf: url).count, 44 + 8_000)
        XCTAssertThrowsError(try AudioSink().startFile(url: URL(fileURLWithPath: "/dev/null/no.wav"), sampleRate: 48_000))
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0
        var count: Int { lock.withLock { total } }
        func add(_ n: Int) { lock.withLock { total += n } }
    }
}
