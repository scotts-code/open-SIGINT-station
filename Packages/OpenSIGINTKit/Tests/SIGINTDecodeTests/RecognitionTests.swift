// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Synthetic HF signals in white noise, as they come out of a receiver: a
/// sample stream around `center`, noise of 1 in 2500 Hz.
enum HFTestSignal {
    typealias M = HFModemTestSignal
    static let center = 13.9285e6
    static let rate = 8_000.0

    static func fsk(_ tones: [Int], spacing: Double, lowest: Double, baud: Double) -> [Float] {
        M.fsk(tones, spacing: spacing, lowest: lowest, baud: baud, rate: rate)
    }

    static func ale(words: Int, offset: Double = 0, repeats: Bool = true, rng: inout LCG) -> [Float] {
        var generator = SplitMix(&rng)
        return M.ale(words: words, rate: rate, offset: offset, repeats: repeats, rng: &generator)
    }

    static func psk(_ symbols: [UInt8], offset: Double = 0, baud: Double = 2_400) -> [Float] {
        M.psk(symbols, rate: rate, offset: offset, baud: baud)
    }

    static func serialTone(_ speed: M.Speed, segments: Int = 3, seconds: Double, rng: inout LCG) -> [UInt8] {
        var generator = SplitMix(&rng)
        return M.serialTone(speed, segments: segments, seconds: seconds, rng: &generator)
    }

    /// `make` gives one unit-amplitude complex sample at time t.
    static func capture(seconds: Double, snr: Double, seed: UInt64 = 1, rate: Double = rate, signal: (inout LCG) -> [Float]) -> IQBlock {
        var rng = LCG(seed: seed)
        let wave = signal(&rng)
        let n = Int(seconds * rate), first = max(0, (n - wave.count / 2) / 2)
        let sigma = (rate / 2_500 / 2).squareRoot(), amplitude = pow(10, snr / 20)
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< 2 * n { iq[i] = Float(sigma * rng.gaussian()) }
        for i in 0 ..< min(wave.count, 2 * (n - first)) { iq[2 * first + i] += Float(amplitude) * wave[i] }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
    }

    /// Two paths of equal mean strength, `delay` seconds apart, each fading
    /// at its own slow rate (the ITU "poor" HF channel is 2 ms and 1 Hz).
    static func twoPaths(_ wave: [Float], delay: Double, rate: Double = rate, rng: inout LCG) -> [Float] {
        let n = wave.count / 2, lag = Int(delay * rate)
        var out = [Float](repeating: 0, count: 2 * (n + lag))
        for path in 0 ..< 2 {
            // A few slow phasors make a fading gain of about 1 Hz spread.
            let waves = (0 ..< 8).map { _ in (rng.gaussian() * 0.5, rng.next() * 2 * Double.pi) }
            for i in 0 ..< n {
                var gr = 0.0, gi = 0.0
                for (f, p) in waves {
                    let a = 2 * Double.pi * f * Double(i) / rate + p
                    gr += cos(a) / 4
                    gi += sin(a) / 4
                }
                let x = Double(wave[2 * i]), y = Double(wave[2 * i + 1]), k = i + path * lag
                out[2 * k] += Float(gr * x - gi * y)
                out[2 * k + 1] += Float(gr * y + gi * x)
            }
        }
        return out
    }
}

/// SplitMix64, for the standard library's random functions.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    init(_ rng: inout LCG) { state = UInt64(rng.next() * 9_007_199_254_740_992) }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class RecognitionTests: XCTestCase {
    private let registry = DecoderRegistry(recognizers: [ALERecognizer(), SerialToneRecognizer()])

    private func check(_ id: String, _ block: IQBlock, center: Double = HFTestSignal.center) throws -> Recognition {
        let input = RecognitionInput(signal: try XCTUnwrap(DecoderInput(block: block)), centerHz: center, noiseDensity: 1 / 2_500.0)
        let outcome = registry.recognize(id, in: input)
        guard case let .checked(result) = outcome else {
            XCTFail("\(outcome)")
            throw CancellationError()
        }
        return result
    }

    /// Dial frequency an upper sideband receiver would be on for a signal in
    /// the middle of the capture.
    private let aleDial = HFTestSignal.center - 1_625
    private let modemDial = HFTestSignal.center - 1_800

    func testAWeakSoundingIsRecognized() throws {
        let block = HFTestSignal.capture(seconds: 3, snr: -3) { HFTestSignal.ale(words: 2, rng: &$0) }
        let result = try check("ale-2g", block)
        XCTAssertEqual(result.verdict, .confirmed)
        XCTAssertEqual(try XCTUnwrap(result.dialFrequencyHz), aleDial, accuracy: 10)
        // Two words in the middle of 3 s.
        let time = try XCTUnwrap(result.time)
        XCTAssertEqual(time.lowerBound, 1.108, accuracy: 0.01)
        XCTAssertEqual(time.upperBound, 1.892, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(result.snrDB), -3, accuracy: 1)
    }

    func testTheMeasuredCenterMayBeOff() throws {
        let ale = HFTestSignal.capture(seconds: 3, snr: 10) { HFTestSignal.ale(words: 3, offset: 310, rng: &$0) }
        XCTAssertEqual(try XCTUnwrap(check("ale-2g", ale).dialFrequencyHz), aleDial + 310, accuracy: 10)
        let modem = HFTestSignal.capture(seconds: 2, snr: 10) {
            HFTestSignal.psk(HFTestSignal.serialTone(.slow, seconds: 1, rng: &$0), offset: -270)
        }
        XCTAssertEqual(try XCTUnwrap(check("mil-188-110a", modem).dialFrequencyHz), modemDial - 270, accuracy: 10)
    }

    func testFadingOverTwoPathsIsWithstood() throws {
        for seed in 1 ... 3 as ClosedRange<UInt64> {
            let ale = HFTestSignal.capture(seconds: 4, snr: 6, seed: seed) { g in
                HFTestSignal.twoPaths(HFTestSignal.ale(words: 4, rng: &g), delay: 0.002, rng: &g)
            }
            XCTAssertEqual(try check("ale-2g", ale).verdict, .confirmed, "seed \(seed)")
            let modem = HFTestSignal.capture(seconds: 3, snr: 3, seed: seed) { g in
                HFTestSignal.twoPaths(HFTestSignal.psk(HFTestSignal.serialTone(.slow, segments: 0, seconds: 2.5, rng: &g)), delay: 0.002, rng: &g)
            }
            XCTAssertEqual(try check("mil-188-110a", modem).verdict, .confirmed, "seed \(seed)")
        }
    }

    func testSerialToneSpeedsAreToldApartWithoutThePreamble() throws {
        for (speed, variant) in [(HFModemTestSignal.Speed.fast, "2400 or 4800 bit/s"), (.slow, "150 to 1200 bit/s"), (.slowest, "75 bit/s")] {
            let block = HFTestSignal.capture(seconds: 3, snr: -3) {
                HFTestSignal.psk(HFTestSignal.serialTone(speed, segments: 0, seconds: 2.5, rng: &$0))
            }
            let result = try check("mil-188-110a", block)
            XCTAssertEqual(result.verdict, .confirmed, variant)
            XCTAssertEqual(result.variant, variant)
            XCTAssertEqual(try XCTUnwrap(result.dialFrequencyHz), modemDial, accuracy: 10)
            XCTAssertEqual(result.findings.count, 1)
        }
    }

    /// A sound card's clock may be off by several hundred millionths, which
    /// moves the symbols out of step within a second.
    func testASpeedIsFoundWhenTheSendersClockIsOff() throws {
        for (speed, variant) in [(HFModemTestSignal.Speed.fast, "2400 or 4800 bit/s"), (.slow, "150 to 1200 bit/s"), (.slowest, "75 bit/s")] {
            for error in [-850e-6, 850e-6] {
                let block = HFTestSignal.capture(seconds: 6, snr: 6) {
                    HFTestSignal.psk(HFTestSignal.serialTone(speed, seconds: 5, rng: &$0), baud: 2_400 * (1 + error))
                }
                XCTAssertEqual(try check("mil-188-110a", block).variant, variant, "\(error)")
            }
        }
    }

    /// The strongest 4 s can lie wholly inside the long preamble.
    func testASpeedIsFoundAfterALongPreamble() throws {
        let block = HFTestSignal.capture(seconds: 8, snr: 10) {
            HFTestSignal.psk(HFTestSignal.serialTone(.fast, segments: 24, seconds: 2, rng: &$0))
        }
        XCTAssertEqual(try check("mil-188-110a", block).variant, "2400 or 4800 bit/s")
    }

    func testThePreambleAloneIsEnough() throws {
        let block = HFTestSignal.capture(seconds: 1, snr: -3) { HFTestSignal.psk(HFTestSignal.serialTone(.slow, seconds: 0, rng: &$0)) }
        let result = try check("mil-188-110a", block)
        XCTAssertEqual(result.verdict, .confirmed)
        XCTAssertNil(result.variant, "the preamble does not show the speed")
    }

    /// The start of the randomizer as a published worked example gives it
    /// (dev.to/kg7hf, "The transmit chain", part 2), which settles its taps.
    func testTheRandomizerStartsAsPublished() {
        XCTAssertEqual(Array(SerialTone.dataScrambler.prefix(6)), [0, 2, 4, 3, 3, 6])
        XCTAssertEqual(SerialTone.dataScrambler.count, 160)
    }

    func testOtherSignalsAreNotMistaken() throws {
        for (name, make) in Self.others {
            let block = HFTestSignal.capture(seconds: 6, snr: 25, signal: make)
            for id in ["ale-2g", "mil-188-110a"] { XCTAssertEqual(try check(id, block).verdict, .notFound, "\(name) as \(id)") }
        }
        // And neither for the other.
        let ale = HFTestSignal.capture(seconds: 6, snr: 25) { HFTestSignal.ale(words: 13, rng: &$0) }
        XCTAssertEqual(try check("mil-188-110a", ale).verdict, .notFound)
        let modem = HFTestSignal.capture(seconds: 4, snr: 25) { HFTestSignal.psk(HFTestSignal.serialTone(.fast, seconds: 3, rng: &$0)) }
        XCTAssertEqual(try check("ale-2g", modem).verdict, .notFound)
    }

    /// Sweeps that repeat as often as the modem's randomizer or a fraction of
    /// it, 25 kHz wide, so that they cross the modem's band in a flash.
    func testSweepsInStepWithTheRandomizerAreNotMistaken() throws {
        let rate = 40_000.0
        for perSecond in [5.0, 15, 30, 60] {
            let block = HFTestSignal.capture(seconds: 1.5, snr: 25, rate: rate) { _ in
                var out: [Float] = []
                for i in 0 ..< Int(1.5 * rate) {
                    let t = (Double(i) / rate).truncatingRemainder(dividingBy: 1 / perSecond)
                    let phase = 2 * Double.pi * (-12_500 * t + 12_500 * perSecond * t * t)
                    out += [Float(cos(phase)), Float(sin(phase))]
                }
                return out
            }
            for id in ["ale-2g", "mil-188-110a"] { XCTAssertEqual(try check(id, block).verdict, .notFound, "\(perSecond) as \(id)") }
        }
    }

    func testAMissSaysWhenItProvesNothing() throws {
        let noise = HFTestSignal.capture(seconds: 3, snr: -100) { _ in [0, 0] }
        let short = HFTestSignal.capture(seconds: 0.35, snr: 20) { HFTestSignal.ale(words: 2, rng: &$0) }
        for id in ["ale-2g", "mil-188-110a"] {
            XCTAssertEqual(try check(id, noise).verdict, .cannotTell(.tooWeak))
            XCTAssertEqual(try check(id, short).verdict, .cannotTell(.tooShort))
            var input = RecognitionInput(signal: try XCTUnwrap(DecoderInput(block: noise)), centerHz: HFTestSignal.center)
            guard case let .checked(unknown) = registry.recognize(id, in: input) else { return XCTFail(id) }
            XCTAssertEqual(unknown.verdict, .cannotTell(.noiseUnknown))
            input.signal.lowerHz = HFTestSignal.center - 500
            input.signal.upperHz = HFTestSignal.center + 500
            guard case let .checked(narrow) = registry.recognize(id, in: input) else { return XCTFail(id) }
            XCTAssertEqual(narrow.verdict, .cannotTell(.tooNarrow))
        }
    }

    func testPrivateBandsAreNotLookedAt() throws {
        let block = IQBlock(samples: [Float](repeating: 0, count: 16_000), sampleRate: 8_000, centerFrequency: 880e6, startIndex: 0)
        let input = RecognitionInput(signal: try XCTUnwrap(DecoderInput(block: block)), centerHz: 880e6)
        guard case .blocked = registry.recognize("ale-2g", in: input) else { return XCTFail("not blocked") }
    }

    /// Other signals of about the same width, 5 s each.
    static let others: [(String, @Sendable (inout LCG) -> [Float])] = {
        typealias H = HFTestSignal
        @Sendable func tones(_ n: Int, _ count: Int, _ g: inout LCG) -> [Int] { (0 ..< count).map { _ in Int(g.next() * Double(n)) } }
        @Sendable func random(_ n: Int, _ g: inout LCG) -> [UInt8] { (0 ..< n).map { _ in UInt8(g.next() * 8) } }
        return [
            ("carrier", { _ in H.fsk([0], spacing: 0, lowest: 130, baud: 0.2) }),
            ("8 tones, no repeat", { H.ale(words: 13, repeats: false, rng: &$0) }),
            ("8 tones, other speed", { g in H.fsk(tones(8, 500, &g), spacing: 250, lowest: -875, baud: 100) }),
            ("RTTY 850 Hz", { g in H.fsk(tones(2, 227, &g), spacing: 850, lowest: -425, baud: 45.45) }),
            ("RTTY repeating RY", { _ in H.fsk((0 ..< 227).map { [0, 1, 0, 1, 0, 1, 1][$0 % 7] }, spacing: 850, lowest: -425, baud: 45.45) }),
            ("8 tones in order", { _ in H.fsk((0 ..< 625).map { $0 % 8 }, spacing: 250, lowest: -875, baud: 125) }),
            ("8-PSK 2400 baud", { g in H.psk(random(12_000, &g)) }),
            ("8-PSK 1800 baud", { g in H.psk(random(9_000, &g), baud: 1_800) }),
            ("PSK with other known symbols", { g in
                // Built like STANAG 4285: a fixed 80 at the start of every
                // 256, then 32 of data and 16 fixed, scrambled another way.
                let sync = (0 ..< 80).map { _ in UInt8(g.next() > 0.5 ? 4 : 0) }, scrambler = random(176, &g)
                var out: [UInt8] = []
                while out.count < 12_000 {
                    out += sync
                    for k in 0 ..< 176 { out.append(((k % 48 < 32 ? UInt8(g.next() * 8) : 0) + scrambler[k]) % 8) }
                }
                return H.psk(out)
            }),
            ("voice-like", { g in
                // A buzz with a wandering pitch, shaped in syllables.
                let n = Int(5 * H.rate)
                var out = [Float](repeating: 0, count: 2 * n), phase = [Double](repeating: 0, count: 30), pitch = 120.0
                var gains = [Double](repeating: 0, count: 30)
                for i in 0 ..< n {
                    if i % 800 == 0 {
                        pitch = 90 + 80 * g.next()
                        for h in 0 ..< 30 { gains[h] = g.next() * g.next() }
                    }
                    let syllable = pow(sin(Double.pi * 4 * Double(i) / H.rate), 2)
                    for h in 0 ..< 30 where pitch * Double(h + 1) < 2_800 {
                        phase[h] += 2 * Double.pi * (pitch * Double(h + 1) - 1_500) / H.rate
                        out[2 * i] += Float(0.4 * syllable * gains[h] * cos(phase[h]))
                        out[2 * i + 1] += Float(0.4 * syllable * gains[h] * sin(phase[h]))
                    }
                }
                return out
            }),
        ]
    }()
}
