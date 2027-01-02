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

/// The Decode panel: its tabs, what Add Decoder offers, the text, and a
/// box's own result.
@MainActor
final class DecodePanelTests: XCTestCase {
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    private func defaults() -> UserDefaults {
        let name = "decode-panel-" + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    private func makeController(_ change: (inout DecoderSettings) -> Void = { _ in }) -> DecoderController {
        let controller = DecoderController(directory: nil, panel: DecodePanelState(defaults: defaults()))
        change(&controller.settings)
        controller.runner.applyPlan(DecoderPlan.make(settings: controller.settings, centerHz: 7.1e6, sampleRate: 2e6, usableHalfWidth: 0.9e6, listenHz: 7.0965e6,
                                              listenFilter: 200 ... 2_900, registry: registry))
        return controller
    }

    private func entry(_ decoder: String, _ text: String, at t: Double, hz: Double = 7.098e6, snr: Double? = nil, until: Double? = nil) -> DecodeLogEntry {
        DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: t), decoderID: decoder, source: decoder, frequencyHz: hz, snrDB: snr, text: text,
                       fields: until.map { ["until": String($0)] } ?? [:])
    }

    func testItRemembersHowItWasLeft() async {
        let store = defaults()
        let panel = DecodePanelState(defaults: store)
        XCTAssertTrue(panel.isShown && !panel.folded)
        XCTAssertEqual(panel.height, DecodePanelState.defaultHeight)
        panel.setHeight(9_000)
        (panel.isShown, panel.folded) = (false, true)
        let again = DecodePanelState(defaults: store)
        XCTAssertEqual(again.height, DecodePanelState.maximumHeight)
        XCTAssertTrue(!again.isShown && again.folded)
        again.reveal("cw")
        XCTAssertTrue(again.isShown && !again.folded && again.tab == "cw")
    }

    func testOneTabPerDecoderAndTheFirstIsShown() async throws {
        let controller = makeController { ($0.ft8Live, $0.cwLive, $0.adsbLive) = (true, true, true) }
        XCTAssertEqual(controller.panelTabs.map(\.id), ["ft8", "cw", "adsb"])
        XCTAssertEqual(controller.panelTab?.id, "ft8")
        controller.panel.tab = "cw"
        let cw = try XCTUnwrap(controller.panelTab)
        XCTAssertTrue(cw.status.hasPrefix("7.0963 to 7.0968 MHz, listening. Follows the Listen frequency"), cw.status)
        XCTAssertNil(cw.listenHz, "it is at the Listen frequency already")
        XCTAssertEqual(try XCTUnwrap(controller.panelTabs[0].listenHz), 7.074e6, accuracy: 0.1, "the dial frequency, not the band's middle")
        // Tuned away from 1090 MHz, the tab says what to do.
        XCTAssertTrue(controller.panelTabs[2].hasProblem)
        XCTAssertTrue(controller.panelTabs[2].status.hasPrefix("ADS-B 1090 MHz is outside the capture"), controller.panelTabs[2].status)
        controller.setLive("cw", false)
        XCTAssertFalse(controller.settings.cwLive)
        XCTAssertEqual(controller.panelTab?.id, "ft8", "a stopped decoder gives way to the first")
    }

    func testEveryDecoderHasATabItsMessagesFind() async {
        for decoder in PanelDecoder.all {
            let controller = makeController { $0[keyPath: decoder.isLive] = true }
            XCTAssertEqual(controller.panelTabs.map(\.id), [decoder.id])
            for job in controller.jobs { XCTAssertEqual(PanelDecoder.key(ofDecoder: job.decoderID), decoder.id) }
        }
        XCTAssertEqual(PanelDecoder.key(ofDecoder: MeshtasticSignalDecoder.id), "mesh")
    }

    func testRunningTextFlowsAndGetsAHeadingAfterAPauseOrAMove() async {
        let controller = makeController { $0.rttyLive = true }
        let job = controller.jobs[0].id, live = RTTYDecoder.liveID
        controller.runner.apply([.decoded(jobID: job, [
            entry(live, "CQ CQ", at: 1_000, until: 1_005), entry(live, "DE TEST", at: 1_010, hz: 7.09805e6, until: 1_015),
            entry(live, "LATER", at: 1_100, until: 1_101), entry(live, "ELSEWHERE", at: 1_105, hz: 7.0985e6, until: 1_106),
        ])])
        let lines = controller.panelLines(controller.panelTabs[0])
        XCTAssertEqual(lines.map(\.text), ["CQ CQ", "DE TEST", "LATER", "ELSEWHERE"], "oldest first")
        XCTAssertEqual(lines.map { $0.heading != nil }, [true, false, true, true])
        XCTAssertTrue(lines.allSatisfy { $0.time == nil && $0.prefix.isEmpty })

        let shown = DecodePanelLine.newestFirst(lines)
        XCTAssertEqual(shown.map(\.text), ["ELSEWHERE", "LATER", "DE TEST", "CQ CQ"])
        XCTAssertEqual(shown.map(\.heading), [3, 2, 0].map { "From " + lines[$0].heading! } + [nil], "over the newest line of each stretch")
    }

    func testMessagesHaveTheirTimeAndOnlyTheLiveOnesAreListed() async {
        let controller = makeController { ($0.ft8Live, $0.rttyLive) = (true, true) }
        controller.runner.apply([.decoded(jobID: controller.jobs[0].id, [entry("ft8", "CQ A", at: 15, snr: -7.4), entry("ft8", "CQ B", at: 30)]),
                          .decoded(jobID: controller.jobs[1].id, [entry(RTTYDecoder.liveID, "X", at: 31)])])
        controller.runner.addPictures([], jobID: nil)
        controller.runner.addListened(entry("ft8", "FROM A BOX", at: 60))
        let lines = controller.panelLines(controller.panelTabs[0])
        XCTAssertEqual(lines.map(\.text), ["CQ A", "CQ B"])
        XCTAssertTrue(lines[0].prefix.hasSuffix("00:00:15  7.0980 MHz  -7 dB"), lines[0].prefix)
        XCTAssertTrue(DecodePanelLine.text(lines).hasSuffix("  CQ B"))
        XCTAssertEqual(DecodePanelLine.newestFirst(lines).map(\.text), ["CQ B", "CQ A"])
        XCTAssertEqual(controller.entries.count, 4)
        let many = (1 ... 400).map { i -> DecodeLogEntry in
            var e = entry("ft8", "\(i)", at: Double(i))
            (e.id, e.isLive) = (i, true)
            return e
        }
        let last = DecodePanelLine.lines(many, key: "ft8")
        XCTAssertEqual(last.count, DecodePanelLine.most)
        XCTAssertEqual(last.last?.text, "400")
    }

    func testAListStandsStillWhileItIsReadFurtherDown() async {
        struct Row: Identifiable, Equatable { var id: Int }
        let rows = { (range: ClosedRange<Int>) in range.reversed().map(Row.init) }
        var list = HeldList<Row>()
        XCTAssertEqual(list.shown(rows(1 ... 3)), rows(1 ... 3))
        list.moved(toTop: false, shown: rows(1 ... 3))
        list.moved(toTop: false, shown: rows(1 ... 4))
        XCTAssertEqual(list.shown(rows(1 ... 5)), rows(1 ... 3))
        XCTAssertEqual(list.waiting(rows(1 ... 5)), 2)
        XCTAssertEqual(list.waiting(rows(4 ... 9)), 6, "the old ones are gone from the log")
        list.renew(rows(2 ... 5))
        XCTAssertEqual(list.shown(rows(2 ... 6)), rows(2 ... 5))
        list.moved(toTop: true, shown: rows(2 ... 5))
        XCTAssertEqual(list.shown(rows(1 ... 6)), rows(1 ... 6))
        XCTAssertEqual(list.waiting(rows(1 ... 6)), 0)
    }

    func testAMessageKeepsWhatSetsTheAppsOwnWordsApart() async {
        var coded = entry("aprs", "PHG5130 (25 watts)", at: 15)
        coded.fields[DecodedMessage.explanationField] = "(25 watts)"
        coded.isLive = true
        let line = DecodePanelLine.lines([coded], key: "aprs")[0]
        XCTAssertEqual(DecodedTextPart.parts(line.text, explanation: line.fields[DecodedMessage.explanationField]).map(\.isExplanation), [false, true])
    }

    func testAddDecoderSaysWhereEachWouldRead() async throws {
        let none = makeController { $0.cwLive = true }.offers
        XCTAssertFalse(none.contains { $0.id == "cw" }, "it is on already")
        XCTAssertTrue(none.allSatisfy { $0.place == nil }, "no receiver")
        func place(_ change: (inout DecoderSettings) -> Void) -> String? {
            var settings = DecoderSettings()
            change(&settings)
            return DecoderController.place(of: DecoderPlan.make(settings: settings, centerHz: 14.1e6, sampleRate: 2e6, listenHz: 14.03e6, registry: registry).jobs)
        }
        XCTAssertEqual(place { $0.ft8Live = true }, "at 14.074 MHz")
        XCTAssertEqual(place { $0.rttyLive = true }, "at the Listen frequency")
        XCTAssertNil(place { $0.adsbLive = true })
    }

    func testABoxKeepsItsOwnResult() async throws {
        let controller = makeController()
        let first = controller.startBox(3, decoderID: "cw", name: "CW")
        XCTAssertEqual(controller.boxResults[3]?.summary, "Looking for CW in the box…")
        let second = controller.startBox(3, decoderID: "ft8", name: "FT8")
        controller.finishBox(3, run: first, summary: "late")
        XCTAssertEqual(controller.boxResults[3]?.isRunning, true, "another decoder was tried since")
        controller.finishBox(3, run: second, summary: "FT8: read 1 message", found: [entry("ft8", "CQ A", at: 15)])
        let result = try XCTUnwrap(controller.boxResults[3])
        XCTAssertEqual(result.lines.map(\.text), ["CQ A"])
        XCTAssertGreaterThan(result.height(width: 600), BoxDecode(decoderID: "", name: "", run: 0, summary: "").height(width: 600))
        controller.boxResults[3] = nil
        controller.finishBox(3, run: second, summary: "closed")
        XCTAssertNil(controller.boxResults[3])
        // A long text scrolls.
        var long = result
        long.lines[0].text = String(repeating: "A", count: 10_000)
        XCTAssertEqual(long.textHeight(width: 600), BoxDecode.mostTextHeight)
    }

    func testABoxWithoutSignalSaysSoBesideTheBox() async {
        let station = StationController()
        await station.decoders.decodeSelection(decoderID: "cw")
        XCTAssertTrue(station.decoders.boxResults.isEmpty)
        XCTAssertTrue(station.decoders.lastResult?.hasPrefix("Draw a box") ?? false)
    }
}
#endif
