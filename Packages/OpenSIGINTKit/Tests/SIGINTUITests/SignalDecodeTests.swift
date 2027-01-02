// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
import SIGINTDetect
import SIGINTIdentify
import SIGINTMeasure
import SIGINTMesh
@testable import SIGINTUI
import XCTest

/// The inspector's Decode button: modulation, fitting decoders, verdict.
@MainActor
final class SignalDecodeTests: XCTestCase {
    private func noise(_ seconds: Double, rate: Double, level: Float) -> [Float] {
        var state: UInt64 = 7
        return (0 ..< 2 * Int(seconds * rate)).map { _ -> Float in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * level
        }
    }

    private func input(_ samples: [Float], rate: Double, center: Double?, width: Double) -> SignalDecode.Input {
        let middle = center ?? 0
        return SignalDecode.Input(samples: samples, sampleRate: rate, center: center, band: middle - width / 2 ... middle + width / 2,
                                  startTime: 1_000, noiseDensity: nil, decoders: DecoderController(directory: nil).selectionDecoders)
    }

    private func run(_ input: SignalDecode.Input) throws -> SignalDecode {
        SignalDecode.run(input, registry: .station(keyring: MeshtasticKeyring()), library: try EncodingLibrary.bundled.get())
    }

    private func packet(offset: Double, information: String) -> [Float] {
        var iq = noise(1.6, rate: 60_000, level: 0.1)
        let frame = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), path: [],
                              information: Array(information.utf8))
        APRSModulator.add(frame, to: &iq, sampleRate: 60_000, offsetHz: offset, startTime: 0.3) { _ in 0.3 }
        return iq
    }

    func testEveryDecoderHasAPlaceInTheLibrary() async throws {
        let library = try EncodingLibrary.bundled.get(), decoders = DecoderController(directory: nil)
        decoders.settings.meshPresets = MeshtasticPreset.allCases
        for decoder in decoders.selectionDecoders { XCTAssertNotNil(library.family(ofDecoder: decoder.id), decoder.id) }
        let ids = Set(decoders.selectionDecoders.map(\.id))
        for member in library.members {
            if let id = member.decoder { XCTAssertTrue(ids.contains(id), "\(member.id): \(id)") }
        }
        // Grouped for the menu: every decoder once.
        let groups = decoders.selectionDecoderGroups
        XCTAssertEqual(groups.flatMap(\.decoders).map(\.id).sorted(), decoders.selectionDecoders.map(\.id).sorted())
        XCTAssertEqual(groups.first { $0.decoders.contains { $0.id == APRSDecoder.id } }?.name, "Frequency shift keying (FSK)")
    }

    func testAPacketIsMeasuredThenConfirmedWithoutTryingEverything() async throws {
        // Off the middle of a wide box, as people draw them.
        let result = try run(input(packet(offset: 8_000, information: ">one"), rate: 60_000, center: 144.382e6, width: 44_000))
        let measured = try XCTUnwrap(result.measurement)
        XCTAssertEqual(measured.family, .frequencyShift)
        XCTAssertEqual(measured.carrierModulation, .fm)
        XCTAssertEqual(measured.orders, [2])
        XCTAssertEqual(try XCTUnwrap(measured.symbolRate).value, 1_200, accuracy: 12)
        XCTAssertEqual(result.confirmed, "APRS packet")
        XCTAssertEqual(result.attempts.map(\.id), [APRSDecoder.id])
        XCTAssertEqual(result.level, .confirmedProtocol)
        XCTAssertEqual(result.attempts.first?.lines.contains { $0.contains("N0CALL") }, true)
        XCTAssertFalse(result.canTryOthers)
    }

    func testNothingIsDemodulatedWhereThePolicyForbidsOrCannotTell() async throws {
        let samples = packet(offset: 0, information: ">one"), band = try XCTUnwrap(PrivacyPolicy.usDefault.blockedBands.first)
        for center in [(band.lowerHz + band.upperHz) / 2, nil] {
            let result = try run(input(samples, rate: 60_000, center: center, width: 20_000))
            guard case let .blocked(reasons) = result.stage else { return XCTFail("\(result.stage)") }
            XCTAssertFalse(reasons.isEmpty)
            XCTAssertNil(result.measurement)
            XCTAssertTrue(result.attempts.isEmpty && result.matches.isEmpty && !result.canTryOthers)
        }
    }

    func testTextWithoutAChecksumIsOnlyProbable() async throws {
        var iq = noise(8, rate: 4_000, level: 0.1)
        PSK31Modulator.add("the quick brown fox jumps over", to: &iq, sampleRate: 4_000, offsetHz: 100, startTime: 0.3) { _ in 0.3 }
        let result = try run(input(iq, rate: 4_000, center: 14.071e6, width: 600))
        XCTAssertEqual(result.measurement?.family, .phaseShift)
        XCTAssertEqual(result.attempts.first?.id, PSK31Decoder.id)
        XCTAssertEqual(result.attempts.first?.result, .unproven)
        XCTAssertNil(result.confirmed)
        XCTAssertEqual(result.level, .probableProtocol)
        XCTAssertTrue(result.headline.contains("no checksum"), result.headline)
        XCTAssertTrue(result.canTryOthers)
    }

    /// Two tones with a steady clock and no text in them, as from a system the app can't read.
    func testAnUnknownTwoToneSignalIsStillNamed() async throws {
        let rate = 8_000.0
        var iq = noise(12, rate: rate, level: 0.1), phase = 0.0, state: UInt32 = 0x1234_5678, symbol = -1, high = false
        for i in 0 ..< iq.count / 2 {
            let now = Int(Double(i) / rate * 75)
            if now != symbol {
                (state ^= state << 13, state ^= state >> 17, state ^= state << 5)
                (symbol, high) = (now, state & 1 == 1)
            }
            phase += 2 * .pi * (300 + (high ? 425 : -425)) / rate
            iq[2 * i] += Float(0.3 * cos(phase))
            iq[2 * i + 1] += Float(0.3 * sin(phase))
        }
        let result = try run(input(iq, rate: rate, center: 7.457e6, width: 3_000))
        XCTAssertEqual(result.headline, "2-tone FSK, 850 Hz shift, 75 baud. The exact system is unknown.")
        XCTAssertEqual(result.attempts.map(\.id), [RTTYDecoder.id, FSKDecoder.id], "\(result.attempts)")
        XCTAssertEqual(result.attempts.last?.text.hasPrefix("2-tone FSK, 850 Hz shift, 75 baud. No known pattern"), true, "\(result.attempts)")
        XCTAssertEqual(result.level, .modulation)
        XCTAssertNil(result.confirmed)
        // Its figures do fit radioteletype, which stays in the list with that remark.
        XCTAssertEqual(Set(result.probable.map(\.id)), ["rtty", "kw46"])
        XCTAssertTrue(result.untried.isEmpty)
    }

    func testAPatternInTheBitsNamesTheSystem() async throws {
        // 50 baud data on a 75 baud clock, as the fleet broadcast is sent.
        let rate = 8_000.0, sync = FSKModulator.fleetSync(count: 400)
        var iq = noise(20, rate: rate, level: 0.1), state: UInt32 = 0x1234_5678
        var bits: [Bool] = []
        for i in 0 ..< 1_000 {
            (state ^= state << 13, state ^= state >> 17, state ^= state << 5)
            let random = state & 1 == 1
            bits.append(i % 7 == 0 ? sync[i / 7] : random)
        }
        var clock: [Bool] = []
        for pair in 0 ..< 500 { clock += [bits[2 * pair], bits[2 * pair], bits[2 * pair + 1]] }
        FSKModulator.add(clock, to: &iq, sampleRate: rate, centerHz: 300, shiftHz: 850, baud: 75) { _, _ in 0.3 }
        let result = try run(input(iq, rate: rate, center: 7.457e6, width: 3_000))
        XCTAssertEqual(result.confirmed, "KW-46 fleet broadcast", "\(result.headline) \(result.attempts)")
        XCTAssertEqual(result.attempts.last?.id, FSKDecoder.id)

        // A speed and a shift that no protocol in the list has.
        var odd = noise(8, rate: rate, level: 0.1)
        FSKModulator.add(bits, to: &odd, sampleRate: rate, centerHz: 0, shiftHz: 600, baud: 120) { _, _ in 0.3 }
        let other = try run(input(odd, rate: rate, center: 7.457e6, width: 3_000))
        XCTAssertEqual(other.attempts.map(\.id), [FSKDecoder.id], "\(other.headline)")
        XCTAssertNil(other.confirmed)
        XCTAssertTrue(other.headline.hasSuffix("The exact system is unknown."), other.headline)
    }

    func testBalloonsAreConfirmedByKind() async throws {
        let rate = 60_000.0
        var vaisala = noise(3, rate: rate, level: 0.02), graw = vaisala
        let sonde = SondeModulator.RS41()
        for n in 0 ..< 3 { SondeModulator.add(sonde.bits(number: n), baud: 4_800, to: &vaisala, sampleRate: rate, start: Double(n) + 0.2, amplitude: 0.2, offsetHz: 0) }
        SondeModulator.add(SondeModulator.DFM().chips(frames: 13), baud: 2_500, to: &graw, sampleRate: rate, start: 0, amplitude: 0.2, offsetHz: 0)
        for (samples, name) in [(vaisala, "RS41 radiosonde"), (graw, "DFM radiosonde")] {
            let result = try run(input(samples, rate: rate, center: 403e6, width: 30_000))
            XCTAssertEqual(result.confirmed, name, result.headline)
            XCTAssertEqual(result.measurement?.family, .frequencyShift, result.headline)
        }
    }

    func testAnAircraftCallIsConfirmed() async throws {
        for both in [true, false] {
            var iq = noise(4, rate: 12_000, level: 0.02)
            SELCALModulator.add("AB-CD", to: &iq, sampleRate: 12_000, carrierHz: 0, startTime: 0.8, tone: 0.1, carrier: 0.3, bothSidebands: both)
            let result = try run(input(iq, rate: 12_000, center: both ? 128e6 : 8.891e6, width: 5_000))
            XCTAssertEqual(result.confirmed, "SELCAL", result.headline)
            XCTAssertEqual(result.confirmedFamily, .analog)
        }
    }

    func testAVoiceOnAMAndACarrierAreToldApart() async throws {
        let rate = 40_000.0
        func signal(depth: Double) -> [Float] {
            var iq = noise(2, rate: rate, level: 0.02)
            for i in 0 ..< iq.count / 2 {
                let t = Double(i) / rate, a = 0.2 * (1 + depth * (sin(2 * .pi * 430 * t) + sin(2 * .pi * 1_370 * t)) * sin(2 * .pi * 1.3 * t))
                iq[2 * i] += Float(a * cos(2 * .pi * 900 * t))
                iq[2 * i + 1] += Float(a * sin(2 * .pi * 900 * t))
            }
            return iq
        }
        let voice = try run(input(signal(depth: 0.4), rate: rate, center: 9.58e6, width: 14_000)).measurement
        XCTAssertEqual(voice?.family, .analog)
        XCTAssertEqual(voice?.carrierModulation, .am)
        let carrier = try run(input(signal(depth: 0), rate: rate, center: 9.58e6, width: 14_000))
        XCTAssertEqual(carrier.measurement?.family, .carrier)
        XCTAssertEqual(carrier.headline, "Unmodulated carrier. No protocol was found.")
        XCTAssertTrue(carrier.attempts.isEmpty)
    }

    func testNoiseIsLeftUndetermined() async throws {
        let result = try run(input(noise(1, rate: 20_000, level: 0.1), rate: 20_000, center: 30.5e6, width: 12_000))
        XCTAssertNil(result.measurement?.family)
        XCTAssertNil(result.confirmed)
        XCTAssertEqual(result.level, .unknown)
        XCTAssertEqual(result.headline, "The modulation could not be told.")
    }

    func testTheInspectorDecodesWhatItShowsAndForgetsItWhenTheBoxChanges() async throws {
        let station = StationController(), rate = 60_000.0, center = 145.05e6
        let samples = packet(offset: 0, information: "hello")
        let region = WaterfallRegion(channel: 0, frequency: (center - 15_000) ... (center + 15_000), lines: 0 ... 59, time: 0 ... 1.6,
                                     samples: 0 ..< samples.count / 2, sampleRate: rate)
        let box = ExtractedRegion(region: region, samples: samples, sampleRate: rate, centerFrequency: center, centerKnown: true, bandwidth: 30_000)
        let inspector = InspectorController(id: 60, station: station, region: region)
        await inspector.load(box)
        await inspector.decode()
        XCTAssertEqual(inspector.decoding.stage, .done)
        XCTAssertEqual(inspector.decoding.confirmed, "Packet radio (AX.25)")
        // Nothing went to the Decoders window.
        XCTAssertTrue(station.decoders.entries.isEmpty)
        // A narrower part is another signal until it is decoded again.
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9))))
        XCTAssertEqual(inspector.decoding, SignalDecode())
        // Stopped while it runs.
        let running = Task { await inspector.decode() }
        while !inspector.decoding.isRunning { await Task.yield() }
        inspector.stopDecoding()
        await running.value
        XCTAssertFalse(inspector.decoding.isRunning)
    }
}
#endif
