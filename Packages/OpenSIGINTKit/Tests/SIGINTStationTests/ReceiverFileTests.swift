// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTMeasure
import SIGINTProfiles
@testable import SIGINTStation
import XCTest

final class ReceiverFileTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("receiver-files-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", Int($0)) }.joined() }

    /// The examples NIST publishes for SHA-256, and lengths around a block.
    func testSHA256() {
        XCTAssertEqual(hex(ReceiverCode.sha256(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex(ReceiverCode.sha256([])), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(ReceiverCode.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testCodeIsStableAndHidesTheSerialNumber() throws {
        let coder = ReceiverCode(directory: folder)
        let code = try XCTUnwrap(coder.code(driverName: "Bench", serialNumber: "UNIT-A"))
        XCTAssertEqual(ReceiverCode(directory: folder).code(driverName: "Bench", serialNumber: " UNIT-A "), code)
        XCTAssertNotEqual(coder.code(driverName: "Bench", serialNumber: "UNIT-B"), code)
        XCTAssertNotEqual(coder.code(driverName: "Other", serialNumber: "UNIT-A"), code)
        XCTAssertNotEqual(ReceiverCode(key: [1, 2, 3]).code(driverName: "Bench", serialNumber: "UNIT-A"), code)
        XCTAssertEqual(code.count, 32)
        for none in [nil, "", "  ", "0000000000"] { XCTAssertNil(coder.code(driverName: "Bench", serialNumber: none)) }
    }

    private func sample(_ name: String = "Shack RSPduo") -> ReceiverFile {
        var file = ReceiverFile(name: name, driverName: "Bench", profileID: "bench")
        file.isConfirmed = true
        file.ownLines = [ReceiverOwnLine(frequency: 7.2e6, levelDB: -80, tunedTo: 7e6, sampleRate: 2e6)]
        file.notches = [PlacedNotch(id: 1, frequency: 7.1e6)]
        file.levelCalibrations = [LevelCalibration(conditions: CalibrationConditions(receiverID: "bench", gainDB: 30), tier: .signalGenerator,
                                                   fullScaleDBm: [FrequencyPoint(frequencyHz: 7e6, value: -10)], uncertaintyDB: 1)]
        file.antennas = ["A": "whip"]
        file.lastUse = .init(channelSettings: [ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 7e6, inputName: "A", modeName: nil, gain: .fixed(dB: 30))])
        return file
    }

    func testSavesRenamesAndKeepsNamesApart() throws {
        let store = ReceiverFileStore(directory: folder)
        var file = sample()
        let first = try store.save(file, previous: nil)
        XCTAssertEqual(first, "shack-rspduo.receiver-file.json")
        XCTAssertEqual(store.load().files[first], file)
        // Another receiver with the same name gets a file of its own.
        let twin = try store.save(sample(), previous: nil)
        XCTAssertEqual(twin, "shack-rspduo-2.receiver-file.json")
        file.name = "../Käfer / 2"
        let second = try store.save(file, previous: first)
        XCTAssertEqual(second, "k-fer-2.receiver-file.json")
        XCTAssertEqual(Set(store.load().files.keys), [second, twin])
        XCTAssertEqual(try store.save(file, previous: second), second)
    }

    func testLeavesAloneWhatItCannotRead() throws {
        let store = ReceiverFileStore(directory: folder)
        var newer = sample("Newer")
        newer.schemaVersion = ReceiverFile.currentVersion + 1
        let name = try store.save(newer, previous: nil)
        try Data("not JSON".utf8).write(to: folder.appendingPathComponent("broken" + ReceiverFileStore.suffix))
        let found = store.load()
        XCTAssertTrue(found.files.isEmpty)
        XCTAssertEqual(found.unreadable, ["broken" + ReceiverFileStore.suffix, name])
        // A new file with the same name doesn't replace it.
        XCTAssertEqual(try store.save(sample("Newer"), previous: nil), "newer-2.receiver-file.json")
    }

    func testReadsAFileWithOnlyItsNameAndModel() throws {
        let text = #"{"schemaVersion":1,"id":"6A0F1C9E-3C55-4B0E-9B0C-0D3C5D0F7A11","name":"Bare","driverName":"Bench","profileID":"bench"}"#
        let file = try JSONDecoder().decode(ReceiverFile.self, from: Data(text.utf8))
        XCTAssertEqual(file.name, "Bare")
        XCTAssertTrue(file.isConfirmed)
        XCTAssertNil(file.lastUse)
    }
}
