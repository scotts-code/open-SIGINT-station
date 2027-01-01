// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTUI
import XCTest

final class DecodedTextTests: XCTestCase {
    func testOnlyTheExplanationIsSetApart() {
        func cut(_ text: String, _ explanation: String?) -> [String] {
            DecodedTextPart.parts(text, explanation: explanation).map { ($0.isExplanation ? "*" : "") + $0.text }
        }
        XCTAssertEqual(cut("N0CALL: PHG7100: 49 W, \"hi\"", "49 W"), ["N0CALL: PHG7100: ", "*49 W", ", \"hi\""])
        XCTAssertEqual(cut("49 W", "49 W"), ["*49 W"])
        for none in [nil, "", "50 W"] { XCTAssertEqual(cut("49 W", none), ["49 W"]) }
        XCTAssertEqual(cut("", nil), [""])
    }
}
