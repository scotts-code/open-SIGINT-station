// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTMemories
import XCTest

/// Every station here is made up.
final class StationFileTests: XCTestCase {
    private let header = ChirpFile.columns.joined(separator: ",")

    private func chirp(_ rows: String...) throws -> StationFile {
        try StationFile.read(Data((header + "\r\n" + rows.joined(separator: "\r\n") + "\r\n").utf8))
    }

    func testReadsAChirpFile() throws {
        let file = try chirp(
            "1,Example Hill,146.835000,-,0.600000,Tone,100.0,88.5,023,NN,023,Tone->Tone,FM,5.00,,50W,\"Hill, north side\",,,,",
            "2,Example Tower,442.275000,+,5.000000,,88.5,88.5,023,NN,023,Tone->Tone,NFM,5.00,S,5.0W,,,,,",
            "5,Example DV,145.250000,,0.600000,,88.5,88.5,023,NN,023,Tone->Tone,DV,5.00,,,,CQCQCQ,N0CALL C,N0CALL G,")
        XCTAssertEqual(file.kind, "CHIRP file")
        XCTAssertEqual(file.stations.map(\.station.name), ["Example Hill", "Example Tower", "Example DV"])
        XCTAssertEqual(file.stations.map(\.station.frequencyHz), [146_835_000, 442_275_000, 145_250_000])
        XCTAssertEqual(file.stations.map(\.station.mode), ["nfm", "nfm", "dstar"])
        // A blank Duplex means no shift, whatever the offset column says.
        XCTAssertEqual(file.stations.map(\.station.shiftHz), [-600_000, 5_000_000, 0])
        XCTAssertEqual(file.stations[0].station.comment, "Hill, north side")
        XCTAssertEqual(file.stations[0].station.fields["rToneFreq"], "100.0")
        XCTAssertEqual(file.stations[2].station.fields["RPT1CALL"], "N0CALL C")
        XCTAssertTrue(file.stations.allSatisfy { $0.question == nil })
        XCTAssertEqual(file.notes, [])
    }

    func testUnusualModesAreAskedAboutAndNeverChanged() throws {
        let file = try chirp("1,Example Air,122.850000,,0,,88.5,88.5,023,NN,023,Tone->Tone,FM,5.00,,,,,,,",
                             "2,Example AM,451.000000,,0,,88.5,88.5,023,NN,023,Tone->Tone,AM,5.00,,,,,,,",
                             "3,Example DMR,443.500000,,0,,88.5,88.5,023,NN,023,Tone->Tone,DMR,5.00,,,,,,,",
                             "4,Example HF,7.200000,,0,,88.5,88.5,023,NN,023,Tone->Tone,LSB,5.00,,,,,,,")
        XCTAssertEqual(file.stations.map(\.station.mode), ["nfm", "am", "nfm", "lsb"])
        XCTAssertEqual(file.stations.map(\.question?.other), ["am", "nfm", nil, nil])
        XCTAssertEqual(file.stations[0].question?.text, "Aircraft channels use AM.")
        XCTAssertEqual(file.stations[2].question?.text, "The app can't play DMR, so it is set to NFM.")
        XCTAssertNil(file.stations[3].question)
    }

    func testReadsAFileWithFewerColumnsAnotherOrderAndUnknownOnes() throws {
        let text = "\u{FEFF}name,MODE,Frequency,Group\nExample,FM,147.195,Blue\n,,,\nNo number,FM,abc,\n"
        let file = try StationFile.read(Data(text.utf8))
        XCTAssertEqual(file.stations.count, 1)
        XCTAssertEqual(file.stations[0].station.frequencyHz, 147_195_000)
        XCTAssertEqual(file.stations[0].station.fields, ["Mode": "FM", "Group": "Blue"])
        XCTAssertEqual(file.notes, ["1 row has no usable frequency and was left out."])
    }

    func testRefusesOtherFiles() {
        XCTAssertThrowsError(try StationFile.read(Data("a,b\n1,2\n".utf8))) {
            XCTAssertEqual($0 as? StationFile.Problem, .missingColumns(["Name", "Frequency"]))
        }
        XCTAssertThrowsError(try StationFile.read(Data([0, 1, 2, 3]))) { XCTAssertEqual($0 as? StationFile.Problem, .unknownKind) }
        XCTAssertThrowsError(try StationFile.read(Data())) { XCTAssertEqual($0 as? StationFile.Problem, .unknownKind) }
        XCTAssertThrowsError(try StationFile.read(Data((header + "\n").utf8))) { XCTAssertEqual($0 as? StationFile.Problem, .noStations) }
    }

    func testWhatWasReadGoesBackOutTheSame() throws {
        let rows = ["1,Example Hill,146.835000,-,0.600000,TSQL,100.0,123.0,023,NN,023,Tone->Tone,FM,12.50,S,50W,\"Say \"\"hi\"\", then go\",,,,",
                    "2,Example Split,146.520000,split,447.300000,,88.5,88.5,031,RN,023,Tone->Tone,NFM,5.00,,,,,,,",
                    "3,Example DMR,443.500000,off,0.000000,,88.5,88.5,023,NN,023,Tone->Tone,DMR,5.00,,,,,,,",
                    "4,Example DV,145.250000,+,0.600000,,88.5,88.5,023,NN,023,Tone->Tone,DV,5.00,,,,CQCQCQ,N0CALL C,N0CALL G,"]
        let text = header + "\r\n" + rows.joined(separator: "\r\n") + "\r\n"
        let file = try StationFile.read(Data(text.utf8))
        XCTAssertEqual(String(decoding: ChirpFile.write(file.stations.map(\.station)), as: UTF8.self), text)
    }

    func testWritesAStationMadeInTheApp() throws {
        let data = ChirpFile.write([Station(name: "Example", frequencyHz: 7_082_500, mode: "lsb"),
                                    Station(name: "", frequencyHz: 98_100_000, mode: "wfm")])
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(lines[1], "1,Example,7.082500,,0.000000,,88.5,88.5,023,NN,023,Tone->Tone,LSB,5.00,,,,,,,")
        XCTAssertTrue(lines[2].hasPrefix("2,,98.100000,") && lines[2].contains(",WFM,"))
        var changed = Station(name: "Example Air", frequencyHz: 122_850_000, mode: "am", fields: ["Mode": "FM"])
        changed.keepsMode = true
        XCTAssertTrue(String(decoding: ChirpFile.write([changed]), as: UTF8.self).contains(",AM,"))
    }

    // MARK: RT Systems

    /// A file laid out as RT Systems does it, with made-up stations.
    private struct Radio {
        var bytes: [UInt8]
        init(_ name: String, channels: Int, size: Int) {
            bytes = [UInt8](repeating: 0, count: size)
            put(Array(("^" + name).utf8), at: 0)
            put32(0x5E, at: 0x30)
            put32(channels, at: 0x34)
        }
        mutating func put(_ values: [UInt8], at offset: Int) { bytes.replaceSubrange(offset ..< offset + values.count, with: values) }
        mutating func put32(_ value: Int, at offset: Int) { put((0 ..< 4).map { UInt8(value >> (8 * $0) & 0xFF) }, at: offset) }
        mutating func text(_ value: String, at offset: Int) { put(value.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }, at: offset) }
        mutating func station(_ channel: Int, _ name: String, _ receive: Int, _ transmit: Int, mode: UInt8 = 0, tone: UInt8? = nil,
                              bits: Int = 0, bank: UInt8 = 0xFF, comment: String = "") {
            let start = 0x5F + (channel - 1) * 295
            put32(receive, at: start)
            put32(transmit, at: start + 4)
            bytes[start + 13] = mode
            text(String(name.prefix(14)), at: start + 14)
            text(String(name.dropFirst(14)), at: start + 85)
            if let tone {
                bytes[start + 44] = 1
                bytes[start + 45] = tone
                bytes[start + 46] = 8
            }
            put32(bits, at: start + 56)
            bytes[start + 61] = bank
            text(comment, at: start + 132)
        }
    }

    func testReadsAnRTSystemsFileWithSeveralBanksPerMemory() throws {
        var radio = Radio("Yaesu VX-8", channels: 1_000, size: 0x52B3C + 24 * 17 + 100)
        radio.station(1, "Example Hill Repeater", 146_835_000, 146_235_000, tone: 12, bits: 0b1, comment: "On the hill")
        radio.station(12, "Example Air", 122_850_000, 122_850_000, mode: 32, bits: 0b1010)
        radio.put(Array("HOME".utf8), at: 0x52B3C)
        radio.put(Array("TRAVEL".utf8), at: 0x52B3C + 17)
        let file = try StationFile.read(Data(radio.bytes))
        XCTAssertEqual(file.kind, "RT Systems file for Yaesu VX-8")
        XCTAssertEqual(file.stations.map(\.station.name), ["Example Hill Repeater", "Example Air"])
        XCTAssertEqual(file.stations.map(\.station.shiftHz), [-600_000, 0])
        XCTAssertEqual(file.stations[0].station.comment, "On the hill")
        XCTAssertEqual(file.stations[0].station.fields, ["Mode": "FM", "Tone": "Tone", "rToneFreq": "100.0", "cToneFreq": "88.5"])
        XCTAssertEqual(file.stations.map(\.banks), [["HOME"], ["TRAVEL", "Bank 4"]])
        XCTAssertEqual(file.banks, ["HOME", "TRAVEL", "Bank 4"])
        // The radio picks the mode: AM in the aircraft band, and said once.
        XCTAssertEqual(file.stations[1].station.mode, "am")
        XCTAssertNil(file.stations[1].question)
        XCTAssertEqual(file.notes, ["The file leaves the mode of 1 of the stations to the radio. They get the usual mode for their frequency."])
    }

    func testReadsAnRTSystemsFileWithOneBankPerMemory() throws {
        var radio = Radio("Icom D51", channels: 500, size: 0x68F0C + 26 * 17 + 100)
        radio.station(1, "Example DV", 145_250_000, 144_650_000, mode: 13, bank: 1)
        radio.station(3, "Example", 146_520_000, 146_520_000)
        radio.put(Array("Club 2026".utf8), at: 0x68F0C + 17)
        let file = try StationFile.read(Data(radio.bytes))
        XCTAssertEqual(file.stations.map(\.station.mode), ["dstar", "nfm"])
        XCTAssertEqual(file.stations.map(\.banks), [["Club 2026"], []])

        // The ID-5100 uses the same name, and its bank names aren't known.
        var mobile = Radio("Icom D51", channels: 1_000, size: 400_000)
        mobile.station(1, "Example", 146_520_000, 146_520_000, bank: 0)
        let other = try StationFile.read(Data(mobile.bytes))
        XCTAssertEqual(other.stations[0].banks, ["Bank A"])
        XCTAssertEqual(other.notes.count, 1)
    }

    func testAnUncheckedRadioIsReadWithAWarning() throws {
        var radio = Radio("Example Radio", channels: 10, size: 4_000)
        radio.station(2, "Example", 146_520_000, 146_520_000, bits: 3)
        let file = try StationFile.read(Data(radio.bytes))
        XCTAssertEqual(file.stations.map(\.banks), [[]])
        XCTAssertEqual(file.notes, ["The app hasn't been checked with files for this radio. Look the stations over."])
    }

    func testRefusesAnRTSystemsFileThatDoesNotFit() {
        func assertDamaged(_ bytes: [UInt8], line: UInt = #line) {
            XCTAssertThrowsError(try StationFile.read(Data(bytes)), line: line) {
                guard case .damaged = $0 as? StationFile.Problem else { return XCTFail("\($0)", line: line) }
            }
        }
        var radio = Radio("Example Radio", channels: 10, size: 4_000)
        radio.station(1, "Example", 146_520_000, 146_520_000)
        var tooMany = radio
        tooMany.put32(5_000, at: 0x34)
        assertDamaged(tooMany.bytes)
        var noTable = radio
        noTable.put32(0, at: 0x30)
        assertDamaged(noTable.bytes)
        var wild = radio
        wild.station(2, "Example", 7, 7)
        assertDamaged(wild.bytes)
        var garbled = radio
        garbled.text("\u{4351}\u{5143}", at: 0x5F + 14)
        assertDamaged(garbled.bytes)
        assertDamaged(Array(radio.bytes.prefix(0x50)))
    }

    /// Only with a file of the user's own, never in the repository:
    /// STATION_FILES=/path/a.VX8:/path/b.csv
    func testReadsTheFilesNamedInTheEnvironment() throws {
        guard let paths = ProcessInfo.processInfo.environment["STATION_FILES"] else { throw XCTSkip("STATION_FILES is not set") }
        for path in paths.split(separator: ":") {
            let file = try StationFile.read(Data(contentsOf: URL(fileURLWithPath: String(path))))
            let modes = Dictionary(grouping: file.stations, by: \.station.mode).mapValues(\.count).sorted { $0.key < $1.key }
            print(file.kind, file.stations.count, "banks:", file.banks.count, "in none:", file.stations.filter(\.banks.isEmpty).count,
                  "shifted:", file.stations.filter { $0.station.shiftHz != 0 }.count, "asked:", file.stations.filter { $0.question != nil }.count,
                  "modes:", modes, "notes:", file.notes)
            let back = try StationFile.read(ChirpFile.write(file.stations.map(\.station)))
            XCTAssertEqual(back.stations.map(\.station.frequencyHz), file.stations.map(\.station.frequencyHz))
            XCTAssertEqual(back.stations.map(\.station.shiftHz), file.stations.map(\.station.shiftHz))
            XCTAssertEqual(back.stations.map(\.station.name), file.stations.map(\.station.name))
        }
    }

    func testAccessTonesInWords() throws {
        func words(_ tone: String, cross: String = "Tone->Tone", polarity: String = "NN") throws -> String? {
            try chirp("1,Example,146.520000,,0,\(tone),100.0,123.0,031,\(polarity),054,\(cross),FM,5.00,,,,,,,").stations[0].station.toneText
        }
        XCTAssertNil(try words(""))
        XCTAssertEqual(try words("Tone"), "sends tone 100.0 Hz")
        XCTAssertEqual(try words("TSQL"), "sends and opens on tone 123.0 Hz")
        XCTAssertEqual(try words("DTCS"), "sends and opens on DCS 031")
        XCTAssertEqual(try words("DTCS", polarity: "RN"), "sends DCS 031 inverted, opens on DCS 031")
        XCTAssertEqual(try words("Cross"), "sends tone 100.0 Hz, opens on tone 123.0 Hz")
        XCTAssertEqual(try words("Cross", cross: "DTCS->DTCS"), "sends DCS 031, opens on DCS 054")
        XCTAssertEqual(try words("Cross", cross: "->Tone"), "opens on tone 123.0 Hz")
        XCTAssertEqual(try words("Something"), "tone setting Something")
    }

    func testAnUnknownRTSystemsToneSettingIsSaidOnTheStation() throws {
        var radio = Radio("Yaesu VX-8", channels: 10, size: 4_000)
        radio.station(1, "Example", 146_520_000, 146_520_000, tone: 12)
        radio.bytes[0x5F + 44] = 9
        let file = try StationFile.read(Data(radio.bytes))
        XCTAssertEqual(file.stations[0].station.toneText, "tone setting not read (transmit 100.0 Hz, receive 88.5 Hz)")
        XCTAssertEqual(file.notes.count, 1)
        let written = String(decoding: ChirpFile.write(file.stations.map(\.station)), as: UTF8.self)
        XCTAssertFalse(written.contains("UnreadTone"))
    }
}
