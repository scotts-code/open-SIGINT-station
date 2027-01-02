// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTDetect
import SIGINTMemories
import SIGINTSDRplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Saving, jumping, Go Back and the Memory bar. Every station is made up.
@MainActor
final class MemoriesTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func listening() throws -> StationController {
        let controller = makeController()
        controller.listenZoom.receiverFollowsListen = false
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        return controller
    }

    private func save(_ controller: StationController, _ name: String, _ hertz: Double, _ mode: String = "nfm",
                      _ change: (inout Memory) -> Void = { _ in }) throws -> Memory {
        var memory = Memory(station: Station(name: name, frequencyHz: hertz, mode: mode))
        change(&memory)
        let filled = memory
        return try XCTUnwrap(controller.memories.change { $0.save(filled) })
    }

    func testSavingHoldsTheSoundAndOnlyWhatIsTicked() async throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        controller.setListenMode(.analog(.usb))
        controller.setVFO(center + 100_000)
        controller.setFilterWidth(2_400)
        controller.audio.demod.squelchDB = -80
        controller.newMemory()
        var draft = try XCTUnwrap(controller.memories.draft)
        XCTAssertFalse(draft.keepsRate || draft.keepsGain || draft.keepsZoom)
        draft.newBank = "Ham"
        draft.quick = 2
        controller.save(draft)
        XCTAssertNil(controller.memories.draft)
        let saved = try XCTUnwrap(controller.memories.current)
        XCTAssertEqual(saved.label, "M01")
        XCTAssertEqual(saved.station.name, StationController.usualName(saved.station), "a memory always gets a name")
        XCTAssertEqual(saved.sound, .init(filterHz: 2_400, squelchDB: -80, agc: controller.audio.demod.agc.rawValue))
        XCTAssertNil(saved.sampleRate)
        XCTAssertNil(saved.gain)
        XCTAssertEqual(controller.memories.book.banks.map(\.name), ["Ham"])
        XCTAssertEqual(controller.memories.book.quickNumber(of: saved.id), 2)
        XCTAssertNil(controller.movedFromMemory)
        // It is there again after a relaunch.
        XCTAssertEqual(makeController().memories.book, controller.memories.book)

        controller.setAudioEnabled(false)
        XCTAssertNotNil(controller.saveMemoryRefusal)
        controller.newMemory()
        XCTAssertNil(controller.memories.draft)
    }

    func testAJumpInsideTheSpanMovesOnlyListen() async throws {
        let controller = try listening()
        defer { controller.close() }
        let settings = controller.channelSettings
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        controller.setListenMode(.analog(.am))
        controller.setVFO(center)
        controller.audio.volume = 0.25
        let memory = try save(controller, "Near", center + 200_000, "usb") { $0.sound = .init(filterHz: 2_700, squelchDB: -70, agc: "slow") }
        controller.jump(toMemory: memory.id)
        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, center + 200_000)
        XCTAssertEqual(controller.audio.mode, .analog(.usb))
        XCTAssertEqual(controller.audio.demod.bandwidth, 2_700)
        XCTAssertEqual(controller.audio.demod.squelchDB, -70)
        XCTAssertEqual(controller.audio.demod.agc, .slow)
        XCTAssertEqual(controller.memories.notice?.text, "Only Listen moved; the receiver already covers this.")
        XCTAssertNil(controller.movedFromMemory)

        controller.audio.volume = 0.75
        controller.goBackFromMemory()
        XCTAssertEqual(controller.audio.demod.vfoFrequency, center)
        XCTAssertEqual(controller.audio.mode, .analog(.am))
        XCTAssertEqual(controller.audio.volume, 0.75, "the volume is never part of a jump")
        XCTAssertNil(controller.memories.place)
        XCTAssertFalse(controller.memories.canGoBack)
    }

    func testAFarJumpRetunesAndGoesBack() async throws {
        let controller = try listening()
        defer { controller.close() }
        let old = controller.channelSettings
        let vfo = controller.audio.demod.vfoFrequency
        let memory = try save(controller, "Far", old[0].centerFrequencyHz + 20e6, "nfm")
        controller.jump(toMemory: memory.id)
        XCTAssertTrue(controller.canListen(at: memory.station.frequencyHz))
        XCTAssertEqual(controller.audio.demod.vfoFrequency, memory.station.frequencyHz)
        let text = try XCTUnwrap(controller.memories.notice?.text)
        XCTAssertTrue(text.hasPrefix("The receiver retuned to "), text)
        // What the memory doesn't hold is as it was.
        XCTAssertEqual(controller.channelSettings[0].gain, old[0].gain)
        XCTAssertEqual(controller.channelSettings[0].sampleRate, old[0].sampleRate)
        controller.goBackFromMemory()
        XCTAssertEqual(controller.channelSettings, old)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, vfo)
    }

    func testSampleRateAndGainComeBackAndOtherGainsAreLeftOut() async throws {
        let controller = try listening()
        defer { controller.close() }
        let profile = try XCTUnwrap(controller.activeProfile)
        let old = controller.channelSettings[0]
        let mode = try XCTUnwrap(profile.mode(named: old.modeName))
        let rate = try XCTUnwrap([1e6, 2e6, 4e6, 5e6, 8e6].first { $0 != old.sampleRate && mode.sampleRates.supports($0) })
        let model = profile.model ?? profile.name
        let memory = try save(controller, "All", old.centerFrequencyHz, "am") {
            $0.sampleRate = rate
            $0.gain = .init(receiverModel: model, fixedDB: 7, options: [SDRplayConfiguration.Option.biasT: 1])
        }
        controller.jump(toMemory: memory.id)
        XCTAssertEqual(controller.displayedSettings?.sampleRate, rate)
        XCTAssertEqual(controller.displayedSettings?.gain, .fixed(dB: 7))
        XCTAssertNil(controller.displayedSettings?.driverOptions?[SDRplayConfiguration.Option.biasT], "never a voltage on the antenna")
        controller.goBackFromMemory()
        XCTAssertEqual(controller.channelSettings[0], old)

        let other = try save(controller, "Other radio", old.centerFrequencyHz, "am") {
            $0.gain = .init(receiverModel: "Example SDR", fixedDB: 3, options: [:])
            $0.inputName = "Example input"
            $0.sampleRate = 123
        }
        controller.jump(toMemory: other.id)
        XCTAssertEqual(controller.channelSettings[0], old)
        let text = try XCTUnwrap(controller.memories.notice?.text)
        for part in ["Example SDR", "Example input", "can't run at the saved"] { XCTAssertTrue(text.contains(part), text) }
    }

    func testTheDecoderAMemoryStartedStopsWithTheNextJump() async throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        controller.decoders.settings.cwLive = true
        let rtty = try save(controller, "RTTY", center, "lsb") { $0.decoder = "rtty" }
        let morse = try save(controller, "Morse", center, "cw") { $0.decoder = "cw" }
        controller.jump(toMemory: rtty.id)
        XCTAssertTrue(controller.decoders.settings.rttyLive)
        controller.jump(toMemory: morse.id)
        XCTAssertFalse(controller.decoders.settings.rttyLive)
        controller.goBackFromMemory()
        XCTAssertTrue(controller.decoders.settings.rttyLive)
        controller.jump(toMemory: morse.id)
        // The user's own one stays on, here and when leaving.
        XCTAssertNil(controller.memories.startedDecoder)
        XCTAssertTrue(controller.decoders.settings.cwLive)
    }

    func testTunedAwayReturnAndUpdate() async throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        let memory = try save(controller, "Here", center + 50_000, "am")
        controller.jump(toMemory: memory.id)
        controller.setVFO(center + 52_500)
        XCTAssertEqual(controller.movedFromMemory, "Moved 2.5 kHz up")
        controller.returnToMemory()
        XCTAssertNil(controller.movedFromMemory)
        controller.setListenMode(.analog(.usb))
        XCTAssertEqual(controller.movedFromMemory, "Mode is USB")
        controller.setVFO(center + 49_000)
        // Tuning alone never changes it, nor does the sheet before Save.
        controller.editMemory(memory.id)
        var draft = try XCTUnwrap(controller.memories.draft)
        XCTAssertEqual(draft.memory.station.frequencyHz, center + 50_000)
        controller.useCurrentSettings(in: &draft)
        XCTAssertEqual(draft.memory.station.frequencyHz, center + 49_000)
        XCTAssertEqual(controller.memories.book[memory.id], memory)
        controller.save(draft)
        XCTAssertNil(controller.movedFromMemory)
        let saved = try XCTUnwrap(controller.memories.book[memory.id])
        XCTAssertEqual(saved.station.frequencyHz, center + 49_000)
        XCTAssertEqual(saved.station.mode, "usb")
        XCTAssertNotNil(saved.sound)
        XCTAssertNil(saved.inputName, "only the parts it held")
        controller.memories.change { $0.removeMemory(memory.id) }
        XCTAssertNil(controller.memories.current)
        XCTAssertNil(controller.movedFromMemory)
    }

    func testOutOfReachIsSaidAndSkipped() async throws {
        let controller = makeController()
        let far = try save(controller, "Far up", 900e9)
        XCTAssertEqual(controller.memoryRefusal(far.station), "no receiver open")
        let open = try listening()
        defer { open.close() }
        let near = try save(open, "Near", try XCTUnwrap(open.displayedSettings).centerFrequencyHz)
        let refusal = try XCTUnwrap(open.memoryRefusal(far.station))
        XCTAssertTrue(refusal.hasPrefix("above this receiver's "), refusal)
        let before = open.channelSettings
        open.jump(toMemory: far.id)
        XCTAssertEqual(open.channelSettings, before)
        XCTAssertNil(open.memories.place)
        open.stepMemory(1)
        XCTAssertEqual(open.memories.current?.id, near.id)
        open.stepMemory(1)
        XCTAssertEqual(open.memories.current?.id, near.id)
    }

    func testAListStationAndStepping() async throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        let first = try save(controller, "One", center), second = try save(controller, "Two", center + 10_000)
        let station = Station(name: "On a list", frequencyHz: center + 20_000, mode: "am")
        controller.memories.change { $0.add([ImportedStation(id: 0, station: station)], from: "x.csv", to: .list(name: "Club", replacing: nil)) }
        let list = try XCTUnwrap(controller.memories.book.lists.first)
        controller.jump(toMemory: first.id)
        controller.jump(to: station, onList: list.id)
        XCTAssertTrue(controller.memories.currentIsFromList)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, center + 20_000)
        controller.stepMemory(1)
        XCTAssertEqual(controller.memories.current?.id, second.id, "the steps go on from the last memory")

        controller.memories.openList = .init(id: list.id)
        controller.copyToMemories(station, from: list.id)
        XCTAssertNil(controller.memories.draft, "one sheet at a time")
        controller.memories.listClosed()
        controller.save(try XCTUnwrap(controller.memories.draft))
        XCTAssertEqual(controller.memories.book.memories.last?.station, station)
        XCTAssertEqual(controller.memories.current?.id, second.id, "a copy doesn't move Listen")
    }

    // MARK: Import

    func testImportTicksAndAnswers() async throws {
        let controller = makeController()
        _ = try save(controller, "Mine", 146.52e6)
        controller.memories.change { $0.add([], from: "a.csv", to: .list(name: "Club repeaters 2025", replacing: nil)) }
        let url = directory.appendingPathComponent("Club_repeaters_2026.csv")
        try Data("Name,Frequency,Mode\nExample Hill,146.835,FM\nCalling,146.52,FM\nExample Air,122.85,FM\n".utf8).write(to: url)
        controller.memories.openFile(url)
        var work = try XCTUnwrap(controller.memories.importing)
        XCTAssertEqual(work.listName, "Club repeaters 2026")
        XCTAssertEqual(work.replacing, controller.memories.book.lists[0].id, "last year's list")
        XCTAssertEqual(work.chosen, [0, 1, 2])
        work.target = .memories
        XCTAssertEqual(work.chosen, [0, 2], "what is there already starts unticked")
        XCTAssertEqual(work.owned[1]?.station.name, "Mine")
        XCTAssertEqual(work.questions[2]?.other, "am")
        controller.memories.finish(work)
        XCTAssertEqual(controller.memories.book.memories.map(\.station.name), ["Mine", "Example Hill", "Example Air"])
        XCTAssertEqual(controller.memories.book.memories.last?.station.mode, "nfm", "never changed by itself")
        XCTAssertEqual(controller.memoryChoiceName, "Club repeaters 2026")
        // Kept once, so not asked again.
        controller.memories.openFile(url)
        XCTAssertEqual(controller.memories.importing?.questions, [:])

        work.changedModes = [2]
        XCTAssertEqual(work.result.last?.station.mode, "am")
        let exported = try StationFile.read(controller.exportedMemories())
        XCTAssertEqual(exported.stations.map(\.station.name), ["Example Hill", "Example Air"])

        try Data("nothing".utf8).write(to: url)
        controller.memories.openFile(url)
        XCTAssertNotNil(controller.memories.importProblem)
    }

    // MARK: Memory bar

    private func layout(_ stations: [BarStation], width: Double = 1_050) -> MemoryBarLayout {
        // 1 kHz a point.
        MemoryBarLayout(stations, lowHz: 100e6, highHz: 100e6 + width * 1_000, width: width) { Double($0.count) * 6 }
    }

    private func bar(_ name: String, _ x: Double, list: UUID? = nil) -> BarStation {
        BarStation(id: name, memory: Memory(number: 3, station: Station(name: name, frequencyHz: 100e6 + x * 1_000, mode: "nfm")), listID: list)
    }

    func testFlagsShortenThenShareAPlace() async {
        XCTAssertEqual(layout([bar("Example Hill", 200), bar("Example Lake", 400)]).flags.map(\.label), ["M03 Example Hill", "M03 Example Lake"])
        XCTAssertEqual(layout([bar("Example Hill", 200), bar("Example Lake", 270)]).flags.map(\.label), ["M03", "M03 Example Lake"])
        let shared = layout([bar("A", 200), bar("B", 220), bar("C", 300, list: UUID())])
        XCTAssertEqual(shared.flags.map(\.label), ["2 here", "C"])
        XCTAssertEqual(shared.flag(at: 205)?.stations.map(\.id), ["A", "B"])
        XCTAssertTrue(shared.flags[1].isFromLists)
        XCTAssertNil(shared.flag(at: 600))
        // Under the tag, and off the screen.
        XCTAssertEqual(layout([bar("A", 20), bar("B", 2_000)]).flags, [])
        let edge = layout([bar("Example Hill", 1_045)]).flags[0]
        XCTAssertEqual(edge.label, "M03")
        XCTAssertLessThanOrEqual(edge.upper, 1_050)
    }

    func testTheBarShowsTheBanksAndListsPicked() async throws {
        let controller = try listening()
        defer { controller.close() }
        // The bar goes by the captured span.
        for _ in 0 ..< 100 where controller.captureRate == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let center = try XCTUnwrap(controller.captureCenter)
        func isShown() -> Bool { controller.barGeometry(height: 400).bars.contains(.memories) }
        XCTAssertFalse(isShown())
        let bank = try XCTUnwrap(controller.memories.change { $0.addBank(named: "Ham") })
        _ = try save(controller, "Far", center + 50e6)
        XCTAssertFalse(isShown())
        _ = try save(controller, "Near", center) { $0.banks = [bank.id] }
        XCTAssertTrue(isShown())
        controller.memories.change { $0.setBank(bank.id, onBar: false) }
        XCTAssertFalse(isShown())
        controller.memories.change {
            $0.add([ImportedStation(id: 0, station: Station(name: "Listed", frequencyHz: center, mode: "nfm"))], from: "x", to: .list(name: "L", replacing: nil))
        }
        XCTAssertFalse(isShown(), "a list is off at first")
        let list = try XCTUnwrap(controller.memories.book.lists.first)
        controller.memories.change { $0.setList(list.id, onBar: true) }
        XCTAssertTrue(isShown())
        controller.waterfall.showMemories = false
        XCTAssertFalse(isShown())
    }

    func testAMemoryCanStartEveryLiveDecoderByItsNameInThePanel() {
        XCTAssertEqual(Set(MemoryDecoder.allCases.map(\.rawValue)), Set(PanelDecoder.all.map(\.id)))
        for decoder in PanelDecoder.all {
            XCTAssertEqual(MemoryDecoder(rawValue: decoder.id)?.name, decoder.name)
            XCTAssertEqual(MemoryDecoder(rawValue: decoder.id)?.path, decoder.isLive)
        }
    }

    func testADetectedSignalIsSavedWithoutMovingListen() throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        let (sound, settings) = (controller.audio, controller.channelSettings)

        let signal = (center + 50_000) ... (center + 53_000)
        controller.newMemory(of: signal, estimate: ModulationEstimate(modulation: .am, reason: "test"))
        let draft = try XCTUnwrap(controller.memories.draft)
        XCTAssertEqual(draft.memory.station.mode, "am")
        XCTAssertEqual(draft.memory.station.frequencyHz, center + 51_500)
        XCTAssertEqual(draft.memory.sound?.filterHz, DemodMode.am.defaultBandwidth)
        controller.save(draft)
        XCTAssertEqual(controller.memories.book.memories.count, 1)
        XCTAssertNil(controller.memories.current, "Listen isn't there")
        XCTAssertEqual(controller.audio, sound)
        XCTAssertEqual(controller.channelSettings, settings)
        // A private band can't be listened to, so nothing there is saved.
        controller.newMemory(of: 882e6 ... 882.03e6)
        XCTAssertNil(controller.memories.draft)
    }

    func testAMemoryFromAFileNamesIt() {
        var memory = Memory(station: Station(name: "Made up", frequencyHz: 145e6, mode: "nfm"))
        XCTAssertFalse(StationController.details(of: memory).contains("From"))
        memory.source = "club.csv"
        XCTAssertTrue(StationController.details(of: memory).hasSuffix("From “club.csv”"))
    }

    func testToneSquelchComesAndGoesWithAMemory() throws {
        let controller = try listening()
        defer { controller.close() }
        let center = try XCTUnwrap(controller.displayedSettings).centerFrequencyHz
        let toned = try save(controller, "Toned", center) { $0.toneSquelchHz = 100 }
        let plain = try save(controller, "Plain", center + 50_000)
        controller.jump(toMemory: toned.id)
        XCTAssertEqual(controller.audio.demod.toneSquelchHz, 100)
        XCTAssertTrue(try XCTUnwrap(controller.memories.notice).text.contains("opens only on tone 100.0 Hz"))
        XCTAssertNil(controller.movedFromMemory)
        XCTAssertEqual(controller.memoryOfNow().toneSquelchHz, 100)
        // The next one would stay silent with it.
        controller.jump(toMemory: plain.id)
        XCTAssertNil(controller.audio.demod.toneSquelchHz)
        controller.goBackFromMemory()
        XCTAssertEqual(controller.audio.demod.toneSquelchHz, 100)
        controller.audio.demod.toneSquelchHz = 123
        XCTAssertEqual(controller.movedFromMemory, "Tone squelch changed")
        controller.editMemory(toned.id)
        var draft = try XCTUnwrap(controller.memories.draft)
        controller.useCurrentSettings(in: &draft)
        controller.save(draft)
        XCTAssertEqual(controller.memories.book[toned.id]?.toneSquelchHz, 123)
    }

    // MARK: Undo

    func testUndoAndRedo() async throws {
        let desk = makeController().memories
        var steps: [MemoryEdit] = [], forgotten = 0
        desk.undoHooks = .init(register: { edit, _ in steps.append(edit) }, forget: { _ in forgotten += 1 })
        let memory = try XCTUnwrap(desk.change("Save Memory") { $0.save(Memory(station: Station(name: "One", frequencyHz: 7e6, mode: "am"))) })
        let bank = try XCTUnwrap(desk.change("New Bank") { $0.addBank(named: "Ham") })
        desk.change { $0.choose(.bank(bank.id)) }
        XCTAssertEqual(steps.map(\.name), ["Save Memory", "New Bank"], "the listed bank is no step")
        desk.change("Delete Memory") { $0.removeMemory(memory.id) }
        let deleted = try XCTUnwrap(steps.last)
        XCTAssertTrue(desk.apply(deleted, undo: true))
        XCTAssertEqual(desk.book[memory.id], memory)
        XCTAssertEqual(desk.book.choice, .bank(bank.id), "stays as it is")
        XCTAssertTrue(desk.apply(deleted, undo: false))
        XCTAssertNil(desk.book[memory.id])
        // Never over something changed since.
        desk.change("Rename Bank") { $0.renameBank(bank.id, to: "Travel") }
        XCTAssertFalse(desk.apply(deleted, undo: true))
        XCTAssertEqual(desk.book.bank(bank.id)?.name, "Travel")
        XCTAssertEqual(forgotten, 0)
        for i in 0 ..< MemoryEdit.limit { desk.change { $0.renameBank(bank.id, to: "Bank \(i)") } }
        XCTAssertEqual(forgotten, 4)
    }
}
#endif
