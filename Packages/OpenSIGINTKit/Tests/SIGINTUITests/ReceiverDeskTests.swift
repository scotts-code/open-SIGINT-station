// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTStation
@testable import SIGINTUI
import XCTest

/// Receivers of one model that are told apart by their serial numbers.
private struct BenchDriver: ReceiverDriver {
    let name = "Bench"
    var serials: [String?]
    var unavailableReason: String? { nil }

    func devices() throws -> [ReceiverDeviceInfo] {
        serials.enumerated().map { index, serial in
            ReceiverDeviceInfo(id: serial ?? "bench-\(index)", driverName: name, name: "SDRplay RSPduo", serialNumber: serial,
                               profileID: ReceiverProfile.rspduo.id)
        }
    }

    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        try SimulatedReceiver(profile: profile ?? .rspduo, deviceName: device.name, settings: settings, emitters: [])
    }
}

@MainActor
final class ReceiverDeskTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private let model = ReceiverProfile.rspduo.id

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("receiver-desk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private var profiles: ProfileStore { ProfileStore(directory: folder.appendingPathComponent("Profiles")) }

    private func station(_ serials: [String?], simulated: Bool = false) -> StationController {
        let drivers: [any ReceiverDriver] = [BenchDriver(serials: serials)] + (simulated ? [SimulatedReceiverDriver(emitters: [])] : [])
        let station = StationController(drivers: drivers, profileDirectory: profiles.directory,
                                        recordingsDirectory: folder.appendingPathComponent("Recordings"), historyRows: 16,
                                        sessionURL: folder.appendingPathComponent("session.json"))
        station.scanReceivers()
        return station
    }

    private func device(_ station: StationController, _ index: Int = 0) -> ReceiverDeviceInfo { station.catalog.flatMap(\.devices)[index] }

    /// What versions before receiver files left behind.
    private func saveEarlierData() throws {
        var lines = ReceiverOwnLines()
        lines.learn([SpectralLine(frequency: 7.2e6, levelDB: -80, heightDB: 20)], receiver: model, tunedTo: 7e6, sampleRate: 2e6)
        try JSONEncoder().encode(lines).write(to: folder.appendingPathComponent("receiver-own-lines.json"))
        try JSONEncoder().encode([model: [PlacedNotch(id: 1, frequency: 7.1e6)], "someone-elses": [PlacedNotch(id: 1, frequency: 3e6)]])
            .write(to: folder.appendingPathComponent("notches.json"))
        var profile = ReceiverProfile.rspduo
        profile.frequencyReference = .gpsdo(lockStatus: .locked)
        try profiles.save(profile)
        try profiles.save(LevelCalibration(conditions: CalibrationConditions(receiverID: model, gainDB: 30), tier: .signalGenerator,
                                           fullScaleDBm: [FrequencyPoint(frequencyHz: 7e6, value: -10)], uncertaintyDB: 1))
        var assignments = ChainAssignments()
        assignments.assign(chainID: "home", receiverID: model, inputName: "Tuner 1 50 ohm")
        try profiles.save(assignments)
    }

    private func contents() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in ["receiver-own-lines.json", "notches.json", "Profiles/level-calibrations.json", "Profiles/chain-assignments.json",
                     "Profiles/\(model).receiver.json"] { out[name] = try Data(contentsOf: folder.appendingPathComponent(name)) }
        return out
    }

    func testEarlierDataMovesInAndStaysAsABackup() async throws {
        try saveEarlierData()
        let before = try contents()
        let station = station(["UNIT-A"])
        station.open(device(station))
        let question = try XCTUnwrap(station.receivers.question)
        XCTAssertTrue(station.receivers.isAsking)
        XCTAssertNil(question.suggested)
        XCTAssertEqual(question.suggestedName, "RSPduo")
        XCTAssertEqual(ReceiverFileSummary.text(question.current),
                       "1 birdie, a frequency reference, 1 level calibration, 1 notch, the antenna and signal chain on each input")
        station.answerReceiverQuestion(.new(name: "Shack", keepEarlierData: true))
        XCTAssertFalse(station.receivers.isAsking)
        let file = try XCTUnwrap(station.receivers.open)
        XCTAssertTrue(file.isConfirmed)
        XCTAssertEqual(file.chains, ["Tuner 1 50 ohm": "home"])
        XCTAssertEqual(station.interference.ownLineCount, 1)
        XCTAssertEqual(station.notches.notches.map(\.frequency), [7.1e6])
        XCTAssertEqual(station.levelCalibrations.count, 1)
        XCTAssertEqual(station.currentFrequencyReference?.label, "GPSDO")
        XCTAssertEqual(station.calibrationUnitName, "Shack")

        // Changes go to the receiver's file; the old files stay as they were.
        station.notches.add(at: 7.3e6)
        station.interference.forgetOwnLines()
        station.setFrequencyReference(.rspduoInternal)
        station.close()
        XCTAssertEqual(try contents(), before)

        // Next time it is recognized, without a question. No serial number on disk.
        let again = self.station(["UNIT-A"])
        again.open(device(again))
        defer { again.close() }
        XCTAssertNil(again.receivers.question)
        XCTAssertEqual(again.receivers.open?.name, "Shack")
        XCTAssertEqual(again.notches.notches.map(\.frequency), [7.1e6, 7.3e6])
        XCTAssertEqual(again.interference.ownLineCount, 0)
        XCTAssertEqual(again.receivers.label(device(again)), "SDRplay RSPduo (Shack)")
        let text = try String(contentsOf: profiles.directory.appendingPathComponent("Receivers/shack.receiver-file.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("UNIT-A"))
    }

    func testTwoOfOneModelKeepTheirOwnDataAndSettings() async throws {
        try saveEarlierData()
        let station = station(["UNIT-A", "UNIT-B"])
        defer { station.close() }
        station.open(device(station, 0))
        station.answerReceiverQuestion(.new(name: "A", keepEarlierData: true))
        station.tune(to: 7.15e6)
        station.open(device(station, 1))
        // The second one starts empty: the earlier data went to the first.
        XCTAssertEqual(station.receivers.question?.current.tookEarlierData, false)
        XCTAssertEqual(station.receivers.question?.others.map(\.name), ["A"])
        station.answerReceiverQuestion(.new(name: "B", keepEarlierData: true))
        XCTAssertTrue(station.notches.notches.isEmpty)
        XCTAssertEqual(station.interference.ownLineCount, 0)
        XCTAssertTrue(station.levelCalibrations.isEmpty)
        XCTAssertNotEqual(station.currentFrequencyReference?.label, "GPSDO")
        XCTAssertNotEqual(station.channelSettings[0].centerFrequencyHz, 7.15e6)
        station.notches.add(at: 14e6)
        station.tune(to: 14.2e6)

        station.open(device(station, 0))
        XCTAssertNil(station.receivers.question)
        XCTAssertEqual(station.channelSettings[0].centerFrequencyHz, 7.15e6)
        XCTAssertEqual(station.notches.notches.map(\.frequency), [7.1e6])
        XCTAssertEqual(station.currentFrequencyReference?.label, "GPSDO")
        station.open(device(station, 1))
        XCTAssertEqual(station.channelSettings[0].centerFrequencyHz, 14.2e6)
        XCTAssertEqual(station.notches.notches.map(\.frequency), [14e6])
        station.saveSession()

        // At the next launch the one used last opens, not the first found.
        let next = self.station(["UNIT-A", "UNIT-B"])
        defer { next.close() }
        XCTAssertTrue(next.reopenLastReceiver())
        XCTAssertEqual(next.receivers.open?.name, "B")
        XCTAssertEqual(next.channelSettings[0].centerFrequencyHz, 14.2e6)
    }

    func testAskLaterKeepsWhatIsMeasuredAndAsksAgainNextTime() async throws {
        let station = station(["UNIT-A"])
        station.open(device(station))
        XCTAssertTrue(station.receivers.isAsking)
        station.receivers.putOffQuestion()
        station.notches.add(at: 7.3e6)
        // Opening it again in this run doesn't ask again.
        station.open(device(station))
        XCTAssertFalse(station.receivers.isAsking)
        XCTAssertEqual(station.receivers.files.count, 1)
        station.close()

        let next = self.station(["UNIT-A"])
        defer { next.close() }
        next.open(device(next))
        XCTAssertTrue(next.receivers.isAsking)
        XCTAssertEqual(next.notches.notches.count, 1)
        next.answerReceiverQuestion(.new(name: "A", keepEarlierData: true))
        XCTAssertEqual(next.notches.notches.count, 1)
    }

    func testTwoReceiversNotYetNamedAreNotMixedUp() async throws {
        let station = station(["UNIT-A", "UNIT-B"], simulated: true)
        defer { station.close() }
        station.open(device(station, 0))
        station.receivers.putOffQuestion()
        station.notches.add(at: 7.3e6)
        station.open(device(station, 1))
        XCTAssertTrue(station.receivers.isAsking)
        XCTAssertTrue(station.notches.notches.isEmpty)
        // Another receiver takes an open question with it.
        station.open(device(station, 2))
        XCTAssertFalse(station.receivers.isAsking)
        station.open(device(station, 0))
        XCTAssertEqual(station.notches.notches.map(\.frequency), [7.3e6])
    }

    func testSaysWhenTheFileCannotBeSaved() async throws {
        let station = station(["UNIT-A"])
        defer { station.close() }
        station.open(device(station))
        // A file where the folder was: writing fails, also for root.
        let directory = profiles.directory.appendingPathComponent("Receivers")
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        station.setFrequencyReference(.gpsdo(lockStatus: .locked))
        XCTAssertTrue(station.errorMessage?.hasPrefix("The file for RSPduo could not be saved") == true)
        XCTAssertEqual(station.currentFrequencyReference?.label, "GPSDO")
    }

    func testNotUsingTheEarlierDataLeavesItForAnotherReceiver() async throws {
        try saveEarlierData()
        let station = station(["UNIT-A", "UNIT-B"])
        defer { station.close() }
        station.open(device(station, 0))
        station.answerReceiverQuestion(.new(name: "A", keepEarlierData: false))
        XCTAssertTrue(station.notches.notches.isEmpty)
        XCTAssertTrue(station.levelCalibrations.isEmpty)
        XCTAssertNotEqual(station.currentFrequencyReference?.label, "GPSDO")
        station.open(device(station, 1))
        XCTAssertEqual(station.receivers.question?.current.tookEarlierData, true)
        station.answerReceiverQuestion(.new(name: "B", keepEarlierData: true))
        XCTAssertEqual(station.notches.notches.count, 1)
    }

    func testReceiversWithoutUsableSerialNumbersAreAskedAbout() async throws {
        for serials in [[nil], ["SAME", "SAME"]] as [[String?]] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("Profiles"))
            let first = station(serials)
            first.open(device(first))
            first.answerReceiverQuestion(.new(name: "A", keepEarlierData: true))
            first.tune(to: 7.15e6)
            // The answer holds for this run.
            first.open(device(first))
            XCTAssertNil(first.receivers.question)
            first.close()

            let next = station(serials)
            defer { next.close() }
            next.open(device(next))
            XCTAssertTrue(next.receivers.isAsking)
            let known = try XCTUnwrap(next.receivers.question?.suggested)
            next.answerReceiverQuestion(.known(known, name: "A"))
            XCTAssertEqual(next.receivers.files.map(\.name), ["A"])
            // Its own last settings are back.
            XCTAssertEqual(next.channelSettings[0].centerFrequencyHz, 7.15e6)
        }
    }

    func testAWrongAnswerCanBeCorrectedAndAReceiverRenamed() async throws {
        let station = station(["UNIT-A"])
        station.open(device(station))
        station.answerReceiverQuestion(.new(name: "A", keepEarlierData: true))
        let id = try XCTUnwrap(station.receivers.openID)
        station.receivers.askAgain()
        XCTAssertEqual(station.receivers.question?.suggested, id)
        station.answerReceiverQuestion(.known(id, name: "Attic"))
        XCTAssertEqual(station.receivers.open?.name, "Attic")
        station.receivers.askAgain()
        station.answerReceiverQuestion(.new(name: "Other", keepEarlierData: true))
        XCTAssertEqual(Set(station.receivers.files.map(\.name)), ["Attic", "Other"])
        station.close()
        // The serial number now stands for the corrected answer only.
        let next = self.station(["UNIT-A"])
        defer { next.close() }
        next.open(device(next))
        XCTAssertEqual(next.receivers.open?.name, "Other")
        XCTAssertNil(next.receivers.question)
    }

    /// It has the RSPduo's model, but must not take the RSPduo's data.
    func testTheSimulatedReceiverKeepsToItself() async throws {
        try saveEarlierData()
        let station = station(["UNIT-A"], simulated: true)
        defer { station.close() }
        station.open(device(station, 1))
        XCTAssertFalse(station.receivers.canAsk)
        XCTAssertFalse(station.receivers.isAsking)
        XCTAssertTrue(station.notches.notches.isEmpty)
        station.notches.add(at: 10e6)
        station.open(device(station, 0))
        XCTAssertTrue(station.receivers.isAsking)
        XCTAssertEqual(station.notches.notches.map(\.frequency), [7.1e6])
        XCTAssertEqual(station.interference.ownLineCount, 1)
    }

    func testTheLastSettingsFromBeforeMoveIn() async throws {
        let old = station(["UNIT-A"])
        old.open(device(old))
        old.tune(to: 9.5e6)
        old.close()
        old.saveSession()
        // As an older version left it: a session, and no receiver files.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Profiles"))
        let url = folder.appendingPathComponent("session.json")
        var session = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var source = try XCTUnwrap(session["source"] as? [String: Any])
        source["receiverFile"] = nil
        session["source"] = source
        try JSONSerialization.data(withJSONObject: session).write(to: url)
        let next = station(["UNIT-A"])
        defer { next.close() }
        XCTAssertTrue(next.reopenLastReceiver())
        XCTAssertEqual(next.channelSettings[0].centerFrequencyHz, 9.5e6)
        XCTAssertEqual(next.receivers.open?.lastUse?.channelSettings[0].centerFrequencyHz, 9.5e6)
    }

    // MARK: Settings > Receivers

    func testACopyLeavesOutWhatIsPersonalAndLoadsBack() async throws {
        try saveEarlierData()
        let station = station(["UNIT-A"])
        defer { station.close() }
        station.open(device(station))
        station.answerReceiverQuestion(.new(name: "Shack", keepEarlierData: true))
        let id = try XCTUnwrap(station.receivers.openID)
        station.tune(to: 7.15e6)
        station.saveSession()
        XCTAssertNil(station.renameReceiver(id, name: " Attic ", notes: "Bought used"))
        XCTAssertEqual(station.receivers.open?.name, "Attic")
        XCTAssertEqual(station.calibrationUnitName, "Attic")
        let file = try XCTUnwrap(station.receivers.open)
        XCTAssertNotNil(file.lastUse)
        let code = try XCTUnwrap(file.code)
        let data = try file.copyData()
        let text = String(decoding: data, as: UTF8.self)
        for hidden in [code, "UNIT-A", "Bought used", "lastUse", "lastOpened"] { XCTAssertFalse(text.contains(hidden), hidden) }

        for part in ReceiverFilePart.allCases { XCTAssertNil(station.forget(part, of: id)) }
        XCTAssertTrue(station.notches.notches.isEmpty)
        XCTAssertEqual(station.interference.ownLineCount, 0)
        XCTAssertTrue(station.levelCalibrations.isEmpty)
        XCTAssertNotEqual(station.currentFrequencyReference?.label, "GPSDO")
        let empty = try XCTUnwrap(station.receivers.open)
        XCTAssertFalse(ReceiverFilePart.allCases.contains(where: empty.has))
        XCTAssertEqual(empty.code, code)
        XCTAssertEqual(empty.notes, "Bought used")

        let copy = try station.receiverCopy(from: data, for: empty)
        // This Mac has no chain "home".
        XCTAssertFalse(copy.has(.connections))
        let parts = StationController.partsToLoad(copy, into: empty)
        XCTAssertEqual(parts, [.birdies, .frequencyReference, .levelCalibrations, .notches])
        XCTAssertNil(station.load(parts, from: copy, into: id))
        XCTAssertEqual(station.notches.notches.map(\.frequency), [7.1e6])
        XCTAssertEqual(station.interference.ownLineCount, 1)
        XCTAssertEqual(station.levelCalibrations.map(\.unitName), ["Attic"])
        XCTAssertEqual(station.currentFrequencyReference?.label, "GPSDO")
        XCTAssertEqual(station.receivers.open?.code, code)
        XCTAssertEqual(station.receivers.open?.notes, "Bought used")
    }

    func testACopyOfAnotherReceiverOffersOnlyItsClockPatterns() async throws {
        let station = station(["UNIT-A", "UNIT-B"])
        defer { station.close() }
        station.open(device(station, 0))
        station.answerReceiverQuestion(.new(name: "A", keepEarlierData: true))
        station.notches.add(at: 7.1e6)
        let pattern = ClockPattern(multiple: 7, clockHz: 24e6, centers: 108e6 ..< 330e6, confirmedFrequency: 222.3e6, confirmedCenter: 222e6)
        station.interference.save(pattern)
        let data = try XCTUnwrap(station.receivers.open).copyData()
        station.open(device(station, 1))
        station.answerReceiverQuestion(.new(name: "B", keepEarlierData: true))
        let mine = try XCTUnwrap(station.receivers.open)
        let copy = try station.receiverCopy(from: data, for: mine)
        XCTAssertTrue(copy.has(.notches))
        XCTAssertEqual(StationController.partsToLoad(copy, into: mine), [.clockPatterns])
        XCTAssertNil(station.load([.clockPatterns], from: copy, into: mine.id))
        XCTAssertEqual(station.interference.patterns, [pattern])
        XCTAssertTrue(station.notches.notches.isEmpty)

        // Changing one that isn't in use leaves the one in use alone.
        let first = try XCTUnwrap(station.receivers.files.first { $0.name == "A" })
        XCTAssertNil(station.forget(.clockPatterns, of: first.id))
        XCTAssertEqual(station.interference.patterns, [pattern])
        XCTAssertEqual(station.receivers.file(first.id)?.patterns, [])
        XCTAssertTrue(station.receivers.isTaken("a", except: mine.id))
        XCTAssertFalse(station.receivers.isTaken("B", except: mine.id))
    }

    func testCopiesThatCannotBeUsedSayWhy() async throws {
        let station = station(["UNIT-A"])
        defer { station.close() }
        station.open(device(station))
        let file = try XCTUnwrap(station.receivers.open)
        XCTAssertThrowsError(try station.receiverCopy(from: Data("{}".utf8), for: file)) { XCTAssertEqual($0 as? ReceiverFile.CopyProblem, .unreadable) }
        XCTAssertThrowsError(try station.receiverCopy(from: Data(#"{"schemaVersion": 99}"#.utf8), for: file)) {
            XCTAssertEqual($0 as? ReceiverFile.CopyProblem, .newer)
        }
        var other = file
        XCTAssertThrowsError(try station.receiverCopy(from: other.copyData(), for: file)) { XCTAssertEqual($0 as? ReceiverCopyProblem, .empty) }
        other.profileID = "someone-elses"
        XCTAssertThrowsError(try station.receiverCopy(from: other.copyData(), for: file)) {
            guard case .otherModel("someone-elses", _)? = $0 as? ReceiverCopyProblem else { return XCTFail("\($0)") }
        }
    }

    func testPartsSayWhenTheyWereMeasuredOrChanged() async throws {
        let station = station(["UNIT-A"])
        defer { station.close() }
        station.open(device(station))
        station.notches.add(at: 7.1e6)
        let today = Date().formatted(date: .abbreviated, time: .omitted)
        XCTAssertEqual(ReceiverFileSummary.detail(.notches, of: try XCTUnwrap(station.receivers.open)), "1, changed \(today)")
        XCTAssertNil(station.receivers.open?.changed["birdies"])
        var file = ReceiverFile(name: "A", driverName: "Bench", profileID: model)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        for offset in [0.0, 10] {
            var calibration = LevelCalibration(conditions: CalibrationConditions(receiverID: model, gainDB: 30), tier: .signalGenerator,
                                               fullScaleDBm: [FrequencyPoint(frequencyHz: 7e6, value: -10)], uncertaintyDB: 1)
            calibration.date = day.addingTimeInterval(offset * 86_400)
            file.levelCalibrations.append(calibration)
        }
        let first = day.formatted(date: .abbreviated, time: .omitted), last = day.addingTimeInterval(864_000).formatted(date: .abbreviated, time: .omitted)
        XCTAssertEqual(ReceiverFileSummary.detail(.levelCalibrations, of: file), "2, measured \(first) to \(last)")
    }
}
#endif
