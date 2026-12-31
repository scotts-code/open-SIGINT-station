// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTIdentify
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Band Plan window's search, view, editing and tuning, without drawing.
@MainActor
final class BandPlanWindowTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: "BandPlanWindowTests")
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel() -> BandPlanWindowModel {
        BandPlanWindowModel(controller: StationController(drivers: [SimulatedReceiverDriver()], profileDirectory: directory.appendingPathComponent("Profiles"),
                                                          recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                                                          sessionURL: directory.appendingPathComponent("session.json")),
                            defaults: UserDefaults(suiteName: "BandPlanWindowTests") ?? .standard)
    }

    func testSearch() async throws {
        let model = makeModel()
        func names(_ text: String, _ tag: BandPlanSearch.TagChoice = .all) -> [String] {
            model.search = BandPlanSearch(text: text, tag: tag)
            return model.result.entries.map(\.name)
        }
        XCTAssertEqual(names("marine 16"), ["Distress and calling"])
        XCTAssertEqual(names("ads-b").first, "ADS-B")
        XCTAssertEqual(names("mars").count, 12)
        let ale = try XCTUnwrap(model.plan.channels.first { $0.name == "MARS ALE" })
        XCTAssertEqual(BandBarDetails(ale, plan: model.plan).basis, "From listeners' logs, not an official list")
        XCTAssertTrue(names("railroad").contains("Train telemetry, rear to front"), "Found by its tag's other words")
        XCTAssertEqual(names("146.52").first, "FM simplex calling")
        XCTAssertEqual(names("518 kHz").first, "NAVTEX")
        XCTAssertTrue(names("20m").contains("20 meter amateur"))
        XCTAssertTrue(names("20 m").contains("20 meter amateur"))
        XCTAssertEqual(names("tv channel 7").first, "TV channel 7")
        XCTAssertEqual(names("no such thing"), [])
        XCTAssertNil(model.result.lit, "With no match, nothing is grayed out")
        XCTAssertEqual(names("weather", .tag("Satellite")).filter { $0.contains("GOES") }.count, 1)
    }

    func testRecentSearches() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = makeModel().controller
        let model = BandPlanWindowModel(controller: controller, defaults: defaults)
        XCTAssertEqual(model.recentSearches, [])
        model.search.text = "mar"
        XCTAssertEqual(model.recentSearches, [], "Typing alone is not kept")
        model.search.text = " marine 16 "
        model.open(try XCTUnwrap(model.result.entries.first))
        model.search.text = "railroad"
        model.rememberSearch()
        model.search.text = "Marine 16"
        model.rememberSearch()
        XCTAssertEqual(model.recentSearches, ["Marine 16", "railroad"])
        model.search.text = ""
        model.rememberSearch()
        model.pick(tag: "Ships")
        model.searchAgain("railroad")
        XCTAssertEqual(model.search, BandPlanSearch(text: "railroad"))
        XCTAssertEqual(BandPlanWindowModel(controller: controller, defaults: defaults).recentSearches, ["railroad", "Marine 16"])
        for i in 0 ..< 20 { model.searchAgain("ch \(i)") }
        XCTAssertEqual(model.recentSearches.count, BandPlanWindowModel.recentsLimit)
        model.clearRecentSearches()
        XCTAssertEqual(BandPlanWindowModel(controller: controller, defaults: defaults).recentSearches, [])
    }

    func testTagsLightUpAndSort() async throws {
        let model = makeModel()
        XCTAssertEqual(model.result.title, "Bands in view")
        XCTAssertNil(model.result.lit)
        model.pick(tag: "Trains")
        XCTAssertEqual(model.result.lit?.count, 4)
        XCTAssertEqual(model.result.title, "4 entries, highlighted")
        model.pick(tag: "Ships")
        XCTAssertGreaterThan(try XCTUnwrap(model.result.lit).count, model.result.entries.count, "Plain channels light up but are not listed")
        model.search.sort = .name
        let names = model.result.entries.map { $0.name.lowercased() }
        XCTAssertEqual(names.first, names.min())
        for name in (model.store.table.tags ?? [:]).keys {
            model.pick(tag: name)
            XCTAssertFalse(model.result.entries.isEmpty, name)
        }
    }

    func testTheViewStaysInItsLimits() async {
        var view = BandPlanView()
        view.show(BandPlanView.limits)
        view.zoom(by: 0.5)
        XCTAssertEqual(view.low, 10e3, accuracy: 1)
        XCTAssertEqual(view.high, 6e9, accuracy: 10)
        view.pan(by: 3)
        XCTAssertEqual(view.high, 6e9, accuracy: 10)
        view.show(14e6 ... 14.35e6)
        let there = view.frequency(atFraction: 0.25)
        view.zoom(by: 2, at: 0.25)
        XCTAssertEqual(view.frequency(atFraction: 0.25), there, accuracy: 1)
        XCTAssertEqual(view.fraction(of: there), 0.25, accuracy: 1e-6)
        for _ in 0 ..< 40 { view.zoom(by: 2) }
        XCTAssertGreaterThan(view.high, view.low)
        for range in [BandPlanView.limits, 3e6 ... 30e6, 14e6 ... 14.35e6, view.range] {
            view.show(range)
            XCTAssertGreaterThan(view.ticks.count, 3)
            XCTAssertLessThan(view.ticks.count, 60)
        }
        XCTAssertEqual(BandPlanView.label(24e3), "24 kHz")
        XCTAssertEqual(BandPlanView.label(14.074e6), "14.074 MHz")
    }

    func testEveryEntryCanBeOpened() async {
        let model = makeModel()
        for entry in model.plan.all {
            model.open(entry)
            XCTAssertEqual(model.selected?.id, entry.id)
            let inView = entry.upperHz >= model.view.low - 1 && entry.lowerHz <= model.view.high + 1
            XCTAssertTrue(inView, entry.name)
        }
        let ids = (model.plan.all).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testAddEditRevertAndKeep() async throws {
        let model = makeModel()
        model.startAdding(.channel)
        model.draft?.name = "Club net"
        model.draft?.lower = "146.55"
        model.draft?.upper = "wide"
        model.saveDraft()
        XCTAssertNotNil(model.draftProblem)
        model.draft?.upper = "16"
        model.draft?.mode = "nfm"
        model.draft?.tags = "amateur, Club, club"
        model.saveDraft()
        XCTAssertNil(model.draft)
        let added = try XCTUnwrap(model.selected)
        XCTAssertEqual(added.tags, ["Amateur", "Club", "club"])
        XCTAssertTrue(model.store.tagNames.contains("Club"))
        XCTAssertEqual(model.controller.usualListening(at: 146.55e6)?.entry, "Club net")
        XCTAssertEqual(BandBarDetails(added, plan: model.plan).basis, "Your own entry")

        // Moving FT8 keeps where its signals sit above the dial.
        let ft8 = try XCTUnwrap(model.plan.channels.first { $0.name == "FT8" && $0.channelHertz == 14.074e6 })
        model.startEditing(ft8)
        model.draft?.lower = "14.090"
        model.saveDraft()
        let moved = try XCTUnwrap(model.selected)
        XCTAssertEqual(moved.id, ft8.id)
        XCTAssertEqual(moved.lowerHz, 14.090e6, accuracy: 0.5)
        XCTAssertEqual(moved.upperHz, 14.093e6, accuracy: 0.5)
        XCTAssertNotNil(model.builtInText(for: moved))

        let again = makeModel()
        XCTAssertEqual(again.store.edits, model.store.edits, "Kept on disk")
        again.search.tag = .own
        XCTAssertEqual(again.result.entries.count, 2)
        again.revert(try XCTUnwrap(again.plan.channels.first { $0.id == ft8.id }))
        XCTAssertEqual(again.plan.channels.first { $0.id == ft8.id }, ft8)
        again.revert(try XCTUnwrap(again.plan.mine.first { $0.id == added.id }))
        XCTAssertNil(again.selected)
        XCTAssertEqual(again.store.edits, [])
    }

    func testAllocationBandsCanBeChanged() async throws {
        let model = makeModel()
        let filler = try XCTUnwrap(model.plan.bands.first(where: \.isFiller))
        model.startEditing(filler)
        model.draft?.name = "Renamed"
        model.saveDraft()
        XCTAssertEqual(model.plan.bands.filter { $0.id == filler.id }.map(\.name), ["Renamed"])
        model.revert(try XCTUnwrap(model.selected))
        XCTAssertEqual(model.selected, filler)
    }

    func testPrivateBandsCannotBeEdited() async throws {
        let model = makeModel()
        for entry in model.plan.bands where entry.bandKind == "private" {
            model.startEditing(entry)
            XCTAssertNil(model.draft, entry.name)
        }
        // An entry of the user's own there does not lift the block.
        model.store.save(BandPlanEdit(kind: .channel, name: "Mine", megahertz: 1_950, widthkHz: 12.5, mode: "nfm"))
        XCTAssertNil(model.controller.usualListening(at: 1_950e6))
        XCTAssertNotNil(model.controller.listenRefusal(at: 1_950e6))
    }

    func testAnUnreadableFileIsKept() async throws {
        let url = directory.appendingPathComponent("band-plan-edits.json")
        try Data("not json".utf8).write(to: url)
        let store = BandPlanStore(url: url)
        XCTAssertNotNil(store.problem)
        store.save(BandPlanEdit(kind: .channel, name: "New", megahertz: 7))
        XCTAssertNil(store.problem)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("band-plan-edits") }
        XCTAssertEqual(files.count, 2)
    }

    func testImportCountsAndMerges() async throws {
        let store = BandPlanStore(url: nil)
        let one = BandPlanEdit(kind: .channel, name: "One", megahertz: 7)
        store.save(one)
        var changed = one
        changed.name = "Uno"
        let file = BandPlanEdits(entries: [changed, BandPlanEdit(kind: .channel, name: "Two", megahertz: 8)])
        XCTAssertEqual(store.effect(of: file).new, 1)
        XCTAssertEqual(store.effect(of: file).replaced, 1)
        store.merge(file)
        XCTAssertEqual(store.edits.map(\.name), ["Uno", "Two"])
        XCTAssertEqual(store.effect(of: file).new, 0)
        XCTAssertEqual(store.effect(of: file).replaced, 0)
    }

    func testReceiversAndGaps() async {
        let hf = BandPlanReceiver(id: "a", name: "A", ranges: [150e3 ... 240e6, 420e6 ... 1.9e9])
        XCTAssertEqual(BandPlanReceiver.unreachable(by: [hf]).count, 3)
        XCTAssertEqual(BandPlanReceiver.unreachable(by: []), [])
        XCTAssertEqual(BandPlanReceiver.unreachable(by: [hf, BandPlanReceiver(id: "b", name: "B", ranges: [])]), [])
        XCTAssertEqual(hf.rangeText, "150 kHz to 240 MHz and 420 MHz to 1900 MHz")
    }

    func testOutOfRangeIsSaidInWords() async throws {
        let duo = BandPlanReceiver(id: "a", name: "RSPduo", ranges: [1e3 ... 1e9, 1e9 ... 2e9])
        let dongle = BandPlanReceiver(id: "b", name: "Dongle", ranges: [150e3 ... 240e6, 420e6 ... 1.9e9])
        let unknown = BandPlanReceiver(id: "c", name: "Other", ranges: [])
        func text(_ stretch: ClosedRange<Double>, _ receivers: [BandPlanReceiver]) -> String? { BandPlanReceiver.outOfRangeText(stretch, receivers) }
        XCTAssertNil(text(0.9e9 ... 1.1e9, [duo]))
        XCTAssertNil(text(1.9e9 ... 2e9, [duo]), "Up to the limit is in range")
        XCTAssertEqual(text(2.4e9 ... 2.5e9, [duo]), "Out of range for RSPduo.")
        XCTAssertEqual(text(1.98e9 ... 2.1e9, [duo]), "Partly out of range for RSPduo.")
        XCTAssertEqual(text(300e6 ... 300e6, [duo, dongle]), "Out of range for Dongle.", "A single frequency")
        XCTAssertEqual(text(2.4e9 ... 2.5e9, [duo, dongle, unknown]), "Out of range for RSPduo and Dongle.")
        XCTAssertNil(text(2.4e9 ... 2.5e9, []))
        XCTAssertNil(text(2.4e9 ... 2.5e9, [unknown]))
    }

    func testOnlyInRange() async throws {
        let model = makeModel(), plan = model.plan, words = model.store.table.tags ?? [:]
        let radio = BandPlanReceiver(id: "a", name: "A", ranges: [1e6 ... 500e6])
        func result(_ text: String, _ receivers: [BandPlanReceiver]?, _ tag: BandPlanSearch.TagChoice = .all) -> BandPlanSearch.Result {
            BandPlanSearch(text: text, tag: tag).result(in: plan, words: words, view: 400e6 ... 2e9, inRangeOf: receivers)
        }
        let off = result("", nil), on = result("", [radio])
        XCTAssertNil(off.lit)
        XCTAssertTrue(off.entries.contains { $0.lowerHz > 500e6 })
        XCTAssertTrue(on.entries.allSatisfy { $0.lowerHz < 500e6 })
        XCTAssertTrue(on.entries.contains { $0.upperHz > 500e6 }, "TV 14 to 36 is partly in range")
        XCTAssertNil(on.found)
        let lit = try XCTUnwrap(on.lit)
        XCTAssertEqual(plan.channels.filter { lit.contains($0.id) }.count, plan.channels.filter { $0.upperHz > 1e6 && $0.lowerHz < 500e6 }.count)
        // With a search, a tag and a frequency.
        XCTAssertFalse(result("ads-b", nil).entries.isEmpty)
        XCTAssertTrue(result("ads-b", [radio]).entries.isEmpty)
        XCTAssertNotNil(result("ads-b", [radio]).lit)
        XCTAssertLessThan(result("", [radio], .tag("Satellite")).entries.count, result("", nil, .tag("Satellite")).entries.count)
        XCTAssertEqual(result("146.52", [radio]).entries.first?.name, "FM simplex calling")
        XCTAssertEqual(result("", [BandPlanReceiver(id: "b", name: "B", ranges: [])]).entries, off.entries, "Unknown limits rule nothing out")

        XCTAssertFalse(model.onlyInRange)
        model.onlyInRange = true
        XCTAssertTrue(makeModel().onlyInRange, "Remembered")
        XCTAssertNil(model.result.lit, "No receiver is attached")
    }

    func testOnlyInView() async throws {
        let model = makeModel()
        XCTAssertFalse(model.onlyInView)
        model.view.show(144e6 ... 163e6)
        let shown = model.view.range
        model.search.text = "marine"
        let everywhere = model.result
        model.onlyInView = true
        let here = model.result
        XCTAssertFalse(here.entries.isEmpty)
        XCTAssertLessThan(here.entries.count, everywhere.entries.count)
        XCTAssertTrue(here.entries.allSatisfy { $0.upperHz >= shown.lowerBound && $0.lowerHz <= shown.upperBound })
        XCTAssertEqual(here.title, everywhere.title + ", \(here.entries.count) in view")
        XCTAssertEqual(here.lit, everywhere.lit, "the rest stays lit")

        // Going through the results keeps the list as it is.
        for entry in here.entries {
            model.open(entry)
            XCTAssertEqual(model.selected?.id, entry.id)
            XCTAssertEqual(model.result.entries, here.entries)
        }
        XCTAssertEqual(model.view.range, shown)

        model.search.text = "7.074"
        XCTAssertTrue(model.result.entries.isEmpty)
        XCTAssertEqual(model.result.title, "At 7.074 MHz, not in view")
        model.search.text = "146.52"
        XCTAssertEqual(model.result.title, "At 146.52 MHz")
        XCTAssertFalse(model.result.entries.isEmpty)
        model.search.text = ""
        XCTAssertEqual(model.result.title, "Bands in view")

        XCTAssertTrue(makeModel().onlyInView, "Remembered")
        model.onlyInView = false
        model.open(try XCTUnwrap(everywhere.entries.first))
        XCTAssertNotEqual(model.view.range, shown, "otherwise a click goes there")
    }

    func testDeletingAsksFirst() async throws {
        let model = makeModel()
        model.store.save(BandPlanEdit(kind: .channel, name: "Club repeater", megahertz: 146.94))
        model.store.save(BandPlanEdit(kind: .channel, name: "Beacon", megahertz: 1296.1))
        let club = try XCTUnwrap(model.plan.mine.first { $0.name == "Club repeater" })
        let beacon = try XCTUnwrap(model.plan.mine.first { $0.name == "Beacon" })
        model.select(beacon)
        model.askToRemove(club)
        XCTAssertEqual(model.plan.mine.count, 2, "only asked")
        XCTAssertEqual(model.toRemove, club)
        XCTAssertEqual(BandPlanWindowModel.removeQuestion(club), "Delete \u{201C}Club repeater\u{201D}?")
        model.revert(club)
        XCTAssertEqual(model.plan.mine, [beacon])
        XCTAssertEqual(model.selected, beacon, "another entry stays selected")
        XCTAssertEqual(model.status, "Entry deleted.")

        let band = try XCTUnwrap(model.plan.bands.first { $0.name == "20 meter amateur" })
        model.toRemove = nil
        model.askToRemove(band)
        XCTAssertNil(model.toRemove, "built-in entries can't be deleted")
        model.startEditing(band)
        model.draft?.name = "Twenty"
        model.saveDraft()
        let changed = try XCTUnwrap(model.plan.bands.first { $0.id == band.id })
        model.askToRemove(changed)
        XCTAssertEqual(BandPlanWindowModel.removeQuestion(changed), "Revert \u{201C}Twenty\u{201D} to the built-in entry?")
        model.revert(changed)
        XCTAssertEqual(model.plan.bands.first { $0.id == band.id }, band)
        XCTAssertEqual(model.status, "The built-in entry is back.")
    }

    func testListedEntriesToExport() async throws {
        let model = makeModel()
        let one = BandPlanEdit(kind: .channel, name: "Club repeater", megahertz: 146.94, tags: ["Repeaters"])
        let two = BandPlanEdit(kind: .channel, name: "Beacon", megahertz: 1296.1)
        model.store.save(one)
        model.store.save(two)
        func listed() -> [String] { model.store.edits(in: model.result.entries).map(\.name) }
        model.search.tag = .own
        XCTAssertEqual(listed(), ["Club repeater", "Beacon"])
        model.search.text = "club"
        XCTAssertEqual(listed(), ["Club repeater"])
        model.search = BandPlanSearch(text: "marine 16")
        XCTAssertFalse(model.result.entries.isEmpty)
        XCTAssertEqual(listed(), [], "Built-in entries are not exported")
    }

    func testTuneAndListenHere() async throws {
        let model = makeModel(), controller = model.controller
        XCTAssertEqual(model.tuneRefusal, "Open a receiver to tune from here.")
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.flatMap(\.devices).first)
        controller.open(device)
        defer { controller.close() }
        XCTAssertEqual(model.receivers.first?.receiving.count, controller.channelSettings.count)
        let before = controller.displayedSettings?.centerFrequencyHz
        let ft8 = try XCTUnwrap(model.plan.channels.first { $0.name == "FT8" && $0.channelHertz == 7.074e6 })
        model.open(ft8)
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, before, "Browsing never tunes")
        XCTAssertNil(model.tuneRefusal)
        model.tuneHere()
        XCTAssertTrue(try XCTUnwrap(model.receivers.first?.receiving.first).contains(7.074e6))
        XCTAssertFalse(controller.audio.enabled)
        model.listenHere()
        XCTAssertTrue(controller.audio.enabled)
        XCTAssertEqual(controller.audio.demod.mode, .usb)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.074e6)
        // A VLF station, below the receiver's half span.
        let navy = try XCTUnwrap(model.plan.channels.first { $0.name == "Navy NAA" })
        model.open(navy)
        model.tuneHere()
        XCTAssertTrue(try XCTUnwrap(model.receivers.first?.receiving.first).contains(24e3))
    }
}
#endif
