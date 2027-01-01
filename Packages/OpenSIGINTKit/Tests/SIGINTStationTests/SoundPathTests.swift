// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
@testable import SIGINTStation
import XCTest

final class RingFollowerTests: XCTestCase {
    /// I tells the sample's index (mod 1000).
    private static func block(_ start: Int, count: Int = 1_000, frequency: Double = 10e6, tuner: Int = 0, rate: Double = 1e6,
                              tags: [StreamTag] = []) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count { samples[2 * n] = value(start + n) }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: frequency, startIndex: start, channel: tuner, tags: tags)
    }

    private static func value(_ index: Int) -> Float { Float(index % 1_000) / 1_024 }

    private func drain(_ follower: RingFollower, limit: Int = 32_768, file: StaticString = #filePath, line: UInt = #line) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        while let block = follower.next(limit: limit) {
            for n in [0, block.count / 2, block.count - 1] {
                XCTAssertEqual(block.samples[2 * n], Self.value(block.startIndex + n), "sample \(block.startIndex + n)", file: file, line: line)
            }
            ranges.append(block.startIndex ..< block.startIndex + block.count)
        }
        return ranges
    }

    func testStartsAtTheNewestAndReadsOnInOrder() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        engine.ingest(Self.block(0))
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        XCTAssertNil(follower.next())
        for i in 1 ..< 4 { engine.ingest(Self.block(i * 1_000)) }
        engine.ingest(Self.block(0, tuner: 1))
        XCTAssertEqual(drain(follower, limit: 2_000), [1_000 ..< 3_000, 3_000 ..< 4_000])
        // The ring wraps round many times.
        for i in 4 ..< 40 {
            engine.ingest(Self.block(i * 1_000))
            XCTAssertEqual(drain(follower), [i * 1_000 ..< (i + 1) * 1_000])
        }
        XCTAssertEqual(follower.skipped, 0)
    }

    func testAFollowerMadeBeforeTheStreamGetsItsFirstSamples() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        XCTAssertNil(follower.next())
        engine.ingest(Self.block(5_000))
        XCTAssertEqual(drain(follower), [5_000 ..< 6_000])
    }

    func testBlocksSplitAtRetunesGapsAndLoops() {
        let engine = SourceEngine(rollingSeconds: 0.1)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000, frequency: 11e6))
        // 3,000 samples lost by the receiver, tagged by the driver too.
        engine.ingest(Self.block(5_000, frequency: 11e6, tags: [StreamTag(sampleIndex: 5_000, .samplesDropped(3_000))]))
        engine.ingest(Self.block(6_000, frequency: 11e6, tags: [StreamTag(sampleIndex: 6_000, .streamStart)]))
        var centers: [Double?] = [], starts: [Int] = [], seams: [Bool] = []
        while let block = follower.next() {
            centers.append(block.centerFrequency)
            starts.append(block.startIndex)
            seams.append(block.startsStream)
            XCTAssertEqual(block.count, 1_000)
        }
        XCTAssertEqual(starts, [0, 1_000, 5_000, 6_000])
        XCTAssertEqual(centers, [10e6, 11e6, 11e6, 11e6])
        XCTAssertEqual(seams, [false, false, false, true])
        XCTAssertEqual(follower.skipped, 0, "what the receiver lost is not the follower's doing")
    }

    func testANewBufferLengthLosesNothingAndANewRateStartsAgain() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000))
        XCTAssertNotNil(follower.next(limit: 500))
        engine.setRollingDuration(0.02)
        engine.ingest(Self.block(2_000))
        XCTAssertEqual(drain(follower), [500 ..< 3_000])
        // Numbered past the old place, so only the run tells them apart.
        engine.ingest(Self.block(9_000, rate: 2e6))
        XCTAssertEqual(drain(follower), [9_000 ..< 10_000])
        XCTAssertEqual(follower.skipped, 0)
    }

    func testARestartIsNoticedEvenPastTheOldPlace() {
        let engine = SourceEngine(rollingSeconds: 0.1)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        engine.ingest(Self.block(0))
        XCTAssertEqual(drain(follower), [0 ..< 1_000])
        for i in 0 ..< 5 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(drain(follower), [0 ..< 5_000], "the new stream from its first sample")
        engine.reset()
        XCTAssertNil(follower.next())
        engine.ingest(Self.block(7_000))
        XCTAssertEqual(drain(follower), [7_000 ..< 8_000])
        XCTAssertEqual(follower.skipped, 0)
    }

    func testFallingTooFarBehindSkipsOnceAndCounts() {
        let engine = SourceEngine(rollingSeconds: 0.1)
        engine.ingest(Self.block(0))
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 0.01, resumeLag: 0.002)
        for i in 1 ... 10 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(drain(follower), [1_000 ..< 11_000], "10 ms behind is allowed")
        for i in 11 ... 31 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(drain(follower), [30_000 ..< 32_000])
        XCTAssertEqual(follower.skipped, 19_000)
        // Overwritten before it was read.
        let slow = RingFollower(engine: engine, tuner: 0, maximumLag: 10)
        for i in 32 ..< 182 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(slow.next(limit: 100)?.startIndex, 82_000)
        XCTAssertEqual(slow.skipped, 50_000)
    }

    func testLostSamplesCanBeReadAsSilence() {
        let engine = SourceEngine(rollingSeconds: 0.1)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1, gaps: .silence)
        engine.ingest(Self.block(0))
        XCTAssertEqual(follower.next()?.count, 1_000)
        XCTAssertFalse(follower.continues, "the first block follows nothing")
        // 500 samples lost, then the next block.
        engine.ingest(Self.block(1_500))
        let block = follower.next()
        XCTAssertEqual(block?.startIndex, 1_000)
        XCTAssertEqual(block?.count, 1_500)
        XCTAssertEqual(block?.samples[2 * 499], 0)
        XCTAssertEqual(block?.samples[2 * 501], Self.value(1_501))
        XCTAssertTrue(follower.continues)
    }

    func testStartsAWhileBackButNotBeforeWhatIsHeld() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        for i in 0 ..< 20 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(drain(RingFollower(engine: engine, tuner: 0, maximumLag: 1, startLag: 0.002)), [18_000 ..< 20_000])
        let all = RingFollower(engine: engine, tuner: 0, maximumLag: 1, startLag: 5)
        XCTAssertEqual(all.next()?.startIndex, engine.ring(channel: 0)?.indexRange.lowerBound)
        XCTAssertEqual(all.skipped, 0)
    }

    func testStartsAtASampleHeldOrToCome() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        XCTAssertNil(engine.tuning(channel: 0))
        for i in 0 ..< 20 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(engine.tuning(channel: 0), SourceEngine.Tuning(range: 10_000 ..< 20_000, centerFrequency: 10e6, sampleRate: 1e6))
        let held = RingFollower(engine: engine, tuner: 0, maximumLag: .infinity, from: 15_500)
        XCTAssertEqual(held.nextIndex, 15_500)
        XCTAssertEqual(drain(held), [15_500 ..< 20_000])
        XCTAssertEqual(held.nextIndex, 20_000)
        let later = RingFollower(engine: engine, tuner: 0, maximumLag: .infinity, from: 20_700)
        XCTAssertNil(later.next())
        engine.ingest(Self.block(20_000))
        XCTAssertEqual(drain(later), [20_700 ..< 21_000])
        let gone = RingFollower(engine: engine, tuner: 0, maximumLag: .infinity, from: 3_000)
        XCTAssertEqual(drain(gone), [11_000 ..< 21_000])
        XCTAssertEqual(gone.skipped, 8_000)
    }

    /// More than is copied under one lock comes joined, up to a retune.
    func testReadsALongStretchAtOnce() {
        let engine = SourceEngine(rollingSeconds: 0.2)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        for i in 0 ..< 100 { engine.ingest(Self.block(i * 1_000)) }
        for i in 100 ..< 110 { engine.ingest(Self.block(i * 1_000, frequency: 11e6)) }
        XCTAssertEqual(drain(follower, limit: 80_000), [0 ..< 80_000, 80_000 ..< 100_000, 100_000 ..< 110_000])
    }

    func testPiecesAreWholeAndMissNothing() {
        let engine = SourceEngine(rollingSeconds: 0.2)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 1)
        func pieces() -> [Int] {
            var starts: [Int] = []
            while let piece = follower.piece(of: 2_500) {
                XCTAssertEqual(piece.count, 2_500)
                XCTAssertEqual(piece.samples[2 * 2_499], Self.value(piece.startIndex + 2_499))
                starts.append(piece.startIndex)
            }
            return starts
        }
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000))
        XCTAssertEqual(pieces(), [], "its end has not arrived")
        for i in 2 ..< 7 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(pieces(), [0, 2_500])
        // A gap, then a retune: what was begun is dropped, on either side.
        for i in 9 ..< 12 { engine.ingest(Self.block(i * 1_000)) }
        for i in 12 ..< 15 { engine.ingest(Self.block(i * 1_000, frequency: 11e6)) }
        XCTAssertEqual(pieces(), [9_000, 12_000])
    }

    func testSaysWhenABlockCarriesOn() {
        let engine = SourceEngine(rollingSeconds: 0.1)
        let follower = RingFollower(engine: engine, tuner: 0, maximumLag: 0.01, resumeLag: 0.002)
        var seen: [Bool] = []
        func read() { while follower.next(limit: 1_000) != nil { seen.append(follower.continues) } }
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000))
        read()
        XCTAssertEqual(seen, [false, true])
        seen = []
        engine.ingest(Self.block(2_000, frequency: 11e6))
        engine.ingest(Self.block(3_000, frequency: 11e6))
        read()
        XCTAssertEqual(seen, [false, true], "a retune")
        seen = []
        engine.ingest(Self.block(4_500, frequency: 11e6))
        read()
        XCTAssertEqual(seen, [false], "a gap passed over")
        seen = []
        engine.ingest(Self.block(5_500, frequency: 11e6, tags: [StreamTag(sampleIndex: 5_500, .streamStart)]))
        read()
        XCTAssertEqual(seen, [false], "a recording that loops")
        seen = []
        for i in 0 ..< 20 { engine.ingest(Self.block(6_500 + i * 1_000, frequency: 11e6)) }
        read()
        XCTAssertEqual(seen, [false, true], "skipped ahead")
        seen = []
        engine.ingest(Self.block(0, frequency: 11e6))
        read()
        XCTAssertEqual(seen, [false], "started over")
    }
}

final class SoundPathTests: XCTestCase {
    /// Keeps the sound as it goes by.
    private final class Tap: ListenSoundSource, @unchecked Sendable {
        private let lock = NSLock()
        private var held: [Float] = []
        var audio: [Float] { lock.withLock { held } }
        func replace(_ analog: [Float]) -> [Float] {
            lock.withLock { held += analog }
            return analog
        }
    }

    private static let rate = 2e6

    /// An AM station 300 kHz above the center, with a 1 kHz tone, in noise.
    private static func station(blocks: Int, count: Int = 5_000) -> [IQBlock] {
        var random = UInt64(7)
        return (0 ..< blocks).map { b in
            var samples = [Float](repeating: 0, count: 2 * count)
            for n in 0 ..< count {
                let t = Double(b * count + n) / rate
                let level = 0.2 * (1 + 0.5 * cos(2 * .pi * 1_000 * t))
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                samples[2 * n] = Float(level * cos(2 * .pi * 300e3 * t)) + Float(random >> 40) / 16_777_216 * 0.01
                samples[2 * n + 1] = Float(level * sin(2 * .pi * 300e3 * t))
            }
            return IQBlock(samples: samples, sampleRate: rate, centerFrequency: 10e6, startIndex: b * count)
        }
    }

    private func waitUntil(_ seconds: Double = 20, _ done: () -> Bool) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done(), Date() < end { Thread.sleep(forTimeInterval: 0.005) }
    }

    /// The sound is what the demodulator makes of every sample, whatever
    /// pieces the samples arrive in and however unevenly.
    func testTheSoundIsWholeWhenBlocksComeInBursts() {
        let blocks = Self.station(blocks: 200)
        let demod = DemodSettings(mode: .am, vfoFrequency: 10.3e6)
        let direct = Listener(policy: .usDefault)
        let expected = blocks.flatMap { direct.process($0, settings: SoundSettings(tuner: 0, demod: demod, toSpeakers: false))?.audio ?? [] }

        let engine = SourceEngine(rollingSeconds: 1, storage: .float32), tap = Tap()
        let path = SoundPath(engine: engine, sink: AudioSink(), sources: [tap])
        path.update(SoundSettings(tuner: 0, demod: demod, toSpeakers: false))
        for (i, block) in blocks.enumerated() {
            engine.ingest(block)
            if i % 40 == 39 { Thread.sleep(forTimeInterval: 0.05) }
        }
        waitUntil { tap.audio.count >= expected.count }
        let heard = tap.audio
        XCTAssertEqual(heard.count, expected.count)
        XCTAssertEqual(Double(heard.count), 0.5 * 48_000, accuracy: 100)
        let worst = zip(heard, expected).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-4)
        XCTAssertGreaterThan(heard.suffix(4_800).map(abs).max() ?? 0, 0.05, "the tone is there")
        XCTAssertEqual(path.skippedSamples, 0)
    }

    /// Loudness of what is left when `clean` is taken away.
    private func difference(_ audio: [Float], _ clean: [Float]) -> Double {
        let sum = zip(audio, clean).dropFirst(4_800).reduce(0.0) { (sum: Double, pair: (Float, Float)) -> Double in
            sum + Double(pair.0 - pair.1) * Double(pair.0 - pair.1)
        }
        return (sum / Double(max(audio.count - 4_800, 1))).squareRoot()
    }

    func testTheBlankerTakesClicksOutOfTheSound() {
        // A weak station, and clicks of 4 microseconds 46 dB above it, 200
        // times a second.
        let clean = Self.station(blocks: 200).map { (block: IQBlock) -> IQBlock in
            var out = block
            for i in out.samples.indices { out.samples[i] *= 0.1 }
            return out
        }
        let clicking = clean.map { (block: IQBlock) -> IQBlock in
            var out = block
            for n in 0 ..< block.count where (block.startIndex + n) % 10_000 < 8 { out.samples[2 * n] += 4 }
            return out
        }
        func listen(_ blocks: [IQBlock], blankerDB: Double?) -> (audio: [Float], share: Double?) {
            let listener = Listener(policy: .usDefault)
            let settings = SoundSettings(tuner: 0, demod: DemodSettings(mode: .am, vfoFrequency: 10.3e6), toSpeakers: false, blankerDB: blankerDB)
            return (blocks.flatMap { listener.process($0, settings: settings)?.audio ?? [] }, listener.blankedShare)
        }
        let wanted = listen(clean, blankerDB: nil), off = listen(clicking, blankerDB: nil), on = listen(clicking, blankerDB: 12)
        XCTAssertNil(off.share)
        XCTAssertGreaterThan(on.share ?? 0, 0.001)
        XCTAssertLessThan(on.share ?? 1, 0.05)
        XCTAssertLessThan(difference(on.audio, wanted.audio), 0.5 * difference(off.audio, wanted.audio))
        // Nothing to blank: the same sound, 10 microseconds later.
        XCTAssertLessThan(difference(listen(clean, blankerDB: 12).audio, wanted.audio), 0.02)
    }

    func testTheNotchTakesAWhistleOutAndSaysWhich() {
        let blocks = Self.station(blocks: 800)
        let listener = Listener(policy: .usDefault)
        var settings = SoundSettings(tuner: 0, demod: DemodSettings(mode: .am, vfoFrequency: 10.3e6), toSpeakers: false, automaticNotch: true)
        let audio = blocks.flatMap { listener.process($0, settings: settings)?.audio ?? [] }
        XCTAssertGreaterThan(audio[4_800 ..< 9_600].map(abs).max() ?? 0, 0.05)
        XCTAssertLessThan(audio.suffix(9_600).map(abs).max() ?? 1, 0.02)
        XCTAssertTrue(listener.notches.contains { abs($0 - 1_000) < 2 }, "\(listener.notches)")
        // It starts again on another station, and stays out of CW.
        settings.demod.vfoFrequency += 5_000
        _ = listener.process(blocks[0], settings: settings)
        XCTAssertEqual(listener.notches, [])
        settings.demod.mode = .cw
        _ = listener.process(blocks[1], settings: settings)
        XCTAssertEqual(listener.notches, [])
    }

    /// A line beside a station is gone from the sound; the station stays.
    func testAPlacedNotchTakesALineOutBeforeTheDemodulator() {
        let clean = Self.station(blocks: 200)
        let whistling = clean.map { (block: IQBlock) -> IQBlock in
            var out = block
            for n in 0 ..< block.count {
                let t = Double(block.startIndex + n) / Self.rate
                out.samples[2 * n] += Float(0.1 * cos(2 * .pi * 302_300 * t))
                out.samples[2 * n + 1] += Float(0.1 * sin(2 * .pi * 302_300 * t))
            }
            return out
        }
        func listen(_ blocks: [IQBlock], _ notches: [NotchBand]) -> [Float] {
            let listener = Listener(policy: .usDefault)
            let settings = SoundSettings(tuner: 0, demod: DemodSettings(mode: .am, vfoFrequency: 10.3e6), toSpeakers: false, notches: notches)
            return blocks.flatMap { listener.process($0, settings: settings)?.audio ?? [] }
        }
        let wanted = listen(clean, []), off = listen(whistling, [])
        let on = listen(whistling, [NotchBand(frequency: 10.3023e6, width: 120)])
        XCTAssertGreaterThan(difference(off, wanted), 0.05)
        XCTAssertLessThan(difference(on, wanted), 0.1 * difference(off, wanted))
    }

    /// Tone squelch on a real FM signal, through the demodulator.
    func testToneSquelchOpensOnlyOnItsTone() {
        let rate = 200e3, count = 20_000
        let blocks = (0 ..< 12).map { b in
            var samples = [Float](repeating: 0, count: 2 * count)
            for n in 0 ..< count {
                let t = Double(b * count + n) / rate
                // 600 Hz deviation by a 100 Hz tone, 2 kHz by a 1 kHz one.
                let phase = 2 * Double.pi * 20e3 * t + 6 * sin(2 * .pi * 100 * t) + 2 * sin(2 * .pi * 1_000 * t)
                samples[2 * n] = Float(0.2 * cos(phase))
                samples[2 * n + 1] = Float(0.2 * sin(phase))
            }
            return IQBlock(samples: samples, sampleRate: rate, centerFrequency: 145e6, startIndex: b * count)
        }
        func hear(_ tone: Double?) -> (sound: Listener.Sound?, read: Double?) {
            let listener = Listener(policy: .usDefault)
            let demod = DemodSettings(mode: .nfm, vfoFrequency: 145.02e6, toneSquelchHz: tone)
            var last: Listener.Sound?, read: Double?
            for block in blocks {
                guard var sound = listener.process(block, settings: SoundSettings(tuner: 0, demod: demod, toSpeakers: false)) else { continue }
                read = listener.readTone(sound.audio, settings: demod)
                listener.applyToneSquelch(&sound, settings: demod)
                last = sound
            }
            return (last, read)
        }
        for tone in [nil, 100.0] {
            XCTAssertEqual(hear(tone).sound?.squelchOpen, true)
            XCTAssertGreaterThan(hear(tone).sound?.audio.map(abs).max() ?? 0, 0.01)
        }
        let other = hear(123)
        XCTAssertEqual(other.sound?.squelchOpen, false)
        XCTAssertEqual(other.sound?.audio.contains { $0 != 0 }, false)
    }

    func testTurningItOffStopsTheSoundAndTheThreadLetsGo() {
        let blocks = Self.station(blocks: 20)
        let sink = AudioSink()
        weak var held: Tap?
        do {
            let engine = SourceEngine(rollingSeconds: 1), tap = Tap()
            held = tap
            let path = SoundPath(engine: engine, sink: sink, sources: [tap])
            let settings = SoundSettings(tuner: 0, demod: DemodSettings(mode: .am, vfoFrequency: 10.3e6), toSpeakers: true)
            path.update(settings)
            for block in blocks { engine.ingest(block) }
            waitUntil { sink.totals().received > 2_000 }
            XCTAssertGreaterThan(sink.input.level, 0)
            path.update(nil)
            Thread.sleep(forTimeInterval: 0.05)
            let before = sink.totals().received
            for block in Self.station(blocks: 40).suffix(20) { engine.ingest(block) }
            Thread.sleep(forTimeInterval: 0.05)
            XCTAssertEqual(sink.totals().received, before)
            // On again, without what was missed.
            path.update(settings)
            waitUntil { sink.input.level == 0 }
            XCTAssertEqual(sink.input.level, 0)
            // `path` goes with its thread still running.
        }
        waitUntil(5) { held == nil }
        XCTAssertNil(held)
    }

    func testMutedKeepsTheLevelAndMakesSilence() {
        let sink = AudioSink(), engine = SourceEngine(rollingSeconds: 1)
        let path = SoundPath(engine: engine, sink: sink)
        path.update(SoundSettings(tuner: 0, demod: DemodSettings(mode: .am, vfoFrequency: 10.3e6), toSpeakers: false, muted: true))
        for block in Self.station(blocks: 20) { engine.ingest(block) }
        waitUntil { sink.totals().received > 2_000 }
        XCTAssertGreaterThan(sink.totals().received, 2_000)
        XCTAssertEqual(sink.totals().audible, 0)
        XCTAssertGreaterThan(sink.status().levelDB, -60)
    }

    func testItHearsItsOwnTunerAndKeepsPrivateBandsSilent() {
        let sink = AudioSink(), engine = SourceEngine(rollingSeconds: 1)
        let path = SoundPath(engine: engine, sink: sink)
        let demod = DemodSettings(mode: .am, vfoFrequency: 10.3e6)
        path.update(SoundSettings(tuner: 1, demod: demod, toSpeakers: false))
        let blocks = Self.station(blocks: 60)
        for block in blocks.prefix(20) { engine.ingest(block) }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(sink.totals().received, 0, "tuner 0 is not its tuner")
        for var block in blocks.prefix(20) {
            block.channel = 1
            engine.ingest(block)
        }
        waitUntil { sink.totals().audible > 2_000 }
        XCTAssertGreaterThan(sink.totals().audible, 2_000)
        // Blocked while it plays.
        var policy = PrivacyPolicy.usDefault
        policy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 10.2e6, upperHz: 10.4e6, reason: "test"))
        waitUntil { sink.totals().received >= 2_350 }
        path.update(SoundSettings(tuner: 1, demod: demod, toSpeakers: false, policy: policy))
        let audible = sink.totals().audible, received = sink.totals().received
        for var block in blocks.suffix(40) {
            block.channel = 1
            engine.ingest(block)
        }
        waitUntil { sink.totals().received >= received + 4_000 }
        XCTAssertGreaterThanOrEqual(sink.totals().received, received + 4_000)
        XCTAssertLessThanOrEqual(sink.totals().audible - audible, 200)
        XCTAssertLessThanOrEqual(sink.status().levelDB, -200)
    }
}

/// The S meter's two levels agree on plain noise, whatever the filter.
final class MeterLevelTests: XCTestCase {
    func testLevelAndNoiseAgreeOnNoiseAlone() throws {
        var state: UInt64 = 1
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 11) + 0.5) / Double(1 << 53)
        }
        var samples = [Float]()
        for _ in 0 ..< 1_000_000 {
            let r = 0.01 * (-2 * log(uniform())).squareRoot(), a = 2 * Double.pi * uniform()
            samples.append(Float(r * cos(a)))
            samples.append(Float(r * sin(a)))
        }
        for mode in DemodMode.allCases {
            let listener = Listener(policy: .usDefault)
            var levels: [Double] = [], noise: Double?
            let settings = SoundSettings(tuner: 0, demod: DemodSettings(mode: mode, vfoFrequency: 10.1e6), toSpeakers: false)
            for start in stride(from: 0, to: 1_000_000, by: 20_000) {
                let block = IQBlock(samples: Array(samples[2 * start ..< 2 * (start + 20_000)]), sampleRate: 1e6, centerFrequency: 10e6, startIndex: start)
                guard let sound = listener.process(block, settings: settings) else { continue }
                levels.append(pow(10, sound.levelDB / 10))
                noise = sound.noiseDB
            }
            let late = levels.suffix(25)
            XCTAssertEqual(10 * log10(late.reduce(0, +) / Double(late.count)), try XCTUnwrap(noise), accuracy: 2, mode.name)
        }
    }
}
