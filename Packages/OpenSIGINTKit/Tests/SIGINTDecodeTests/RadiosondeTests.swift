// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class RadiosondeTests: XCTestCase {
    private let center = 403e6

    /// Gaussian noise with a power of 1 in 10 kHz.
    private func noise(_ seconds: Double, rate: Double, seed: UInt64 = 5) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        let sigma = (rate / 10_000 / 2).squareRoot()
        return (0 ..< Int(seconds * rate)).flatMap { _ -> [Float] in
            let r = sigma * (-2 * log(max(uniform(), 1e-300))).squareRoot(), angle = 2 * Double.pi * uniform()
            return [Float(r * cos(angle)), Float(r * sin(angle))]
        }
    }

    private func decode(_ iq: [Float], rate: Double, half: Double? = nil, at hz: Double? = nil) -> DecodeOutcome {
        let hz = hz ?? center, half = half ?? 0.45 * rate
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: hz, startIndex: 0)
        return DecoderRegistry(decoders: [RadiosondeDecoder()]).run(RadiosondeDecoder.id, on: DecoderInput(block: block, lowerHz: hz - half, upperHz: hz + half))
    }

    private func level(_ snrDB: Double) -> Double { pow(10, snrDB / 20) }

    private func track(_ messages: [DecodedMessage], into tracker: inout SondeTracker, from start: Double = 1_000_000) {
        for m in messages {
            tracker.add(type: m.fields["type"], raw: m.fields["raw"], frequencyHz: m.frequencyHz,
                        at: Date(timeIntervalSince1970: start + m.timeOffset), snrDB: m.snrDB)
        }
    }

    // MARK: Frames

    func testReedSolomonPutsTwelveWrongBytesRight() {
        let message = (0 ..< 231).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
        let word = SondeReedSolomon.check(message) + message
        var clean = word
        XCTAssertEqual(SondeReedSolomon.correct(&clean), 0)
        var broken = word
        for i in 0 ..< 12 { broken[i * 20 + 3] ^= UInt8(i * 19 + 1) }
        XCTAssertEqual(SondeReedSolomon.correct(&broken), 12)
        XCTAssertEqual(broken, word)
        for i in 0 ..< 13 { broken[i * 19 + 3] ^= UInt8(i * 19 + 1) }
        XCTAssertNil(SondeReedSolomon.correct(&broken))
    }

    func testRS41Frame() throws {
        let sonde = SondeModulator.RS41()
        var sent = sonde.frame(number: 258)
        XCTAssertEqual(sent.count, 320)
        XCTAssertEqual(RS41Frame.bits(of: Array(sent[0 ..< 8])), RS41Frame.sync)
        for i in 0 ..< 20 { sent[60 + 7 * i] ^= 0x41 }
        let (frame, corrected) = try XCTUnwrap(RS41Frame.read(received: sent))
        XCTAssertEqual(corrected, 20)
        let status = try XCTUnwrap(frame.status)
        XCTAssertEqual(status.number, 258)
        XCTAssertEqual(status.serial, "T0000001")
        XCTAssertEqual(status.batteryVolts, 2.8)
        XCTAssertEqual(status.pieceNumber, 3)
        XCTAssertFalse(frame.isEncrypted)
        let place = try XCTUnwrap(frame.place)
        let here = try XCTUnwrap(EarthPlace(xyz: place.xyz))
        XCTAssertEqual(here.latitude, 10, accuracy: 1e-6)
        XCTAssertEqual(here.longitude, 20, accuracy: 1e-6)
        XCTAssertEqual(here.height, 5_000, accuracy: 0.02)
        let v = here.northEastUp(place.velocity)
        XCTAssertEqual(v.north, 3, accuracy: 0.02)
        XCTAssertEqual(v.east, 4, accuracy: 0.02)
        XCTAssertEqual(v.up, 5, accuracy: 0.02)

        XCTAssertTrue(try XCTUnwrap(RS41Frame.read(received: sonde.frame(number: 1, isLong: true))).frame.hasInstruments)
        XCTAssertNil(RS41Frame.read(received: [UInt8](repeating: 0x55, count: 320)))
    }

    func testDFMFrame() throws {
        let sonde = SondeModulator.DFM()
        let chips = sonde.chips(frames: 2)
        XCTAssertEqual(chips.count, 2 * DFMFrame.chips)
        var soft: [Float] = chips.map { $0 == 1 ? 1 : -1 }
        // One wrong bit in each word can be put right.
        soft[40] = -soft[40]
        soft[41] = -soft[41]
        let frame = try XCTUnwrap(DFMFrame.read(chips: soft))
        XCTAssertEqual(frame.config?.channel, 0)
        XCTAssertEqual(frame.places.map(\.channel), [0, 1])
        XCTAssertEqual(DFMFrame(text: frame.text), frame)
        // A block in doubt is left out, not guessed.
        for k in 200 ..< 260 { soft[k] = 0 }
        let less = try XCTUnwrap(DFMFrame.read(chips: soft))
        XCTAssertEqual(less.config, frame.config)
        XCTAssertEqual(less.places, [frame.places[1]])
        XCTAssertEqual(DFMFrame(text: less.text), less)
    }

    // MARK: Signals

    func testRS41Signal() throws {
        let rate = 48_000.0, sonde = SondeModulator.RS41()
        for (swapped, offset) in [(1.0, 1_200.0), (-1.0, -2_000.0)] {
            var iq = noise(2, rate: rate)
            for n in 0 ..< 2 {
                SondeModulator.add(sonde.bits(number: 7 + n), baud: 4_800, to: &iq, sampleRate: rate, start: 0.1 + Double(n), amplitude: level(10),
                                   offsetHz: offset, deviation: swapped * 2_400)
            }
            let found = decode(iq, rate: rate).messages
            XCTAssertEqual(found.map(\.text), ["RS41 T0000001, frame 7", "RS41 T0000001, frame 8"])
            let first = try XCTUnwrap(found.first)
            XCTAssertEqual(first.timeOffset, 0.1 + 320 / 4_800, accuracy: 0.0002)
            XCTAssertEqual(first.frequencyHz, center + offset, accuracy: 100)
            XCTAssertEqual(try XCTUnwrap(first.snrDB), 8.5, accuracy: 2)
        }
    }

    func testLongRS41Signal() {
        let rate = 50_000.0
        var iq = noise(1.1, rate: rate)
        SondeModulator.add(SondeModulator.RS41().bits(number: 9, isLong: true), baud: 4_800, to: &iq, sampleRate: rate, start: 0.05, amplitude: level(12))
        let found = decode(iq, rate: rate).messages
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.fields["raw"]?.count, 2 * 518)
    }

    func testWeakSignals() {
        let rate = 48_000.0
        var iq = noise(10, rate: rate)
        for n in 0 ..< 10 {
            SondeModulator.add(SondeModulator.RS41().bits(number: n), baud: 4_800, to: &iq, sampleRate: rate, start: Double(n) + 0.1, amplitude: level(5))
        }
        XCTAssertGreaterThanOrEqual(decode(iq, rate: rate).messages.count, 9)
        iq = noise(10, rate: rate, seed: 6)
        SondeModulator.add(SondeModulator.DFM().chips(frames: 44), baud: 2_500, to: &iq, sampleRate: rate, start: 0.02, amplitude: level(4))
        XCTAssertGreaterThanOrEqual(decode(iq, rate: rate).messages.count, 36)
    }

    func testFindsSondesInAWideBand() {
        let rate = 1e6, sonde = SondeModulator.RS41()
        var iq = noise(1.2, rate: rate)
        SondeModulator.add(sonde.bits(number: 3), baud: 4_800, to: &iq, sampleRate: rate, start: 0.2, amplitude: level(12), offsetHz: 310_000)
        SondeModulator.add(SondeModulator.DFM().chips(frames: 5), baud: 2_500, to: &iq, sampleRate: rate, start: 0, amplitude: level(12), offsetHz: -250_000,
                           deviation: -2_400)
        // A steady tone is not worth a look.
        for n in 0 ..< iq.count / 2 { iq[2 * n] += Float(level(30) * cos(2 * Double.pi * 0.1 * Double(n))) }
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
        let looked = SondeReceiver.candidates(block, from: -450_000, to: 450_000)
        XCTAssertEqual(looked.count, 2)
        let found = decode(iq, rate: rate).messages
        XCTAssertEqual(found.filter { $0.fields["type"] == "RS41" }.count, 1)
        XCTAssertGreaterThanOrEqual(found.filter { $0.fields["type"] == "DFM" }.count, 4)
        for m in found { XCTAssertEqual(m.frequencyHz, center + (m.fields["type"] == "RS41" ? 310_000 : -250_000), accuracy: 200) }
    }

    func testLiveEverySignalGetsItsTurn() {
        // Five things that are no sonde, all stronger than the sonde.
        let rate = 400_000.0, memory = DecoderMemory()
        var iq = noise(1, rate: rate)
        for k in 0 ..< 5 {
            let bits = noise(0.3, rate: 48_000, seed: UInt64(k + 20)).prefix(9_600).map { $0 > 0 ? UInt8(1) : 0 }
            SondeModulator.add(bits, baud: 9_600, to: &iq, sampleRate: rate, start: 0, amplitude: level(25), offsetHz: Double(k) * 30_000 - 150_000)
        }
        SondeModulator.add(SondeModulator.RS41().bits(number: 1), baud: 4_800, to: &iq, sampleRate: rate, start: 0.1, amplitude: level(14), offsetHz: 120_000)
        let registry = DecoderRegistry(decoders: [RadiosondeDecoder()])
        let counts = (0 ..< 4).map { second -> Int in
            let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
            return registry.run(RadiosondeDecoder.id, on: DecoderInput(block: block, lowerHz: center - 180_000, upperHz: center + 180_000,
                                                                       startTime: Double(second), memory: memory)).messages.count
        }
        XCTAssertEqual(counts, [0, 1, 1, 1], "not among the first three, and then never lost")
    }

    func testNothingInNoise() {
        XCTAssertEqual(decode(noise(20, rate: 48_000), rate: 48_000).messages, [])
    }

    func testOnlyInItsBand() {
        guard case .blocked = decode(noise(0.1, rate: 48_000), rate: 48_000, at: 460e6) else { return XCTFail("must be refused") }
    }

    // MARK: Putting sondes together

    /// Calibration with values chosen so the results can be worked out by hand.
    private func calibration() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 816)
        func set(_ at: Int, _ x: Float) {
            for i in 0 ..< 4 { bytes[at + i] = UInt8(truncatingIfNeeded: x.bitPattern >> UInt32(8 * i)) }
        }
        set(0x03D, 750)
        set(0x041, 1_100)
        set(0x045, 0)
        set(0x049, 47)
        // 1000 ohms at 0 °C and 4 ohms a degree, with half a degree to add.
        for (curve, scale) in [(0x04D, 0x059), (0x125, 0x131)] {
            set(curve, -250)
            set(curve + 4, 0.25)
            set(scale, 1)
        }
        set(0x05D, 0.5)
        // 40 picofarads dry, and 100 % for a tenth more.
        set(0x075, 40)
        set(0x079, 10)
        set(0x07D + 24, 100)
        // Pressure: 500 hPa times the share.
        set(0x25E, 0)
        set(0x25E + 4, 0)
        set(0x25E + 24, 1)
        set(0x25E + 28, 100)
        set(0x25E + 32, 50)
        bytes.replaceSubrange(0x218 ..< 0x222, with: Array("RS41-TEST\0".utf8))
        return bytes
    }

    private func counts(_ shares: [Double], pressureTemperature: Int16) -> [UInt8] {
        var out: [UInt8] = []
        for share in shares {
            for x in [100_000 + 100_000 * share, 100_000, 200_000] {
                let v = Int(x.rounded())
                out += [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255)]
            }
        }
        out += [0, 0, UInt8(truncatingIfNeeded: pressureTemperature), UInt8(truncatingIfNeeded: pressureTemperature >> 8), 0, 0]
        return out
    }

    func testRS41Values() throws {
        var sonde = SondeModulator.RS41()
        sonde.calibration = calibration()
        // 960 ohms is -10 °C; the humidity sensor is as warm; 42 pF is half of the way to 100 %.
        sonde.measurements = counts([(960.0 - 750.0) / 350.0, 42.0 / 47, (960.0 - 750.0) / 350.0, 0.5], pressureTemperature: 200)
        var tracker = SondeTracker()
        for n in 0 ..< 51 {
            let frame = try XCTUnwrap(RS41Frame.read(received: sonde.frame(number: n))).frame
            XCTAssertTrue(tracker.add(type: "RS41", raw: frame.data.hexText, frequencyHz: center, at: Date(timeIntervalSince1970: Double(n))))
            let now = try XCTUnwrap(tracker.sondes.first)
            XCTAssertEqual(now.temperature == nil, n < 7)
            XCTAssertEqual(now.humidity == nil, n < 46)
            if n == 10 { XCTAssertEqual(now.waitingFor, "calibration 11 of 51") }
        }
        XCTAssertEqual(tracker.all.count, 1)
        let s = try XCTUnwrap(tracker.sondes.first)
        XCTAssertNil(s.waitingFor)
        XCTAssertEqual(s.type, "Vaisala RS41-TEST")
        XCTAssertEqual(s.serial, "T0000001")
        XCTAssertEqual(try XCTUnwrap(s.temperature), -9.5, accuracy: 0.01)
        let warmer = RS41Calibration.saturation(-10) / RS41Calibration.saturation(-9.5)
        XCTAssertEqual(try XCTUnwrap(s.humidity), 50 * warmer, accuracy: 0.05)
        // x = 1 / share = 2, times (100 + 50 x 2 °C).
        XCTAssertEqual(try XCTUnwrap(s.pressure), 400, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(s.speed), 5, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(s.direction), 53.13, accuracy: 0.2)
        XCTAssertEqual(try XCTUnwrap(s.climb), 5, accuracy: 0.02)
        XCTAssertTrue(s.summary.contains("rising 5.0 m/s"), s.summary)
    }

    func testSaturation() {
        // Water boils at 100 °C, and 20 °C is in every table.
        XCTAssertEqual(RS41Calibration.saturation(100), 1_014, accuracy: 2)
        XCTAssertEqual(RS41Calibration.saturation(20), 23.39, accuracy: 0.03)
    }

    func testEncryptedSondeGivesOnlyItsSerialNumber() throws {
        var sonde = SondeModulator.RS41()
        sonde.encryption = 3
        var tracker = SondeTracker()
        for n in 0 ..< 3 {
            let frame = try XCTUnwrap(RS41Frame.read(received: sonde.frame(number: n))).frame
            tracker.add(type: "RS41", raw: frame.data.hexText, frequencyHz: center, at: Date(timeIntervalSince1970: Double(n)))
        }
        let s = try XCTUnwrap(tracker.sondes.first)
        XCTAssertTrue(s.isEncrypted)
        XCTAssertEqual(s.serial, "T0000001")
        XCTAssertNil(s.latitude)
        XCTAssertNil(s.heightMeters)
        XCTAssertTrue(s.summary.contains("encrypted"))
    }

    func testDFMPutTogether() throws {
        for layout in [2, 4] {
            var sonde = SondeModulator.DFM()
            sonde.layout = layout
            var tracker = SondeTracker()
            let chips = sonde.chips(frames: 40)
            for n in 0 ..< 40 {
                let soft: [Float] = chips[560 * n ..< 560 * (n + 1)].map { $0 == 1 ? 1 : -1 }
                let frame = try XCTUnwrap(DFMFrame.read(chips: soft))
                tracker.add(type: "DFM", raw: frame.text, frequencyHz: center, at: Date(timeIntervalSince1970: 1_000_000 + 0.224 * Double(n)))
            }
            let s = try XCTUnwrap(tracker.sondes.first)
            XCTAssertEqual(tracker.all.count, 1)
            XCTAssertEqual(s.serial, "01000001")
            XCTAssertEqual(try XCTUnwrap(s.latitude), 10, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(s.longitude), -20, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(s.heightMeters), 5_000, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(s.speed), 12, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(s.direction), 300, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(s.climb), 5, accuracy: 0.01)
            XCTAssertEqual(s.type, "GRAW DFM-17")
            // (9000 - 1000) / 100000 x 339.6 kilohms = 27,168 ohms, between the data sheet's 27,996 (-15 °C) and 22,043 (-10 °C).
            XCTAssertEqual(try XCTUnwrap(s.temperature), -14.4, accuracy: 0.1)
            XCTAssertNil(s.humidity)
        }
    }

    func testDFM17ThermistorFollowsItsDataSheet() {
        for (ohms, celsius) in [(259_960.0, -55.0), (104_800, -40), (35_834, -20), (13_968, 0), (6_068, 20), (3_450, 35)] {
            XCTAssertEqual(DFMAssembly.temperature17(ohms: ohms), celsius, accuracy: 0.02)
        }
    }

    func testOlderDFMThermistor() {
        XCTAssertEqual(DFMAssembly.temperatureOlder(ohms: 5_000), 25, accuracy: 1e-6)
        // Ten times the resistance: 1 / 298.15 + 2.302585 / 3450 = 1 / 248.67 kelvin.
        XCTAssertEqual(DFMAssembly.temperatureOlder(ohms: 50_000), -24.5, accuracy: 0.05)
    }

    func testDFMSerialNumberShowsAtOnceAndIsPutRight() {
        func half(_ value: UInt64, _ which: UInt64, channel: Int = 10) -> DFMFrame.Block { DFMFrame.Block(channel: channel, value: 0xC << 20 | value << 4 | which) }
        var sonde = DFMAssembly()
        let now = Date(timeIntervalSince1970: 1_000)
        func add(_ block: DFMFrame.Block) -> String? { sonde.add(config: block, at: now).map { $0.serial + ($0.isSure ? " sure" : "") } }
        // 25,000,001 is 0x017D7841. The halves come in either order, seconds apart.
        XCTAssertNil(add(half(0x7841, 1)))
        XCTAssertEqual(add(half(0x017D, 0)), "25000001")
        XCTAssertTrue(sonde.isDFM17)
        XCTAssertEqual(add(half(0x017D, 0)), "25000001", "only one half came twice")
        XCTAssertEqual(add(half(0x7841, 1)), "25000001 sure")
        XCTAssertEqual(add(half(0x7840, 1)), "25000000", "a wrong half is not sure")
        var older = DFMAssembly()
        _ = older.add(config: half(0x7841, 1, channel: 6), at: now)
        XCTAssertNotNil(older.add(config: half(0x017D, 0, channel: 6), at: now))
        XCTAssertFalse(older.isDFM17)
    }

    func testAStrongSignalIsReadOnce() throws {
        let rate = 250_000.0
        var iq = noise(1.2, rate: rate)
        SondeModulator.add(SondeModulator.DFM().chips(frames: 5), baud: 2_500, to: &iq, sampleRate: rate, start: 0.02, amplitude: level(50), offsetHz: 20_000, deviation: 2_500)
        guard case let .decoded(found) = decode(iq, rate: rate) else { return XCTFail("nothing read") }
        XCTAssertEqual(found.count, 5)
        for m in found { XCTAssertEqual(m.frequencyHz, center + 20_000, accuracy: 200) }
    }

    func testAPlaceABalloonCannotReachMustComeTwice() {
        var s = Radiosonde(id: "x", maker: .graw, frequencyHz: center, time: Date(timeIntervalSince1970: 0))
        func move(_ lat: Double, _ t: Double) -> Bool { s.move(latitude: lat, longitude: 20, at: Date(timeIntervalSince1970: t), isSure: false) }
        XCTAssertFalse(move(10, 0))
        XCTAssertTrue(move(10.0001, 1))
        XCTAssertFalse(move(12, 2))
        XCTAssertTrue(move(10.0002, 3))
        XCTAssertEqual(s.latitude, 10.0002)
    }

    func testTwoSondesAndForgetting() throws {
        var tracker = SondeTracker()
        for (serial, hz) in [("T0000001", 402e6), ("T0000002", 404e6)] {
            var sonde = SondeModulator.RS41()
            sonde.serial = serial
            let frame = try XCTUnwrap(RS41Frame.read(received: sonde.frame(number: 1))).frame
            tracker.add(type: "RS41", raw: frame.data.hexText, frequencyHz: hz, at: Date(timeIntervalSince1970: 100))
        }
        XCTAssertEqual(tracker.sondes.map(\.serial), ["T0000001", "T0000002"])
        tracker.forget(before: Date(timeIntervalSince1970: 100 + SondeTracker.life))
        XCTAssertEqual(tracker.sondes, [])
    }
}
