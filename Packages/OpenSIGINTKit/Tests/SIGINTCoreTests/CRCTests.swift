// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore

final class CRCTests: XCTestCase {
    func testEveryPresetMatchesItsCatalogueCheckValue() throws {
        let input = Array("123456789".utf8)
        for preset in CRCParameters.presets {
            XCTAssertEqual(preset.compute(input), try XCTUnwrap(preset.check), preset.name)
        }
    }

    func testBitInputAgreesWithByteInput() throws {
        let bytes: [UInt8] = [0xA1, 0xB2, 0xC3, 0x00, 0xFF]
        for preset in CRCParameters.presets {
            var bits: [Bool] = []
            for byte in bytes {
                for i in 0..<8 { bits.append((byte >> UInt8(7 - i)) & 1 == 1) }
            }
            XCTAssertEqual(preset.compute(bits: bits), preset.compute(bytes), preset.name)
        }
        XCTAssertNil(CRCParameters.crc16Kermit.compute(bits: [true, false, true]), "reflected input needs whole bytes")
        XCTAssertNotNil(CRCParameters.crc16IBM3740.compute(bits: [true, false, true]))
    }

    func testBitsOfValueAndLookup() {
        XCTAssertEqual(CRCParameters.crc8.bits(of: 0xF4), [true, true, true, true, false, true, false, false])
        XCTAssertEqual(CRCParameters.preset(named: "crc-16/ibm-3740"), .crc16IBM3740)
        XCTAssertNil(CRCParameters.preset(named: "CRC-99"))
    }
}
