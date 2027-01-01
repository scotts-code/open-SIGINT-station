// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

/// The Colors button's settings, the same for the main waterfall and an
/// inspector's.
@MainActor
final class ColorSettingsTests: XCTestCase {
    private func makeStation() -> StationController {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("colors-" + UUID().uuidString)
        return StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                 recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                 sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func check(_ settings: () -> ColorSettings, line: UInt = #line) {
        XCTAssertTrue(settings().isDefault, line: line)
        settings().setMidtones(0.25)
        XCTAssertFalse(settings().isDefault, line: line)
        XCTAssertTrue(settings().autoRange, "midtones leave Auto range on", line: line)

        settings().setLimit(\.floorDB, -90)
        XCTAssertFalse(settings().autoRange, "moving an end takes over", line: line)
        settings().setLimit(\.ceilingDB, -50)
        XCTAssertEqual(settings().scale, DisplayScale(floorDB: -90, ceilingDB: -50), line: line)
        XCTAssertEqual(settings().midtonesLevel, -80, accuracy: 1e-9, line: line)
        settings().setLimit(\.ceilingDB, -95)
        XCTAssertEqual(settings().scale, DisplayScale(floorDB: -96, ceilingDB: -95), "one end pushes the other", line: line)
        settings().setLimit(\.ceilingDB, -56)
        settings().setMidtonesLevel(-84)
        XCTAssertEqual(settings().midtones, 0.3, accuracy: 1e-9, line: line)

        settings().setMap(.heat)
        XCTAssertEqual(settings().colors, WaterfallColors(.heat, midtones: settings().midtones), line: line)
        settings().reset()
        XCTAssertTrue(settings().isDefault, line: line)
        XCTAssertTrue(settings().autoRange, line: line)
    }

    func testBothWaterfallsBehaveAlikeAndApart() async {
        let station = makeStation()
        let inspector = InspectorController(id: 1, station: station, band: 1e6 ... 2e6)
        check { .main(station) }
        XCTAssertTrue(ColorSettings.inspector(inspector, station: station).isDefault)
        check { .inspector(inspector, station: station) }
        XCTAssertEqual(station.waterfall.colors, WaterfallSettings().colors)

        // An inspector follows the main display's scheme, not its midtones.
        station.waterfall.colorMap = .grayscale
        station.waterfall.midtones = 0.2
        XCTAssertEqual(ColorSettings.inspector(inspector, station: station).colors, WaterfallColors(.grayscale))
    }

    /// Closing the popover ends the editing of whichever field has the
    /// keyboard, which the first one gets as the popover opens.
    func testLeavingAFieldUntouchedSetsNothing() async {
        var entry = NumberEntry()
        entry.show("-98.5")
        XCTAssertNil(entry.typed)
        entry.text = "-90"
        XCTAssertEqual(entry.typed, -90)
        // Shown again once entered, or once Auto range takes over.
        entry.show("-90.0")
        XCTAssertNil(entry.typed)
        entry.text = "2.7k"
        XCTAssertEqual(entry.typed, 2_700)
        entry.text = "1.5 MHz"
        XCTAssertEqual(entry.typed, 1.5e6)
        entry.text = "-"
        XCTAssertNil(entry.typed)

        // As the popover does it, for both waterfalls.
        let station = makeStation(), inspector = InspectorController(id: 1, station: station, band: 1e6 ... 2e6)
        let both: [@MainActor () -> ColorSettings] = [{ .main(station) }, { .inspector(inspector, station: station) }]
        for settings in both {
            settings().setMidtones(0.3)
            settings().setLimit(\.floorDB, -90.26)
            entry.show("-90.3")
            settings().setAutoRange(true)
            let before = settings()
            if let level = entry.typed { settings().setLimit(\.floorDB, Float(level)) }
            XCTAssertTrue(settings().autoRange)
            XCTAssertEqual(settings().scale, before.scale)
            XCTAssertEqual(settings().colors, before.colors)
        }
    }

    func testNeitherWaterfallChangesTheOthersSettings() async {
        let station = makeStation(), inspector = InspectorController(id: 1, station: station, band: 1e6 ... 2e6)
        let main: @MainActor () -> ColorSettings = { .main(station) }
        let other: @MainActor () -> ColorSettings = { .inspector(inspector, station: station) }
        func change(_ changed: @MainActor () -> ColorSettings, whileWatching watched: @MainActor () -> ColorSettings, line: UInt = #line) {
            let before = watched()
            func check() {
                let now = watched()
                XCTAssertEqual(now.autoRange, before.autoRange, line: line)
                XCTAssertEqual(now.scale, before.scale, line: line)
                XCTAssertEqual(now.midtones, before.midtones, line: line)
                XCTAssertEqual(now.map, before.map, line: line)
            }
            changed().setLimit(\.floorDB, -101)
            check()
            changed().setLimit(\.ceilingDB, -33)
            check()
            changed().setMidtones(0.2)
            check()
            changed().setMap(.heat)
            check()
            changed().setAutoRange(true)
            check()
            changed().reset()
            check()
        }
        change(main, whileWatching: other)
        change(other, whileWatching: main)
        // And with settings of their own.
        main().setLimit(\.floorDB, -90)
        other().setLimit(\.floorDB, -70)
        main().setMidtones(0.4)
        other().setMidtones(0.6)
        other().setMap(.grayscale)
        change(main, whileWatching: other)
        main().setLimit(\.floorDB, -90)
        main().setMidtones(0.4)
        change(other, whileWatching: main)
    }

    func testResetLeavesOtherSettingsAlone() async {
        let station = makeStation()
        station.waterfall.showPeakHold = true
        station.waterfall.midtones = 0.3
        ColorSettings.main(station).reset()
        XCTAssertTrue(station.waterfall.showPeakHold)
        let inspector = InspectorController(id: 1, station: station, band: 1e6 ... 2e6)
        inspector.look = WaterfallLook(colorMap: .heat, smoothing: .strong)
        ColorSettings.inspector(inspector, station: station).reset()
        XCTAssertEqual(inspector.look, WaterfallLook(smoothing: .strong))
    }

    func testMidtonesAreSavedAndOldFilesLoad() async throws {
        var settings = WaterfallSettings()
        settings.midtones = 0.3
        XCTAssertEqual(try JSONDecoder().decode(WaterfallSettings.self, from: JSONEncoder().encode(settings)).midtones, 0.3)
        XCTAssertEqual(try JSONDecoder().decode(WaterfallSettings.self, from: Data("{}".utf8)).midtones, 0.5)
        XCTAssertEqual(try JSONDecoder().decode(WaterfallSettings.self, from: Data(#"{"midtones": 40}"#.utf8)).midtones, 0.95)
    }
}
#endif
