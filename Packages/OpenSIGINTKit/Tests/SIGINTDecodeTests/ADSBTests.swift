// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Frames printed as worked examples in J. Sun, "The 1090 Megahertz Riddle".
final class ModeSFrameTests: XCTestCase {
    private func content(_ hex: String) throws -> ModeSContent {
        let frame = try XCTUnwrap(ModeSFrame(hex: hex))
        XCTAssertEqual(frame.parity, 0, hex)
        return frame.content
    }

    func testFlight() throws {
        XCTAssertEqual(try content("8D4840D6202CC371C32CE0576098"), .flight("KLM1023", category: nil))
        XCTAssertEqual(ModeSFrame(hex: "8D4840D6202CC371C32CE0576098")?.address, 0x4840D6)
    }

    func testVelocity() throws {
        guard case let .velocity(ground) = try content("8D485020994409940838175B284F") else { return XCTFail("not a velocity") }
        XCTAssertEqual(ground.kind, .ground)
        XCTAssertEqual(ground.knots ?? 0, 159.20, accuracy: 0.01)
        XCTAssertEqual(ground.direction ?? 0, 182.88, accuracy: 0.01)
        XCTAssertEqual(ground.verticalRate, -832)
        guard case let .velocity(air) = try content("8DA05F219B06B6AF189400CBC33F") else { return XCTFail("not a velocity") }
        XCTAssertEqual(air.kind, .trueAir)
        XCTAssertEqual(air.knots, 375)
        XCTAssertEqual(air.direction ?? 0, 243.98, accuracy: 0.01)
        XCTAssertEqual(air.verticalRate, -2304)
    }

    func testPositionInTheAir() throws {
        guard case let .position(even, altitude, _, _, _) = try content("8D40621D58C382D690C8AC2863A7"),
              case let .position(odd, _, _, _, _) = try content("8D40621D58C386435CC412692AD6") else { return XCTFail("not positions") }
        XCTAssertEqual(altitude, 38_000)
        let place = try XCTUnwrap(CompactPositionReporting.global(even: even, odd: odd, newestIsOdd: false))
        XCTAssertEqual(place.latitude, 52.2572, accuracy: 1e-4)
        XCTAssertEqual(place.longitude, 3.91937, accuracy: 1e-4)
        let near = try XCTUnwrap(CompactPositionReporting.nearby(even, near: AircraftPosition(latitude: 52.258, longitude: 3.918)))
        XCTAssertEqual(near.latitude, 52.2572, accuracy: 1e-4)
        XCTAssertEqual(near.longitude, 3.91937, accuracy: 1e-4)
    }

    func testPositionOnTheGround() throws {
        guard case let .position(p, _, _, knots, track) = try content("8C4841753A9A153237AEF0F275BE") else { return XCTFail("not a position") }
        XCTAssertTrue(p.onGround)
        XCTAssertEqual(knots ?? 0, 17, accuracy: 0.01)
        XCTAssertEqual(track ?? 0, 92.8, accuracy: 0.1)
        let place = try XCTUnwrap(CompactPositionReporting.nearby(p, near: AircraftPosition(latitude: 51.99, longitude: 4.375)))
        XCTAssertEqual(place.latitude, 52.320561, accuracy: 1e-5)
        XCTAssertEqual(place.longitude, 4.735735, accuracy: 1e-5)
    }

    func testPositionsSurviveARoundTripAnywhere() throws {
        for latitude in stride(from: -80.0, through: 80, by: 7.3) {
            for longitude in stride(from: -179.0, through: 179, by: 23.7) {
                let here = AircraftPosition(latitude: latitude, longitude: longitude)
                let even = CompactPositionReporting.encode(here, odd: false), odd = CompactPositionReporting.encode(here, odd: true)
                let found = try XCTUnwrap(CompactPositionReporting.global(even: even, odd: odd, newestIsOdd: true))
                XCTAssertLessThan(found.distance(to: here), 0.02)
                let ground = CompactPositionReporting.encode(here, odd: true, onGround: true)
                let near = AircraftPosition(latitude: latitude + 0.2, longitude: longitude - 0.2)
                XCTAssertLessThan(try XCTUnwrap(CompactPositionReporting.nearby(ground, near: near)).distance(to: here), 0.01)
            }
        }
    }

    func testOldAltitudeCode() {
        // Every 100 ft step once, in the code's whole range.
        let feet = (1 ..< 4096).filter { $0 & 0x10 == 0 }.compactMap(ModeSFrame.altitude12).sorted()
        XCTAssertEqual(feet, Array(stride(from: -1_200, through: 126_700, by: 100)))
    }

    func testRegistrations() {
        XCTAssertEqual(AircraftRegistration.unitedStates(address: 0xA00001), "N1")
        XCTAssertEqual(AircraftRegistration.unitedStates(address: 0xA00002), "N1A")
        XCTAssertEqual(AircraftRegistration.unitedStates(address: 0xA00003), "N1AA")
        XCTAssertEqual(AircraftRegistration.unitedStates(address: 0xA061D9), "N12345")
        XCTAssertEqual(AircraftRegistration.unitedStates(address: 0xADF7C7), "N99999")
        XCTAssertNil(AircraftRegistration.unitedStates(address: 0xADF7C8))
        XCTAssertNil(AircraftRegistration.unitedStates(address: 0x4840D6))
    }

    func testBrokenHexIsRefused() {
        XCTAssertNil(ModeSFrame(hex: "8D4840"))
        XCTAssertNil(ModeSFrame(hex: "8D4840D6202CC371C32CE057609G"))
    }
}

final class ADSBSignalTests: XCTestCase {
    private func noise(_ count: Int, power: Double, seed: UInt64) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Double(state >> 11) + 0.5) / 9_007_199_254_740_992
        }
        let sigma = (power / 2).squareRoot()
        // Drawn at random from 65,536 Gaussian values: a tenth of the time of making each one.
        let values: [Float] = (0 ..< 65_536).map { _ in
            let radius: Double = (-2 * log(uniform())).squareRoot()
            return Float(sigma * radius * cos(2 * Double.pi * uniform()))
        }
        return [Float](unsafeUninitializedCapacity: 2 * count) { out, filled in
            for i in 0 ..< 2 * count {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                out.initializeElement(at: i, to: values[Int(state >> 48)])
            }
            filled = 2 * count
        }
    }

    private func run(_ iq: [Float], rate: Double, start: Double? = 1_000, decoder: ADSBDecoder = ADSBDecoder()) -> [DecodedMessage] {
        let registry = DecoderRegistry(decoders: [decoder])
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: 1_090e6, startIndex: 0)
        let outcome = registry.run("adsb", on: DecoderInput(block: block, lowerHz: 1_089e6, upperHz: 1_091e6, startTime: start))
        if case let .failed(text) = outcome { XCTFail(text) }
        return outcome.messages
    }

    /// `count` frames, one a millisecond, at odd moments; how many are read.
    private func share(rate: Double, snrDB: Double, count: Int = 200, seed: UInt64 = 1) -> Double {
        var iq = noise(Int(Double(count + 1) * 1e-3 * rate), power: 1e-4, seed: seed)
        var sent: Set<String> = []
        for i in 0 ..< count {
            let frame = ModeSModulator.airborne(address: UInt32(0xA10000 + i), position: AircraftPosition(latitude: 38.9, longitude: -77),
                                                odd: i % 2 == 1, altitudeFeet: 5_000 + 25 * i)!
            sent.insert(frame.hex)
            ModeSModulator.add(frame, to: &iq, sampleRate: rate, start: (Double(i) + 0.317 + 0.000137 * Double(i % 7)) * 1e-3,
                               amplitude: 1e-2 * pow(10, snrDB / 20), offsetHz: 40e3, phase: Double(i))
        }
        let read = run(iq, rate: rate).compactMap { $0.fields["raw"] }
        XCTAssertTrue(Set(read).isSubset(of: sent), "nothing made up")
        XCTAssertEqual(read.count, Set(read).count, "each once")
        return Double(read.count) / Double(count)
    }

    /// The rates the app gives the decoder (3 to 6 MS/s). Noise is counted
    /// in the whole sample rate.
    func testReadsFramesAtReceiverRates() {
        for rate in [3e6, 4e6, 5e6, 6e6] {
            XCTAssertGreaterThan(share(rate: rate, snrDB: 18), 0.98, "\(rate)")
        }
        XCTAssertGreaterThan(share(rate: 4e6, snrDB: 11), 0.9)
    }

    func testRepliesCountOnlyForAircraftAlreadyHeard() throws {
        let rate = 4e6
        // An altitude reply (format 4): the address is mixed into the parity.
        let reply = try XCTUnwrap(ModeSModulator.frame([0x20, 0x00, 0x18, 0x38], overlay: 0xA12345))
        XCTAssertEqual(reply.address, 0xA12345)
        let hello = try XCTUnwrap(ModeSModulator.frame([0x5D, 0xA1, 0x23, 0x45]))
        var first = noise(40_000, power: 1e-4, seed: 3)
        ModeSModulator.add(reply, to: &first, sampleRate: rate, start: 0.001, amplitude: 0.2)
        var second = first
        ModeSModulator.add(hello, to: &second, sampleRate: rate, start: 0.003, amplitude: 0.2)
        ModeSModulator.add(reply, to: &second, sampleRate: rate, start: 0.005, amplitude: 0.2)
        let decoder = ADSBDecoder()
        XCTAssertEqual(run(first, rate: rate, decoder: decoder).count, 0)
        XCTAssertEqual(run(second, rate: rate, decoder: decoder).map { $0.fields["address"] }, ["A12345", "A12345"])
        XCTAssertEqual(run(first, rate: rate, start: 1_001, decoder: decoder).count, 1, "remembered in the next stretch")
        XCTAssertEqual(run(first, rate: rate, start: 2_000, decoder: decoder).count, 0, "and forgotten later")
    }

    func testPutsOneWrongBitRight() throws {
        let rate = 4e6
        let good = try XCTUnwrap(ModeSFrame(hex: "8D40621D58C382D690C8AC2863A7"))
        var bytes = good.bytes
        bytes[6] ^= 0x10
        let bad = try XCTUnwrap(ModeSFrame(bytes: bytes))
        var iq = noise(40_000, power: 1e-5, seed: 5)
        ModeSModulator.add(bad, to: &iq, sampleRate: rate, start: 0.001, amplitude: 0.2)
        ModeSModulator.add(good, to: &iq, sampleRate: rate, start: 0.003, amplitude: 0.2)
        ModeSModulator.add(bad, to: &iq, sampleRate: rate, start: 0.005, amplitude: 0.2)
        let read = run(iq, rate: rate)
        XCTAssertEqual(read.map { $0.fields["raw"] }, [good.hex, good.hex], "only once the aircraft is known")
        XCTAssertEqual(read.last?.fields["corrected"], "1")
    }

    func testNoiseAloneGivesNothing() {
        XCTAssertEqual(run(noise(4_000_000, power: 1e-3, seed: 9), rate: 4e6).count, 0)
    }

    func testLevels() throws {
        let rate = 4e6
        var iq = noise(400_000, power: 1e-4, seed: 11)
        for i in 0 ..< 20 {
            ModeSModulator.add(try XCTUnwrap(ModeSFrame(hex: "8D4840D6202CC371C32CE0576098")), to: &iq, sampleRate: rate,
                               start: 0.002 + 0.004 * Double(i), amplitude: 0.1)
        }
        let read = run(iq, rate: rate)
        XCTAssertEqual(read.count, 20)
        XCTAssertEqual(read[0].snrDB ?? 0, 20, accuracy: 1.5)
        XCTAssertEqual(Double(read[0].fields["powerDBFS"] ?? "") ?? 0, -20, accuracy: 1.5)
    }

    func testOnlyOn1090() {
        let block = IQBlock(samples: [Float](repeating: 0, count: 4_000), sampleRate: 2e6, centerFrequency: 978e6, startIndex: 0)
        let outcome = DecoderRegistry(decoders: [ADSBDecoder()]).run("adsb", on: DecoderInput(block: block, lowerHz: 977e6, upperHz: 979e6))
        guard case let .blocked(reasons) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(reasons, ["ADS-B is decoded only inside 1089-1091 MHz"])
    }
}

final class AircraftTrackerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    func testPutsAnAircraftTogether() throws {
        var tracker = AircraftTracker()
        let home = AircraftPosition(latitude: 38.95, longitude: -77.45)
        for i in 0 ..< 6 {
            let here = AircraftPosition(latitude: home.latitude + 0.001 * Double(i), longitude: home.longitude)
            let frame = try XCTUnwrap(ModeSModulator.airborne(address: 0xA061D9, position: here, odd: i % 2 == 1, altitudeFeet: 3_500))
            tracker.add(frame, at: t0.addingTimeInterval(0.5 * Double(i)))
            if i == 0 { XCTAssertTrue(tracker.aircraft.isEmpty, "one frame alone is not listed") }
            if i == 1 { XCTAssertNil(tracker.aircraft.first?.position, "a first position waits for a second") }
        }
        let a = try XCTUnwrap(tracker.aircraft.first)
        XCTAssertEqual(a.registration, "N12345")
        XCTAssertEqual(a.altitudeFeet, 3_500)
        XCTAssertEqual(a.position?.latitude ?? 0, 38.955, accuracy: 0.001)
        XCTAssertEqual(a.position?.longitude ?? 0, -77.45, accuracy: 0.001)
        tracker.forget(before: t0.addingTimeInterval(200))
        XCTAssertEqual(tracker.aircraft.count, 1)
        tracker.forget(before: t0.addingTimeInterval(400))
        XCTAssertTrue(tracker.aircraft.isEmpty)
    }

    func testAJumpIsNotBelievedAtOnce() throws {
        var tracker = AircraftTracker()
        func add(_ latitude: Double, _ i: Int) throws {
            let here = AircraftPosition(latitude: latitude, longitude: -77.45)
            tracker.add(try XCTUnwrap(ModeSModulator.airborne(address: 0xA061D9, position: here, odd: i % 2 == 1, altitudeFeet: 3_500)),
                        at: t0.addingTimeInterval(0.5 * Double(i)))
        }
        for i in 0 ..< 4 { try add(38.95, i) }
        try add(39.5, 4)
        XCTAssertEqual(tracker.aircraft.first?.position?.latitude ?? 0, 38.95, accuracy: 0.001)
        for i in 5 ..< 9 { try add(39.5, i) }
        XCTAssertEqual(tracker.aircraft.first?.position?.latitude ?? 0, 39.5, accuracy: 0.001)
    }

    func testSquawkAndEmergency() throws {
        var tracker = AircraftTracker()
        // 7700 in a reply (format 5): A = 7 and B = 7.
        let reply = try XCTUnwrap(ModeSModulator.frame([0x28, 0x00, 0x0A, 0xAA], overlay: 0xA12345))
        XCTAssertEqual(reply.content, .squawk("7700"))
        tracker.add(reply, at: t0)
        tracker.add(reply, at: t0.addingTimeInterval(1))
        XCTAssertEqual(tracker.aircraft.first?.emergency, "Emergency")
        XCTAssertEqual(tracker.aircraft.first?.sendsADSB, false)
    }
}

/// Not run by default: writes what this decoder makes of the frames in
/// ADSB_FRAMES (one hex frame a line), for comparing with another decoder.
final class ModeSOracleTests: XCTestCase {
    func testWriteForComparison() throws {
        guard let path = ProcessInfo.processInfo.environment["ADSB_FRAMES"] else { throw XCTSkip("needs ADSB_FRAMES") }
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        let out = lines.map { line in "\(line) " + (ModeSFrame(hex: String(line)).map { "\($0.content)" } ?? "none") }
        try out.joined(separator: "\n").write(toFile: path + ".out", atomically: true, encoding: .utf8)
    }
}
