// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class APRSTests: XCTestCase {
    private let rate = 48_000.0, channel = 144.39e6

    /// Gaussian noise with a power of 1 in 12.5 kHz.
    private func noise(_ seconds: Double, seed: UInt64 = 5) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        let sigma = (rate / 12_500 / 2).squareRoot()
        return (0 ..< Int(seconds * rate)).flatMap { _ -> [Float] in
            let r = sigma * (-2 * log(max(uniform(), 1e-300))).squareRoot(), angle = 2 * Double.pi * uniform()
            return [Float(r * cos(angle)), Float(r * sin(angle))]
        }
    }

    private func frame(_ text: String, from: String = "N0CALL", ssid: Int = 9, path: [AX25Address] = [AX25Address(callsign: "WIDE1", ssid: 1)]) -> AX25Frame {
        AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: from, ssid: ssid), path: path, information: Array(text.utf8))
    }

    private func decode(_ iq: [Float], half: Double = 7_500, at hz: Double? = nil) -> DecodeOutcome {
        let hz = hz ?? channel
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: hz, startIndex: 0)
        return DecoderRegistry(decoders: [APRSDecoder()]).run("aprs", on: DecoderInput(block: block, lowerHz: hz - half, upperHz: hz + half))
    }

    private func level(_ snrDB: Double) -> Double { pow(10, snrDB / 20) }

    // MARK: Frames

    func testFrame() throws {
        let path = [AX25Address(callsign: "N0RPT", ssid: 3, repeated: true), AX25Address(callsign: "WIDE2", ssid: 1)]
        let sent = frame(">hello", path: path)
        let read = try XCTUnwrap(AX25Frame(bytes: sent.bytes))
        XCTAssertEqual(read, sent)
        XCTAssertEqual(read.source.text, "N0CALL-9")
        XCTAssertEqual(read.path.map(\.text), ["N0RPT-3", "WIDE2-1"])
        XCTAssertEqual(read.path.map(\.repeated), [true, false])
        // The check value of CRC-16/X.25.
        XCTAssertEqual(AX25Frame.check(Array("123456789".utf8)), 0x906E)
        var broken = sent.bytes
        broken[8] = 0x02
        XCTAssertNil(AX25Frame(bytes: broken))
        XCTAssertNil(AX25Frame(bytes: Array(sent.bytes.prefix(10))))
        XCTAssertNil(AX25Frame(bytes: []))
    }

    func testLineBits() throws {
        // Many ones in a row must be stuffed, and come out again.
        let sent = AX25Frame(destination: AX25Address(callsign: "APZ001"), source: AX25Address(callsign: "N0CALL"), information: [0xFF, 0xFF, 0x7E, 0x00, 0xFF])
        var reader = HDLCReader(), found: [AX25Frame] = []
        let bits = APRSModulator.lineBits(sent, flags: 2)
        for bit in bits + bits {
            if let (frame, _) = reader.next(bit) { found.append(frame) }
        }
        XCTAssertEqual(found, [sent, sent])
        var wrong = bits
        wrong[60].toggle()
        reader = HDLCReader()
        XCTAssertFalse(wrong.contains { reader.next($0) != nil })
    }

    // MARK: Signals

    func testStrongSignals() throws {
        // Off tune, with and without raised high tones, one after the other.
        var iq = noise(3.4)
        let first = frame("!4903.50N/07201.75W>first"), second = frame(">second", from: "W1AW", ssid: 0)
        APRSModulator.add(first, to: &iq, sampleRate: rate, offsetHz: 1_500, startTime: 0.3, deviation: 2_500, twist: 1.8) { _ in level(25) }
        APRSModulator.add(second, to: &iq, sampleRate: rate, offsetHz: -1_200, startTime: 1.9, deviation: 3_500) { _ in level(15) }
        let found = decode(iq).messages
        XCTAssertEqual(found.map(\.text), ["N0CALL-9: car, 49.0583° N, 72.0292° W, \"first\"", "W1AW: status: \"second\""])
        XCTAssertEqual(found.first?.fields["raw"], first.bytes.map { String(format: "%02X", $0) }.joined())
        XCTAssertEqual(try XCTUnwrap(found.first?.timeOffset), 0.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(found.last?.snrDB), 15, accuracy: 1.5)
        XCTAssertNil(found.first?.fields["weak"])
    }

    /// Packet radio that is not APRS: two stations connected to each other, and a node's own protocol.
    func testOrdinaryPackets() throws {
        let plain = frame("").bytes.dropLast(2)
        func made(_ rest: [UInt8]) throws -> AX25Frame { try XCTUnwrap(AX25Frame(bytes: Array(plain) + rest)) }
        let sent = [try made([0x3F]), try made([0x00, 0xF0] + Array("Welcome to the node\r".utf8)), try made([0x31]), try made([0x22, 0xCF] + Array("route".utf8))]
        for db in [12.0, 1] {
            var iq = noise(4.6)
            for (i, one) in sent.enumerated() {
                APRSModulator.add(one, to: &iq, sampleRate: rate, offsetHz: 70, startTime: 0.1 + 1.1 * Double(i), deviation: 3_000) { _ in level(db) }
            }
            let found = decode(iq).messages
            XCTAssertEqual(found.map(\.text), ["N0CALL-9 to APZ001: connect", "N0CALL-9 to APZ001: \"Welcome to the node\"",
                                               "N0CALL-9 to APZ001: ready", "N0CALL-9 to APZ001: \"route\""], "\(db) dB")
            // Each is its own packet, so none is hidden as a repeat of another.
            XCTAssertEqual(Set(found.compactMap { APRSDecoder.identity($0.fields) }).count, 4)
        }
    }

    func testWeakSignals() {
        // 3 dB in 12.5 kHz: far below where an FM receiver's audio is any use.
        var read = 0
        for seed in 1 ... 5 {
            var iq = noise(1.6, seed: UInt64(seed))
            APRSModulator.add(frame(">weak \(seed)"), to: &iq, sampleRate: rate, offsetHz: 300, startTime: 0.3) { _ in level(3) }
            let found = decode(iq).messages
            if found.map(\.text) == ["N0CALL-9: status: \"weak \(seed)\""], found[0].fields["weak"] == "true" { read += 1 } else { XCTAssertEqual(found.count, 0) }
        }
        XCTAssertGreaterThanOrEqual(read, 4)
    }

    func testTonesThatAreOff() {
        var read = 0
        for seed in 1 ... 4 {
            var iq = noise(1.6, seed: UInt64(seed))
            APRSModulator.add(frame(">tones \(seed)"), to: &iq, sampleRate: rate, offsetHz: -300, startTime: 0.3, tones: (1_200, 2_222)) { _ in level(6) }
            read += decode(iq).messages.count
        }
        XCTAssertGreaterThanOrEqual(read, 3)
    }

    func testV23TonesAndWideDeviation() {
        // Some modems send 1300 and 2100 Hz, and some stations deviate 5 kHz.
        var read = 0
        for seed in 1 ... 4 {
            var iq = noise(1.6, seed: UInt64(seed))
            APRSModulator.add(frame(">other tones \(seed)"), to: &iq, sampleRate: rate, offsetHz: 900, startTime: 0.3, deviation: 5_000, tones: (1_300, 2_100)) { _ in level(1) }
            let found = decode(iq).messages.map(\.text)
            if found == ["N0CALL-9: status: \"other tones \(seed)\""] { read += 1 } else { XCTAssertEqual(found, []) }
        }
        XCTAssertGreaterThanOrEqual(read, 3)
    }

    func testUnsteadyCarrier() {
        // A transmitter that hums at 60 Hz and swings as it starts.
        var read = 0
        for seed in 1 ... 4 {
            var iq = [Float](repeating: 0, count: 2 * Int(1.6 * rate))
            APRSModulator.add(frame(">swinging \(seed)"), to: &iq, sampleRate: rate, offsetHz: 0, startTime: 0.3, deviation: 5_000) { _ in level(2) }
            for n in 0 ..< iq.count / 2 {
                let t = Double(n) / rate - 0.3
                let settling: Double = t > 0 ? 8 * exp(-t / 0.03) * cos(2 * Double.pi * 40 * t) : 0
                let turn: Double = settling + 1.5 * sin(2 * Double.pi * 60 * t) + 2 * sin(2 * Double.pi * 23 * t)
                let c = Float(cos(turn)), s = Float(sin(turn)), re = iq[2 * n], im = iq[2 * n + 1]
                iq[2 * n] = re * c - im * s
                iq[2 * n + 1] = re * s + im * c
            }
            iq = zip(iq, noise(1.6, seed: UInt64(seed))).map { $0 + $1 }
            let found = decode(iq).messages.map(\.text)
            if found == ["N0CALL-9: status: \"swinging \(seed)\""] { read += 1 } else { XCTAssertEqual(found, []) }
        }
        XCTAssertGreaterThanOrEqual(read, 3)
    }

    func testRepairsNeedTwoReadings() {
        // Many tries at wrong bits can pass the check by chance, but not twice from different readings.
        var repairs = Repairs()
        let one: [UInt8] = [0, 1, 1, 0, 1], same: [UInt8] = [1, 0, 0, 1, 0], other: [UInt8] = [0, 1, 0, 0, 1]
        XCTAssertFalse(repairs.confirm(frame(">a"), readFrom: one))
        XCTAssertFalse(repairs.confirm(frame(">a"), readFrom: same), "the same bits, sent as the other tones")
        XCTAssertFalse(repairs.confirm(frame(">b"), readFrom: other))
        XCTAssertTrue(repairs.confirm(frame(">a"), readFrom: other))
    }

    func testBoxes() {
        // A box that holds nothing but the packet, and one that is much too wide.
        let sent = frame(">box")
        var tight = noise(0.9)
        APRSModulator.add(sent, to: &tight, sampleRate: rate, offsetHz: 0, startTime: 0, flags: 40) { _ in level(8) }
        XCTAssertEqual(decode(tight).messages.count, 1)
        var wide = noise(1.6)
        APRSModulator.add(sent, to: &wide, sampleRate: rate, offsetHz: 12_000, startTime: 0.3) { _ in level(20) }
        XCTAssertEqual(decode(wide, half: 20_000).messages.count, 1)
        XCTAssertEqual(decode([]).messages.count, 0)
        XCTAssertEqual(decode(noise(0.01)).messages.count, 0)
    }

    func testOnlyInTheAmateurBands() {
        guard case .blocked = decode(noise(0.1), at: 155e6) else { return XCTFail("ran outside the amateur bands") }
    }

    func testSilentOnOtherSignals() {
        let seconds = 2.5
        func fm(_ audio: (Double) -> Double) -> [Float] {
            var phase = 0.0, out: [Float] = []
            for n in 0 ..< Int(seconds * rate) {
                phase += 2 * Double.pi * 3_000 * audio(Double(n) / rate) / rate
                out.append(Float(10 * cos(phase)))
                out.append(Float(10 * sin(phase)))
            }
            return out
        }
        func mixed(_ iq: [Float]) -> [Float] { zip(iq, noise(seconds)).map { $0 + $1 } }
        var others: [String: [Float]] = ["noise": noise(seconds)]
        func voice(_ t: Double) -> Double {
            let pitch: Double = 2 * Double.pi * (120 + 30 * sin(3 * t)) * t
            let formant: Double = 700 + 400 * sin(8 * t)
            var sum = 0.0
            for h in 1 ... 16 {
                let away: Double = (Double(h) * 120 - formant) / 300
                sum += sin(Double(h) * pitch) * exp(-away * away)
            }
            let loudness: Double = max(0, sin(2 * Double.pi * 3 * t))
            return loudness * sum / 2
        }
        func tone(_ low: Bool, _ t: Double) -> Double {
            let hertz: Double = low ? 1_200 : 2_200
            return sin(2 * Double.pi * hertz * t)
        }
        others["voice"] = mixed(fm(voice))
        // Flags, but no packet; and the two tones at random.
        others["flags"] = mixed(fm { (t: Double) -> Double in tone(Int(t * 1_200) % 8 < 7, t) })
        others["random tones"] = mixed(fm { (t: Double) -> Double in
            let mix: Int = Int(t * 1_200) &* 2_654_435_761
            return tone((mix >> 13) & 1 == 0, t)
        })
        var picture = noise(seconds)
        let size = SSTVModulator.size(of: "Robot 36") ?? (320, 240)
        let gray = DecodedPicture(width: size.width, height: size.height, rgb: Data(repeating: 120, count: 3 * size.width * size.height), rows: size.height, isFinished: true)
        SSTVModulator.add(gray, mode: "Robot 36", to: &picture, sampleRate: rate, offsetHz: 0, path: .fm(deviation: 3_000), startTime: 0.2) { _ in 10 }
        others["SSTV"] = picture
        for (name, iq) in others { XCTAssertEqual(decode(iq).messages.map(\.text), [], name) }
    }

    // MARK: What packets say

    private func report(_ text: String, to: String = "APRS") -> APRSReport { APRSReport(information: Array(text.utf8), destination: to) }

    func testPositions() throws {
        // Examples from the APRS Protocol Reference.
        let plain = report("!4903.50N/07201.75W-Test 001234")
        XCTAssertEqual(try XCTUnwrap(plain.position?.latitude), 49.05833, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(plain.position?.longitude), -72.02917, accuracy: 1e-5)
        XCTAssertEqual(plain.summary, "house, 49.0583° N, 72.0292° W, \"Test 001234\"")
        let vague = report("!49  .  N/072  .  W-")
        XCTAssertEqual(vague.position?.hiddenDigits, 4)
        XCTAssertTrue(vague.summary.contains("about 49.5° N"))
        let moving = report("@092345z4903.50N/07201.75W>088/036")
        XCTAssertEqual(moving.course, 88)
        XCTAssertEqual(moving.speedKnots, 36)
        XCTAssertEqual(report("/092345z4903.50N/07201.75W>Test1234/A=001234").altitudeFeet, 1_234)
        let packed = report("=/5L!!<*e7>7P[")
        XCTAssertEqual(try XCTUnwrap(packed.position?.latitude), 49.5, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(packed.position?.longitude), -72.75, accuracy: 1e-4)
        XCTAssertEqual(packed.course, 88)
        XCTAssertEqual(try XCTUnwrap(packed.speedKnots), 36.2, accuracy: 0.1)
        let radio = report("`(_fn\"Oj/", to: "S32U6T")
        XCTAssertEqual(try XCTUnwrap(radio.position?.latitude), 33.42733, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(radio.position?.longitude), -12.129, accuracy: 1e-5)
        XCTAssertEqual(radio.course, 251)
        XCTAssertEqual(radio.speedKnots, 20)
        XCTAssertEqual(try XCTUnwrap(report("$GPRMC,063909,A,3349.4302,N,11700.3721,W,43.022,89.3,291099,13.6,E*52").position?.latitude), 33.82384, accuracy: 1e-5)
        // Impossible places are not shown.
        XCTAssertNil(report("!9903.50N/07201.75W-").position)
        XCTAssertNil(report("!4963.50N/07201.75W-").position)
        XCTAssertNil(report("$GPRMC,063909,A,3349.4302,N,11700.3721,W,43.022,89.3,291099,13.6,E*53").position)
    }

    func testMicEText() {
        func radio(_ text: [UInt8]) -> APRSReport { APRSReport(information: Array("`(_fn\"Oj/".utf8) + text, destination: "S32U6T") }
        func radio(_ text: String) -> APRSReport { radio(Array(text.utf8)) }
        // 61 m, the example in the APRS Protocol Reference.
        let high = radio("]\"4T}on the road=")
        XCTAssertEqual(high.altitudeFeet, 200)
        XCTAssertEqual(high.text, "on the road")
        // A garbled altitude gives no height, and nothing odd to read.
        for byte: UInt8 in [0x80, 0xA2, 0xFF, 0x1C] {
            let garbled = radio([0x5D, byte] + Array("xt}=".utf8))
            XCTAssertNil(garbled.altitudeFeet)
            XCTAssertEqual(garbled.text, "")
            XCTAssertNotNil(garbled.position)
        }
        // The radio's make is left out where it is known; other endings stay.
        XCTAssertEqual(radio("`\"4T}hello_4").text, "hello")
        XCTAssertEqual(radio("'hello|3").text, "hello")
        XCTAssertEqual(radio(">hello^").text, "hello")
        XCTAssertEqual(radio("`1+1=").text, "1+1=")
        XCTAssertEqual(radio("`is {a}").text, "is {a}")
        XCTAssertEqual(radio("`ab }cd").text, "ab }cd")
        XCTAssertEqual(radio("]\"4T}=\r").altitudeFeet, 200)
        XCTAssertEqual(radio("]\"4T}=\r").text, "")
        XCTAssertEqual(radio("`hello_4\r\n").text, "hello")
        for short in ["", "\r", "]\r", "]", "]=", "`_", "`_4", "'|3"] { XCTAssertNotNil(radio(short).position) }
        XCTAssertEqual(APRSReport(information: Array(">caf".utf8) + [0xE9] + Array(" open".utf8), destination: "APRS").text, "caf open")
    }

    func testStationEquipment() {
        // The example in the APRS Protocol Reference.
        let east = report("!4903.50N/07201.75W#PHG5132")
        XCTAssertEqual(east.summary, "repeater of packets, 49.0583° N, 72.0292° W, PHG5132: 25 W, antenna 20 ft above average terrain, 3 dB gain toward 90°")
        XCTAssertEqual(east.text, "")
        let around = report("!4903.50N/07201.75W#PHG7100near the lake")
        XCTAssertEqual(around.equipment?.text, "49 W, antenna 20 ft above average terrain, 0 dB gain in all directions")
        XCTAssertEqual(around.text, "near the lake")
        let rated = report("!4903.50N/07201.75W#PHG71304/up")
        XCTAssertEqual(rated.equipment?.code, "PHG71304/")
        XCTAssertEqual(rated.text, "up")
        XCTAssertEqual(report("!4903.50N/07201.75W#PHG5:32").equipment?.antennaFeet, 10_240)
        // The app's words are marked, so a list can show them in another style.
        let sent = frame("!4903.50N/07201.75W#PHG7100near the lake", path: [])
        let shown = APRSDecoder.describe(ReceivedFrame(frame: sent, samples: 0 ..< 1, weak: false))
        XCTAssertTrue(shown.text.hasSuffix("PHG7100: 49 W, antenna 20 ft above average terrain, 0 dB gain in all directions, \"near the lake\""), shown.text)
        XCTAssertEqual(shown.fields[DecodedMessage.explanationField], around.equipment?.text)
        // What is no such code stays in the comment.
        for odd in ["PHG", "PHG51", "PHG5139", "PHGx132", "see PHG5132"] {
            XCTAssertNil(report("!4903.50N/07201.75W#" + odd).equipment)
            XCTAssertEqual(report("!4903.50N/07201.75W#" + odd).text, odd)
        }
    }

    func testWhoRepeatedIt() {
        func describe(_ path: [(String, Bool)]) -> (text: String, fields: [String: String]) {
            let hops = path.map { AX25Address(callsign: $0.0, ssid: 0, repeated: $0.1) }
            return APRSDecoder.describe(ReceivedFrame(frame: frame(">hi", path: hops), samples: 0 ..< 1, weak: false))
        }
        let named = describe([("N0RPT", true), ("WIDE1", true), ("N1RPT", true), ("WIDE2", true)])
        XCTAssertTrue(named.text.hasSuffix("(repeated by N1RPT)"), named.text)
        XCTAssertEqual(named.fields["heardFrom"], "N1RPT")
        XCTAssertEqual(named.fields["path"], "N0RPT*,WIDE1*,N1RPT*,WIDE2*")
        for shared in ["WIDE2", "WIDE", "RELAY", "TRACE3", "MD2"] {
            let unnamed = describe([(shared, true), ("N0RPT", false)])
            XCTAssertTrue(unnamed.text.hasSuffix("(repeated, station not named)"), unnamed.text)
            XCTAssertNil(unnamed.fields["heardFrom"])
        }
        XCTAssertFalse(describe([("WIDE1", false)]).text.contains("repeated"))
        XCTAssertFalse(APRSDecoder.isShared("N0RPT"))
        XCTAssertFalse(APRSDecoder.isShared("HILLTOP"))
    }

    func testOtherReports() {
        let weather = report("!4903.50N/07201.75W_220/004g005t077r000p000P000h50b09900wRSW")
        XCTAssertEqual(weather.kind, .weather)
        XCTAssertEqual(weather.weather?.temperature, 77)
        XCTAssertEqual(weather.weather?.pressure, 990)
        XCTAssertNil(weather.course)
        XCTAssertEqual(report(":WU2Z     :Testing{003").summary, "message to WU2Z: \"Testing\"")
        XCTAssertEqual(report(":WU2Z     :ack003").summary, "message 003 received, to WU2Z")
        XCTAssertEqual(report(":BLN3     :Snow expected").kind, .bulletin)
        let object = report(";LEADER   _092345z4903.50N/07201.75W>088/036")
        XCTAssertTrue(object.isRemoved)
        XCTAssertEqual(object.name, "LEADER")
        XCTAssertEqual(report(")AID #2!4903.50N/07201.75WA").name, "AID #2")
        XCTAssertEqual(report("}N0CALL>APRS,TCPIP:!4903.50N/07201.75W-hi").original, "N0CALL")
        XCTAssertEqual(report("two\r\nlines\u{7}").text, "two lines")
        // Nothing may crash on broken text.
        var state: UInt64 = 99
        for _ in 0 ..< 5_000 {
            var bytes: [UInt8] = [Array("!=/@`';):>_T$}<?".utf8)[Int(state >> 20) % 16]]
            for _ in 0 ..< Int(state >> 30) % 40 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                bytes.append(UInt8(truncatingIfNeeded: state >> 40) & (state >> 60 == 0 ? 0xFF : 0x7F))
            }
            state = state &* 6_364_136_223_846_793_005 &+ 1
            _ = APRSReport(information: bytes, destination: "S32U6T").summary
        }
    }
}
