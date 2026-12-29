// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTSynthesis

final class CommandLineTests: XCTestCase {
    func testParsesAWriteCommand() throws {
        let command = try SynthCommand.parse(["--preset", "radar", "--out", "Samples/synthetic_radar", "--seed", "9", "--duration", "0.5", "--no-pulse-annotations", "--truth-json", "t.json"])
        XCTAssertEqual(command, .write(source: .preset("radar"), overrides: .init(seed: 9, duration: 0.5), outputBase: "Samples/synthetic_radar", truthJSONPath: "t.json", perPulseAnnotations: false))
    }

    func testParsesOtherCommands() throws {
        XCTAssertEqual(try SynthCommand.parse(["--list-presets"]), .listPresets)
        XCTAssertEqual(try SynthCommand.parse(["--help"]), .help)
        XCTAssertEqual(try SynthCommand.parse(["--scene", "a.json", "--print-scene", "--noise-dbfs", "-70"]),
                       .printScene(source: .file("a.json"), overrides: .init(noisePowerDBFS: -70)))
    }

    func testRejectsBadArguments() {
        for arguments in [
            [],                                      // nothing
            ["--out", "x"],                          // no scene
            ["--preset", "radar"],                   // no output
            ["--preset", "nope", "--out", "x"],      // unknown preset
            ["--preset", "radar", "--scene", "a"],   // two sources
            ["--preset", "radar", "--out", "x", "--seed", "-1"],
            ["--preset", "radar", "--out", "x", "--duration", "0"],
            ["--preset", "radar", "--out"],          // missing value
            ["--bogus"],
        ] {
            XCTAssertThrowsError(try SynthCommand.parse(arguments), arguments.joined(separator: " "))
        }
    }

    func testOverridesApply() throws {
        let scene = try SynthCommand.loadScene(.preset("lora"), overrides: .init(seed: 5, duration: 0.2, noisePowerDBFS: -70))
        XCTAssertEqual(scene.seed, 5)
        XCTAssertEqual(scene.duration, 0.2)
        XCTAssertEqual(scene.noisePowerDBFS, -70)
    }
}
