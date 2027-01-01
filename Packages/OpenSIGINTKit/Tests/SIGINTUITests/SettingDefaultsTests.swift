// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTDisplay
import SIGINTIdentify
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Reset to defaults: the filter, one group, one setting, everything, and
/// what a reset must leave alone.
@MainActor
final class SettingDefaultsTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        // These two live in the user defaults, shared with other tests.
        controller.listenZoom.snapClicks = true
        controller.listenZoom.span = nil
        return controller
    }

    func testNothingIsChangedAtFirst() async {
        let controller = makeController()
        XCTAssertEqual(controller.changedSettings.map(\.id), [])
        XCTAssertTrue(controller.isFilterAtDefault)
    }

    func testFilterGoesBackToTheModesNominalWidth() async {
        let controller = makeController()
        controller.setVFO(7.05e6)
        for mode in DemodMode.allCases {
            controller.setDemodMode(mode)
            controller.setFilterWidth(mode.bandwidthRange.lowerBound)
            XCTAssertFalse(controller.isFilterAtDefault)
            controller.resetFilterWidth()
            XCTAssertEqual(controller.audio.demod.bandwidth, mode.defaultBandwidth)
            XCTAssertTrue(controller.isFilterAtDefault)
        }
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.05e6)
    }

    func testDisplayResetTurnsZoomDetailBackOn() async {
        let controller = makeController()
        controller.waterfall.zoomDetail = false
        XCTAssertEqual(controller.changedSettings(in: .display).map(\.id), ["display.zoomDetail"])
        controller.resetToDefaults(.display)
        XCTAssertTrue(controller.waterfall.zoomDetail)
    }

    func testListenResetCoversOtherModesAndKeepsTheRest() async {
        let controller = makeController()
        controller.setDemodMode(.usb)
        controller.setFilterWidth(2_000)
        controller.setDemodMode(.nfm)
        controller.setFilterWidth(25_000)
        controller.audio.demod.squelchDB = -80
        controller.audio.demod.toneSquelchHz = 100
        controller.audio.demod.agc = .fast
        controller.audio.volume = 0.2
        controller.audio.muted = true
        controller.setVFO(146.52e6)
        controller.listenZoom.span = 50_000
        controller.listenZoom.snapClicks = false

        let changes = controller.changedSettings(in: .listen)
        XCTAssertEqual(changes.map(\.id), ["listen.filter", "listen.filter.usb", "listen.squelch", "listen.toneSquelch", "listen.agc",
                                           "listen.zoomSpan", "listen.snapClicks"])
        XCTAssertEqual(changes.first?.summary, "Filter (NFM): 25 kHz, default 12.5 kHz")

        controller.resetToDefaults(.listen)
        XCTAssertEqual(controller.changedSettings.map(\.id), [])
        XCTAssertEqual(controller.audio.demod.mode, .nfm)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 146.52e6)
        XCTAssertEqual(controller.audio.volume, 0.2)
        XCTAssertTrue(controller.audio.muted)
        controller.setDemodMode(.usb)
        XCTAssertEqual(controller.audio.demod.bandwidth, 2_700)
    }

    func testDisplayResetGivesTheStartingSettings() async {
        let controller = makeController()
        controller.waterfall.fftSize = 16_384
        controller.waterfall.window = .hann
        controller.waterfall.averaging = 1
        controller.waterfall.rowsPerSecond = 10
        controller.waterfall.colorMap = ColorMap.allCases.last { $0 != WaterfallSettings().colorMap }!
        controller.waterfall.midtones = 0.3
        controller.waterfall.autoScale = false
        controller.waterfall.showPeakHold = true
        controller.waterfall.historyFollowsTuning = false
        controller.waterfall.snapMarkersToPeaks = false
        controller.waterfall.showMarkerBar = false
        controller.waterfall.showBandNames = false
        controller.waterfall.showExpectedModes = false
        controller.waterfall.showChannels = false
        controller.waterfall.showMine = false
        controller.waterfall.showMemories = false
        controller.waterfall.showDecoderMarks = false
        controller.waterfall.bandPlanColors = .muted
        controller.historySettings.impulseThresholdDB = 9
        XCTAssertEqual(controller.changedSettings(in: .display).count, 13)
        XCTAssertEqual(controller.changedSettings(in: .waterfall).map(\.id), ["display.colorMap", "display.midtones", "display.range", "display.rows", "display.follows"])
        controller.resetToDefaults(.display)
        XCTAssertEqual(controller.waterfall.rowsPerSecond, 10, "the waterfall's group is left alone")
        controller.resetToDefaults(.waterfall)
        XCTAssertEqual(controller.waterfall, WaterfallSettings())
        XCTAssertEqual(controller.changedSettings.map(\.id), ["detection.impulseThreshold"], "other groups are left alone")
    }

    func testBandPlanBarsMoveTheWaterfallDownAndCanBeSwitchedOff() async throws {
        let controller = makeController()
        controller.spectrumFraction = 0.25
        controller.viewport = FrequencyViewport(centerFrequency: 14.2e6, sampleRate: 400e3)
        XCTAssertEqual(controller.barGeometry(height: 800).split, 200)
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 251, "all three are on to start with")
        controller.viewport.show(14.16e6 ... 14.17e6)
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 251, "zooming never moves the waterfall")
        controller.bandPlan.save(BandPlanEdit(kind: .channel, name: "Net", megahertz: 14.3))
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 268, "Mine shows by the span, not the view")
        controller.waterfall.showMine = false
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 251)
        controller.viewport = FrequencyViewport(centerFrequency: 99e6, sampleRate: 400e3)
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 234, "no channels to show")
        controller.waterfall.showBandNames = false
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 217)
        let saved = try JSONEncoder().encode(controller.waterfall)
        let loaded = try JSONDecoder().decode(WaterfallSettings.self, from: saved)
        XCTAssertFalse(loaded.showBandNames)
        XCTAssertTrue(loaded.showExpectedModes)
        controller.waterfall.showExpectedModes = false
        XCTAssertEqual(controller.barGeometry(height: 800).waterfallTop, 200)
        XCTAssertTrue(try JSONDecoder().decode(WaterfallSettings.self, from: Data("{}".utf8)).showChannels, "settings from before the bars")
        controller.waterfall.bandPlanColors = .colorBlindSafe
        let colored = try JSONDecoder().decode(WaterfallSettings.self, from: JSONEncoder().encode(controller.waterfall))
        XCTAssertEqual(colored.bandPlanColors, .colorBlindSafe)
        let newer = try JSONDecoder().decode(WaterfallSettings.self, from: Data(#"{"bandPlanColors":"later"}"#.utf8))
        XCTAssertEqual(newer.bandPlanColors, .clear, "a scheme this build doesn't have")
    }

    func testListenHereUsesThePlansModeAndFilter() async {
        let controller = makeController()
        controller.setDemodMode(.am)
        controller.listenAsExpected(at: 14.074e6)
        XCTAssertTrue(controller.audio.enabled)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 14.074e6)
        XCTAssertEqual(controller.audio.demod.mode, .usb)
        XCTAssertEqual(controller.audio.demod.bandwidth, 3_000)
        controller.listenAsExpected(at: 27.185e6)
        XCTAssertEqual(controller.audio.demod.mode, .am)
        XCTAssertEqual(controller.audio.demod.bandwidth, DemodMode.am.defaultBandwidth)
        XCTAssertNil(controller.listenRefusal(at: 27.185e6))
        XCTAssertNotNil(controller.listenRefusal(at: 882e6), "private bands stay blocked")
    }

    func testAutoRangeMovingTheScaleIsNotAChange() async {
        let controller = makeController()
        controller.waterfall.scale.floorDB -= 20
        XCTAssertEqual(controller.changedSettings.map(\.id), [])
    }

    func testDetectionAndCarrierResetsKeepZonesRulesAndSizes() async {
        let controller = makeController()
        controller.historySettings.detectImpulses = false
        controller.historySettings.carrierSeconds = 4
        controller.historySettings.carrierSettings.thresholdDB = 20
        controller.historySettings.carrierSettings.forgetAfterSeconds = 0
        controller.historySettings.backgroundZones = [7e6 ... 7.01e6]
        controller.historySettings.carrierStorageLimitMB = 500
        controller.historySettings.iqSeconds = 10
        XCTAssertEqual(controller.changedSettings.count, 4)
        controller.resetToDefaults(controller.changedSettings)
        XCTAssertEqual(controller.changedSettings.map(\.id), [])
        XCTAssertEqual(controller.historySettings.carrierSettings, CarrierSettings())
        XCTAssertEqual(controller.historySettings.backgroundZones, [7e6 ... 7.01e6])
        XCTAssertEqual(controller.historySettings.carrierStorageLimitMB, 500)
        XCTAssertEqual(controller.historySettings.iqSeconds, 10)
    }

    func testOneSettingCanBeResetAlone() async throws {
        let controller = makeController()
        controller.waterfall.fftSize = 8_192
        controller.waterfall.showPeakHold = true
        let fft = try XCTUnwrap(controller.changedSettings.first { $0.id == "display.fftSize" })
        controller.resetToDefaults([fft])
        XCTAssertEqual(controller.waterfall.fftSize, 4_096)
        XCTAssertTrue(controller.waterfall.showPeakHold)
    }

    func testReceiverResetKeepsTuningInputAndAntennaPower() async throws {
        let controller = makeController()
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        defer { controller.close() }
        XCTAssertEqual(controller.changedSettings(in: .receiver).map(\.id), [])
        controller.updateSettings(forChannel: 0) { settings in
            settings.centerFrequencyHz = 7.2e6
            settings.gain = .agc
            settings.driverOptions = [SDRplayConfiguration.Option.lnaState: 4, SDRplayConfiguration.Option.biasT: 1]
        }
        let input = controller.settings(forChannel: 0)?.inputName
        let filter = try XCTUnwrap(controller.switchableFilters(forChannel: 0).first)
        controller.setFilter(filter, on: true, channel: 0)
        XCTAssertEqual(controller.changedSettings(in: .receiver).count, 3)

        controller.resetToDefaults(.receiver)
        XCTAssertEqual(controller.changedSettings(in: .receiver).map(\.id), [])
        let after = try XCTUnwrap(controller.settings(forChannel: 0))
        XCTAssertEqual(after.gain, .fixed(dB: 40))
        XCTAssertFalse(controller.isFilterOn(filter, channel: 0))
        XCTAssertEqual(after.centerFrequencyHz, 7.2e6)
        XCTAssertEqual(after.inputName, input)
        XCTAssertEqual(after.driverOptions?[SDRplayConfiguration.Option.biasT], 1, "bias-T may be powering an LNA")
        XCTAssertNil(controller.errorMessage)
    }
}
#endif
