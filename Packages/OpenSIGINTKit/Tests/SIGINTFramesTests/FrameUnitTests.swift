// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
@testable import SIGINTFrames

final class FrameUnitTests: XCTestCase {
    func bits(_ s: String) -> [Bool] { s.map { $0 == "1" } }

    func testLineSteps() {
        XCTAssertEqual(LineDecoder.run([.manchester(ieee: true)], on: bits("01101001")).bits.bitString, "1001")
        XCTAssertEqual(LineDecoder.run([.manchester(ieee: false)], on: bits("01101001")).bits.bitString, "0110")
        let shifted = LineDecoder.run([.manchester(ieee: true)], on: bits("1" + "0110"))
        XCTAssertEqual(shifted.bits.bitString, "10", "picks the alignment without invalid pairs")
        XCTAssertEqual(shifted.codeErrors, 0)
        XCTAssertEqual(LineDecoder.run([.manchester(ieee: true)], on: bits("0111")).codeErrors, 1)
        XCTAssertEqual(LineDecoder.run([.pwm], on: bits("1110" + "1000" + "1110" + "1")).bits.bitString, "1010",
                       "the last bit lost its trailing off chips")
        XCTAssertEqual(LineDecoder.run([.differential], on: bits("0110")).bits.bitString, "0101")
        XCTAssertEqual(LineDecoder.run([.invert], on: bits("0110")).bits.bitString, "1001")
        XCTAssertEqual(LineDecoder.run([.lsbFirst], on: bits("10000000" + "110")).bits.bitString, "00000001" + "011")
        XCTAssertEqual(LineDecoder.run([.startAt(pattern: "0x2D")], on: bits("1010" + "00101101" + "11")).bits.bitString, "00101101" + "11")
        XCTAssertEqual(LineDecoder.run([.startAfter(pattern: "101101")], on: bits("1010" + "00101101" + "11")).bits.bitString, "11")
        let missing = LineDecoder.run([.startAt(pattern: "1111")], on: bits("1010"))
        XCTAssertTrue(missing.patternMissing)
        XCTAssertEqual(missing.bits, [])
        XCTAssertNil(LineStep.bits(fromPattern: "xyz"))
        XCTAssertEqual(LineStep.bits(fromPattern: "a"), bits("1010"))
    }

    func testStepsRoundTripAsJSON() throws {
        let steps: [LineStep] = [.invert, .manchester(ieee: false), .pwm, .differential, .lsbFirst, .startAt(pattern: "2dd4"), .startAfter(pattern: "01")]
        let data = try JSONEncoder().encode(BitsSettings(steps: steps))
        XCTAssertEqual(try JSONDecoder().decode(BitsSettings.self, from: data).steps, steps)
    }

    func testPackingAndPreamble() {
        XCTAssertEqual(bits("101").packedBytes, [0xA0])
        XCTAssertEqual(bits("1111000011").hexString, "f0c0")
        XCTAssertEqual(FrameStructure.preambleLength(bits("10101010" + "0011")), 8)
        XCTAssertEqual(FrameStructure.preambleLength(bits("1010" + "0011")), 0)
    }

    func testCRCSearchLuckAndChecks() {
        let payloads: [[UInt8]] = [[1, 2, 3, 4], [9, 8, 7, 6], [0xAA, 0x55, 0, 1]]
        let messages: [[Bool]] = payloads.map { p in
            var out: [Bool] = []
            for b in p { for i in 0..<8 { out.append((b >> UInt8(7 - i)) & 1 == 1) } }
            return out + CRCParameters.crc16CMS.bits(of: CRCParameters.crc16CMS.compute(p))
        }
        let matches = CRCSearch.search(messages)
        let best = matches.first
        XCTAssertEqual(best?.parameters, .crc16CMS)
        XCTAssertEqual(best?.dataStart, 0)
        XCTAssertEqual(best?.distinctMessages, 3)
        XCTAssertLessThan(best?.chanceOfLuck ?? 1, 1e-10)
        XCTAssertFalse(CRCSearch.check(.crc16CMS, bits: Array(messages[0].dropLast()), dataStart: 0))
    }

    func testExportNeedsSavingOnAndWritesTheHeader() throws {
        let frames = [FrameMessage(index: 0, start: 100, end: 200, chipCount: 12, bits: bits("101100111"), codeErrors: 2)]
        XCTAssertThrowsError(try FrameExport.csv(frames, sampleRate: 1_000, saving: BitsSaving())) { error in
            XCTAssertEqual(error as? FrameExport.ExportError, .savingOff)
        }
        XCTAssertThrowsError(try FrameExport.pcap(frames, sampleRate: 1_000, startTime: 0, centerFrequency: 433.92e6, symbolRate: 4_000,
                                                  modulation: .ook, saving: BitsSaving()))
        XCTAssertFalse(BitsSaving().enabled, "off by default")
        XCTAssertTrue(BitsSaving.warning.contains("433.92"))

        let csv = try FrameExport.csv(frames, sampleRate: 1_000, saving: BitsSaving(enabled: true))
        XCTAssertEqual(csv.split(separator: "\n").last, "0,0.100000,0.100000,12,9,2,b380,101100111")

        let data = try FrameExport.pcap(frames, sampleRate: 1_000, startTime: 1_767_225_600, centerFrequency: 433.92e6, symbolRate: 4_000,
                                        modulation: .ook, saving: BitsSaving(enabled: true))
        let bytes = [UInt8](data)
        let packet = Array(bytes[(24 + 16)...])
        XCTAssertEqual(UInt32(bytes[20]) | UInt32(bytes[21]) << 8, 147, "link type USER0")
        XCTAssertEqual(Array(packet[0..<4]), Array("OSSB".utf8))
        XCTAssertEqual(packet[4], 1)
        XCTAssertEqual(packet[5], 1, "OOK")
        XCTAssertEqual(Int(packet[6]) | Int(packet[7]) << 8, FrameExport.headerLength)
        let center = packet[8..<16].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        XCTAssertEqual(Double(bitPattern: center), 433.92e6)
        XCTAssertEqual(Int(packet[20]) | Int(packet[21]) << 8, 9, "bit count")
        XCTAssertEqual(Int(packet[28]), 2, "code errors")
        XCTAssertEqual(Array(packet[32...]), [0xB3, 0x80])
        let seconds = UInt32(bytes[24]) | UInt32(bytes[25]) << 8 | UInt32(bytes[26]) << 16 | UInt32(bytes[27]) << 24
        let micros = UInt32(bytes[28]) | UInt32(bytes[29]) << 8 | UInt32(bytes[30]) << 16 | UInt32(bytes[31]) << 24
        XCTAssertEqual(seconds, 1_767_225_600)
        XCTAssertEqual(micros, 100_000)
    }

    func testTracesOfAToneAndBurstFinding() {
        let rate = 100_000.0
        var samples = [Float](repeating: 0, count: 2 * 10_000)
        for n in 2_000..<6_000 {
            let angle = 2 * Double.pi * 5_000 * Double(n) / rate
            samples[2 * n] = Float(cos(angle) * 0.5)
            samples[2 * n + 1] = Float(sin(angle) * 0.5)
        }
        for n in 0..<10_000 where n % 7 == 0 { samples[2 * n] += 0.001 }
        let traces = SignalTraces(samples: samples, sampleRate: rate)
        XCTAssertEqual(Double(traces.frequency[3_000]), 5_000, accuracy: 1)
        XCTAssertEqual(Double(traces.amplitude[3_000]), 0.5, accuracy: 1e-3)
        let search = BurstFinder.find(amplitude: traces.amplitude, sampleRate: rate)
        XCTAssertEqual(search.bursts.count, 1)
        XCTAssertEqual(search.bursts.first?.start ?? 0, 2_000, accuracy: 3)
        XCTAssertEqual(search.bursts.first?.end ?? 0, 6_000, accuracy: 3)
        let band = SignalTraces.envelope(traces.amplitude, points: 10)
        XCTAssertEqual(band.maximum.count, 10)
        XCTAssertEqual(Double(band.maximum[3]), 0.5, accuracy: 1e-2)
        XCTAssertLessThan(band.maximum[0], 0.01)
    }

    func testTraceOverviewKeepsSpikesWhenReduced() {
        var values = [Float](repeating: 0, count: 1_000_000)
        values[123_457] = 5
        values[876_543] = -3
        let overview = TraceOverview(values)
        XCTAssertEqual(overview.maximum.count, TraceOverview.columns)
        XCTAssertEqual(overview.sampleCount, 1_000_000)
        let band = overview.reduced(to: 300)
        XCTAssertEqual(band.maximum.count, 300)
        XCTAssertEqual(band.maximum.max(), 5)
        XCTAssertEqual(band.minimum.min(), -3)
        // Wider than the overview: returned as is.
        XCTAssertEqual(overview.reduced(to: 10_000).maximum.count, TraceOverview.columns)
        // Short traces keep every sample.
        XCTAssertEqual(TraceOverview([1, 2, 3]).maximum, [1, 2, 3])
    }
}
