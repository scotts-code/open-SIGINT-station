// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
@testable import SIGINTMesh
import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// The running decoders' marks: where each reads, whether it is reading,
/// and where its name tag goes.
@MainActor
final class DecoderMarksTests: XCTestCase {
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    private func plan(_ change: (inout DecoderSettings) -> Void, center: Double = 7.1e6, listen: Double? = 7.0965e6) -> DecoderPlan {
        var settings = DecoderSettings()
        change(&settings)
        return DecoderPlan.make(settings: settings, centerHz: center, sampleRate: 2e6, listenHz: listen, listenFilter: 200 ... 2_900, registry: registry)
    }

    private func mark(_ id: String, _ low: Double, _ high: Double) -> DecoderMark {
        DecoderMark(id: id, name: id, lowerHz: low, upperHz: high, isReading: false, status: "")
    }

    func testEachRunningDecoderHasAMarkWithItsBand() async throws {
        let controller = DecoderController(directory: nil)
        XCTAssertTrue(controller.marks.isEmpty)
        controller.runner.applyPlan(plan { ($0.ft8Live, $0.cwLive, $0.rttyLive) = (true, true, true) })
        XCTAssertEqual(controller.marks.map(\.name), ["FT8", "CW", "RTTY"])
        let rtty = try XCTUnwrap(controller.marks.last)
        XCTAssertEqual(rtty.lowerHz, 7.0967e6, accuracy: 0.01)
        XCTAssertEqual(rtty.upperHz, 7.0994e6, accuracy: 0.01)
        XCTAssertEqual(rtty.place, "7.0980 MHz, 2.7 kHz wide")
        XCTAssertFalse(rtty.isReading)
        controller.runner.applyPlan(plan({ $0.meshLive = true }, center: 906.5e6))
        XCTAssertEqual(controller.marks.map(\.name), ["Meshtastic LongFast"])
    }

    func testReadingHoldsThroughAShortPause() async throws {
        let controller = DecoderController(directory: nil)
        controller.runner.applyPlan(plan { $0.rttyLive = true })
        let id = try XCTUnwrap(controller.jobs.first?.id), t0 = Date(timeIntervalSince1970: 1_000)
        func window(_ second: Double, count: Int, heard: Bool) -> Bool {
            controller.runner.apply([.window(jobID: id, end: t0 + second, count: count, heard: heard)])
            return controller.marks[0].isReading
        }
        XCTAssertFalse(window(0, count: 0, heard: true), "a signal it cannot read")
        XCTAssertTrue(window(1, count: 3, heard: true))
        XCTAssertTrue(window(5, count: 0, heard: false), "a pause")
        XCTAssertFalse(window(6, count: 0, heard: false))
        XCTAssertFalse(window(7, count: 0, heard: true))
        XCTAssertTrue(window(8, count: 1, heard: true))
        XCTAssertTrue(window(12, count: 0, heard: true))
        XCTAssertTrue(window(16, count: 0, heard: true), "the same signal goes on")
        controller.runner.apply([.failed(jobID: id, "stopped")])
        XCTAssertFalse(controller.marks[0].isReading)
        XCTAssertEqual(controller.marks[0].status, "stopped")
    }

    func testAClickLeadsToTheDecodersTextInThePanel() async {
        let controller = DecoderController(directory: nil, panel: DecodePanelState(defaults: UserDefaults(suiteName: "decoder-marks-tests")!))
        (controller.settings.ft8Live, controller.settings.rttyLive) = (true, true)
        controller.runner.applyPlan(plan { ($0.ft8Live, $0.rttyLive) = (true, true) })
        (controller.panel.isShown, controller.panel.folded) = (false, true)
        controller.show(controller.marks[1])
        XCTAssertEqual(controller.panelTab?.id, "rtty")
        XCTAssertTrue(controller.panel.isShown && !controller.panel.folded)
        XCTAssertEqual(controller.openRequests, 0, "no window")
        controller.show(nil)
        XCTAssertEqual(controller.panelTab?.id, "rtty")
        // From the panel to the window: its newest line, whatever was searched for.
        func entry(_ decoder: String, _ text: String, at t: Double) -> DecodeLogEntry {
            DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: t), decoderID: decoder, source: decoder, frequencyHz: 7.075e6, text: text, fields: [:])
        }
        controller.runner.apply([.decoded(jobID: controller.jobs[0].id, [entry("ft8", "A", at: 1), entry("ft8", "B", at: 2)])])
        (controller.tab, controller.filter) = ("mesh", "zzz")
        controller.openWindow(at: controller.panelTabs[0])
        XCTAssertEqual(controller.entries.first { $0.id == controller.shownEntryID }?.text, "B")
        XCTAssertEqual(controller.tab, "log")
        XCTAssertEqual(controller.filter, "", "a search must not hide the line")
        XCTAssertEqual(controller.openRequests, 1)
        controller.show(DecoderMark(id: "outside", name: "Outside", lowerHz: 0, upperHz: 1, isReading: false, status: ""))
        XCTAssertEqual(controller.tab, "outside")
        XCTAssertEqual(controller.openRequests, 2)
    }

    func testTheBarShowsWhileADecoderIsOn() async {
        let controller = StationController()
        let before = controller.barGeometry(height: 800)
        XCTAssertNil(before.top(of: .decoders))
        controller.decoders.settings.rttyLive = true
        let after = controller.barGeometry(height: 800)
        XCTAssertEqual(after.waterfallTop, before.waterfallTop + BandBarGeometry.barHeight)
        XCTAssertEqual(after.top(of: .decoders), before.waterfallTop, "below the band plan bars")
        controller.waterfall.showDecoderMarks = false
        XCTAssertEqual(controller.barGeometry(height: 800), before)
        controller.decoders.runner.applyPlan(plan { $0.rttyLive = true })
        XCTAssertTrue(controller.decoders.marks.count == 1 && controller.shownDecoderMarks.isEmpty, "decoding goes on without the marks")
        controller.waterfall.showDecoderMarks = true
        XCTAssertEqual(controller.shownDecoderMarks.count, 1)
        controller.decoders.settings.rttyLive = false
        XCTAssertEqual(controller.barGeometry(height: 800), before)
    }

    func testTagsNeverOverlapOrLeaveTheDisplay() async {
        // Three on the same signal, one at each edge, one out of view on each side.
        let marks = [mark("CW", 500, 510), mark("RTTY", 495, 515), mark("D-STAR", 400, 610), mark("FT8", 0, 3), mark("WSPR", 995, 1_000),
                     mark("LOW", -50, -40), mark("HIGH", 1_200, 1_300)]
        let layout = DecoderTagLayout(marks: marks, lowHz: 0, highHz: 1_000, width: 1_000, leftEdge: 52, showsOutside: true)
        XCTAssertEqual(layout.tags.count, 7)
        XCTAssertEqual(layout.tags.first?.text, "‹ LOW")
        XCTAssertEqual(layout.tags.last?.text, "HIGH ›")
        XCTAssertGreaterThanOrEqual(layout.tags[0].left, 52)
        XCTAssertLessThanOrEqual(layout.tags[6].right, 1_000)
        for (a, b) in zip(layout.tags, layout.tags.dropFirst()) { XCTAssertLessThan(a.right, b.left) }
        for tag in layout.tags { XCTAssertEqual(layout.mark(at: tag.left + tag.width / 2), tag.mark) }
        XCTAssertNil(layout.mark(at: 300))
        XCTAssertEqual(DecoderTagLayout(marks: marks, lowHz: 0, highHz: 1_000, width: 1_000, showsOutside: false).tags.count, 5)
    }

    func testLinesStandJustOutsideTheBand() async {
        let wide = DecoderTagLayout.lines(lower: 100, upper: 200)
        XCTAssertEqual(wide.left, 98)
        XCTAssertEqual(wide.right, 202)
        let narrow = DecoderTagLayout.lines(lower: 100, upper: 100.2)
        XCTAssertEqual(narrow.right - narrow.left, 6, accuracy: 1e-9)
    }
}
#endif
