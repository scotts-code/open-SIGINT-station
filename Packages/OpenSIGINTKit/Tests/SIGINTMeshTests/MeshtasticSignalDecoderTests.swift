// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
import SIGINTDecode
@testable import SIGINTMesh
import XCTest

final class MeshtasticSignalDecoderTests: XCTestCase {
    func testLongestPacketTimes() {
        // Semtech's time-on-air formula, 255-byte payload, 16-symbol preamble.
        XCTAssertEqual(MeshtasticPreset.longFast.longestPacketSeconds, 263.25 * 2048 / 250_000, accuracy: 1e-9)
        XCTAssertEqual(MeshtasticPreset.longSlow.longestPacketSeconds, 436.25 * 4096 / 125_000, accuracy: 1e-9)
        XCTAssertEqual(MeshtasticPreset.longFast.preambleSeconds, 20.25 * 2048 / 250_000, accuracy: 1e-12)
    }

    func testRunsOnlyThroughTheRegistryPolicy() {
        let decoder = MeshtasticSignalDecoder(preset: .longFast)
        XCTAssertEqual(decoder.descriptor.modes, ["meshtastic", "lora"])
        XCTAssertEqual(decoder.descriptor.minimumSampleRate, 500_000)
        var policy = PrivacyPolicy.usDefault
        policy.blockedModes.append(BlockedMode(mode: "lora", reason: "test"))
        let registry = DecoderRegistry(policy: policy, decoders: [decoder])
        let block = IQBlock(samples: [Float](repeating: 0, count: 2_000), sampleRate: 1e6, centerFrequency: 906.875e6, startIndex: 0)
        let outcome = registry.run("meshtastic", on: DecoderInput(block: block, lowerHz: 906.75e6, upperHz: 907e6))
        guard case .blocked = outcome else { return XCTFail("expected the policy to refuse") }
    }
}
