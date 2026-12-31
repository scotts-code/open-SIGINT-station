// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
@testable import SIGINTFreeDV
import XCTest

final class FreeDVTests: XCTestCase {
    /// A made-up signal (Resources/README.md), moved by `shift` Hz, mirrored to
    /// the lower side, in noise `snr` dB below it in 3 kHz.
    private func signal(_ name: String, shift: Double = 0, mirrored: Bool = false, snr: Double? = 20, pause: Double = 1) throws -> [Float] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "s8", subdirectory: "Resources"))
        let bytes = try Data(contentsOf: url).map { Float(Int8(bitPattern: $0)) / 64 }
        let quiet = [Float](repeating: 0, count: 2 * Int(pause * FreeDVDecoder.inputRate))
        var iq = quiet + bytes + quiet
        for k in 0 ..< iq.count / 2 {
            let i = iq[2 * k], q = iq[2 * k + 1], a = 2 * Double.pi * shift * Double(k) / FreeDVDecoder.inputRate
            let c = Float(cos(a)), s = Float(sin(a))
            iq[2 * k] = i * c - q * s
            iq[2 * k + 1] = (i * s + q * c) * (mirrored ? -1 : 1)
        }
        guard let snr else { return iq }
        let power = bytes.reduce(0.0) { $0 + Double($1 * $1) } / Double(bytes.count / 2)
        addNoise(&iq, power: power / pow(10, snr / 10) * FreeDVDecoder.inputRate / 3_000)
        return iq
    }

    private func addNoise(_ iq: inout [Float], power: Double) {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func uniform() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return (Double(state >> 11) + 1) / 9_007_199_254_740_993
        }
        for k in 0 ..< iq.count / 2 {
            let r = (-power * log(uniform())).squareRoot(), a = 2 * Double.pi * uniform()
            iq[2 * k] += Float(r * cos(a))
            iq[2 * k + 1] += Float(r * sin(a))
        }
    }

    private struct Heard {
        var speech: [Float] = []
        var transmissions: [FreeDVTransmission] = []
        var statuses: [FreeDVStatus] = []
        var ended: [FreeDVTransmission] { transmissions.filter { $0.length != nil } }
    }

    private func decode(_ iq: [Float], dialHz: Double = 14.236e6) throws -> Heard {
        let decoder = try XCTUnwrap(FreeDVDecoder(dialHz: dialHz))
        var heard = Heard()
        // Uneven pieces, as they come from a receiver.
        var at = 0, size = 1_234
        while at < iq.count / 2 {
            let end = min(at + size, iq.count / 2)
            let output = decoder.process(Array(iq[2 * at ..< 2 * end]))
            heard.speech += output.speech
            heard.transmissions += output.transmissions
            heard.statuses.append(decoder.status)
            at = end
            size = size == 1_234 ? 777 : 1_234
        }
        return heard
    }

    private func level(_ speech: [Float]) -> Double {
        (speech.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(speech.count, 1))).squareRoot()
    }

    func testV2GivesSpeechAndTheCallSign() throws {
        let heard = try decode(signal("rade-v2"))
        XCTAssertGreaterThan(Double(heard.speech.count) / FreeDVDecoder.speechRate, 9)
        XCTAssertGreaterThan(level(heard.speech), 0.01)
        XCTAssertEqual(heard.transmissions.first?.callSign, "N0CALL")
        XCTAssertNil(heard.transmissions.first?.length, "told as soon as it is known")
        XCTAssertEqual(heard.ended.count, 1)
        let end = try XCTUnwrap(heard.ended.first)
        XCTAssertEqual(end.version, .v2)
        XCTAssertEqual(end.callSign, "N0CALL")
        XCTAssertEqual(end.length ?? 0, 10.5, accuracy: 1.5)
        XCTAssertEqual(end.centerHz, 1_500, accuracy: 30)
        XCTAssertEqual(end.snrDB, 20, accuracy: 8)
        XCTAssertTrue(heard.statuses.contains { $0.version == .v2 && $0.callSign == "N0CALL" })
        XCTAssertEqual(heard.statuses.last, FreeDVStatus(), "nothing left on screen after the end")
    }

    /// A click on the middle of the signal puts it at 0 Hz, not at 1500 Hz.
    func testV2IsFoundWhereverThePersonClicked() throws {
        for shift in [-1_500.0, -230, 100, 640] {
            let heard = try decode(signal("rade-v2", shift: shift, snr: 10))
            let end = try XCTUnwrap(heard.ended.last, "\(shift) Hz")
            XCTAssertEqual(end.callSign, "N0CALL", "\(shift) Hz")
            XCTAssertEqual(end.centerHz, 1_500 + shift, accuracy: 30)
            XCTAssertGreaterThan(Double(heard.speech.count) / FreeDVDecoder.speechRate, 7)
        }
    }

    func testV1IsReadOnTheSideItsBandUses() throws {
        XCTAssertTrue(FreeDVDecoder.usesLowerSideband(7.177e6))
        XCTAssertFalse(FreeDVDecoder.usesLowerSideband(5.4035e6))
        for (dial, mirrored, shift) in [(14.236e6, false, 0.0), (7.177e6, true, -300)] {
            let heard = try decode(signal("rade-v1", shift: shift, mirrored: mirrored, snr: 10), dialHz: dial)
            let end = try XCTUnwrap(heard.ended.last, "\(dial)")
            XCTAssertEqual(end.version, .v1)
            XCTAssertNil(end.callSign)
            XCTAssertEqual(end.centerHz, (mirrored ? -1 : 1) * (1_500 + shift), accuracy: 40)
            XCTAssertGreaterThan(Double(heard.speech.count) / FreeDVDecoder.speechRate, 3)
        }
    }

    func testNoiseAndACarrierGiveNothing() throws {
        var noise = [Float](repeating: 0, count: 2 * 20 * 8_000)
        addNoise(&noise, power: 1)
        for k in noise.count / 4 ..< noise.count / 2 {
            noise[2 * k] += Float(3 * cos(2 * Double.pi * 1_100 * Double(k) / 8_000))
            noise[2 * k + 1] += Float(3 * sin(2 * Double.pi * 1_100 * Double(k) / 8_000))
        }
        let heard = try decode(noise)
        XCTAssertTrue(heard.speech.isEmpty)
        XCTAssertTrue(heard.transmissions.isEmpty)
    }

    /// Broken samples (a driver fault) must not crash it or stay in it.
    func testBadSamplesDoNoLastingHarm() throws {
        var bad = [Float](repeating: .nan, count: 2 * 4_000)
        bad += [Float](repeating: .greatestFiniteMagnitude, count: 2 * 4_000)
        let heard = try decode(bad + signal("rade-v2", shift: 300))
        XCTAssertEqual(heard.ended.last?.callSign, "N0CALL")
        XCTAssertTrue(heard.speech.allSatisfy(\.isFinite))
    }

    func testDamagedModelsAreRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("freedv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(FreeDVModels(folder: folder), "missing")
        for name in ["rade-v1", "rade-v2", "rade-v2-sync", "fargan"] {
            let url = folder.appendingPathComponent(name + ".weights")
            try Data(repeating: 0x41, count: 5_000).write(to: url)
        }
        XCTAssertNil(FreeDVModels(folder: folder), "not models at all")
    }

    func testThePrivacyPolicyCanRefuseIt() {
        let policy = PrivacyPolicy.usDefault
        guard case .allowed = policy.check(FreeDVDecoder.descriptor, lowerHz: 14.233e6, upperHz: 14.239e6) else {
            return XCTFail("20 m is open")
        }
        guard case .blocked = policy.check(FreeDVDecoder.descriptor, lowerHz: 880e6, upperHz: 880.006e6) else {
            return XCTFail("cellular phones are private")
        }
    }
}
