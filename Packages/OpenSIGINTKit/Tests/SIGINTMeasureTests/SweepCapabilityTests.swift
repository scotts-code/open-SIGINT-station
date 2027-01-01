// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTMeasure
import XCTest

final class SweepCapabilityTests: XCTestCase {
    func testLimitsOfA64SweepBurst() throws {
        func value(_ v: Double, _ unit: ParameterUnit, _ bound: MeasurementBound = .estimate) -> Parameter {
            .measured(MeasuredValue(v, uncertainty: v * 0.001, unit: unit, bound: bound))
        }
        var sweep = RepeatingSweepMeasurement(centerFrequency: value(7.331e6, .hertz), span: value(8_300, .hertz),
                                              repetitionFrequency: value(1 / 0.048, .hertz), direction: .up, burstDuration: value(3.072, .seconds))
        let c = try XCTUnwrap(SweepCapability(sweep))
        XCTAssertEqual(c.rangeResolution, 18_060, accuracy: 10)
        XCTAssertEqual(c.unambiguousRange, 7_195_000, accuracy: 1_000)
        XCTAssertEqual(c.unambiguousSpeed * 3.6, 767, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(c.speedResolution) * 3.6, 24, accuracy: 0.1)
        sweep.burstDuration = value(1, .seconds, .atLeast)
        XCTAssertNil(SweepCapability(sweep)?.speedResolution)
        sweep.span = value(8_300, .hertz, .atLeast)
        XCTAssertNil(SweepCapability(sweep))
    }
}
