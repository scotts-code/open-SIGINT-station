// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTSynthesis
import XCTest

final class PresetLabelTests: XCTestCase {
    /// The labels show on the waterfall: each radar's says that it is one.
    func testEveryRadarIsNamedAsOne() throws {
        for name in ["radar", "intrapulse", "sband", "sband-clipped", "cband", "altimeter"] {
            let scene = try XCTUnwrap(ScenePresets.scene(named: name), name)
            XCTAssertFalse(scene.emitters.isEmpty, name)
            for emitter in scene.emitters {
                let label: String
                switch emitter {
                case .pulsed(let spec): label = spec.label ?? ""
                case .sweep(let spec): label = spec.label ?? ""
                default: continue
                }
                let named = label.lowercased()
                XCTAssertTrue(named.contains("radar") || named.contains("radio altimeter"), "\(name): \(label)")
            }
        }
    }
}
