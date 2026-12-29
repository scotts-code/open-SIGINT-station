// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIonosphere
import XCTest

final class RINEXReaderTests: XCTestCase {
    private func read(_ text: String) throws -> GNSSObservations { try RINEXReader.read(Data(text.utf8)) }

    /// NaN marks missing values and never equals itself, so compare text.
    private func dump(_ file: GNSSObservations) -> String { file.tracks.map { "\($0)" }.joined(separator: "\n") }

    // MARK: Values

    func testVersion2ValuesAndGaps() throws {
        let file = try read(CRINEXFixtures.version2Plain)
        XCTAssertEqual(file.formatVersion, 2.11)
        XCTAssertEqual(file.interval, 30)
        XCTAssertEqual(file.timeSystem, "GPS")
        XCTAssertEqual(file.tracks.map(\.satellite.number), Array(1 ... 14))
        // 10 May 2024 00:00:00 is 1715299200.
        XCTAssertEqual(file.timeRange, 1_715_299_200 ... 1_715_299_440)
        let second = try XCTUnwrap(file.tracks.first { $0.satellite.number == 2 })
        XCTAssertEqual(second.times.map { $0 - 1_715_299_200 }, [0, 30, 150, 180, 210, 240], "out of view for three epochs")
        // The first lines of the file, by eye.
        let first = file.tracks[0]
        let lines = CRINEXFixtures.version2Plain.split(separator: "\n")
        XCTAssertEqual(first.phase1[0], Double(lines[6].prefix(14).trimmingCharacters(in: .whitespaces)))
        XCTAssertEqual(first.signal[0], 46.25)
        XCTAssertTrue(first.code1[3].isNaN, "1 + 3 is a multiple of 4: left blank")
        XCTAssertEqual(file.tracks[2].lostLock, [false, false, false, false, true, false, false, false, false])
        XCTAssertLessThan(file.tracks[4].phase1[8], 0)
    }

    func testVersion3ReadsGLONASSChannels() throws {
        let file = try read(CRINEXFixtures.version3Plain)
        XCTAssertEqual(file.tracks.filter { $0.satellite.system == "R" }.count, 4)
        let glonass = try XCTUnwrap(file.tracks.first { $0.satellite.description == "R02" })
        XCTAssertEqual(glonass.pair.firstHz, 1_602e6 - 4 * 562_500)
        XCTAssertEqual(glonass.pair.secondHz, 1_246e6 - 4 * 437_500)
        XCTAssertEqual(glonass.pair.name, "G1/G2")
        XCTAssertEqual(file.notes, [])
    }

    // MARK: Hatanaka compression, against files packed by RNXCMP

    func testCompressedFilesMatchPlainOnes() throws {
        XCTAssertEqual(dump(try read(CRINEXFixtures.version2Packed)), dump(try read(CRINEXFixtures.version2Plain)))
        XCTAssertEqual(dump(try read(CRINEXFixtures.version3Packed)), dump(try read(CRINEXFixtures.version3Plain)))
    }

    func testWindowsLineEndings() throws {
        let windows = CRINEXFixtures.version3Packed.replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(dump(try read(windows)), dump(try read(CRINEXFixtures.version3Plain)))
    }

    // MARK: Gzip

    /// "TEC " 40 times, packed by Python's gzip at level 9: uses fixed codes.
    func testGzipFixedCodes() throws {
        let packed = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAAC/wtxdVYIGcQYAOrGEASgAAAA"))
        XCTAssertEqual(String(decoding: try Gzip.unpack([UInt8](packed), limit: 1_000), as: UTF8.self), String(repeating: "TEC ", count: 40))
        XCTAssertThrowsError(try Gzip.unpack([UInt8](packed), limit: 100)) { XCTAssertEqual($0 as? Gzip.Failure, .tooLarge) }
        XCTAssertThrowsError(try Gzip.unpack([UInt8](packed.dropLast(9)), limit: 1_000))
        var damaged = [UInt8](packed)
        damaged[12] ^= 0x10
        XCTAssertThrowsError(try Gzip.unpack(damaged, limit: 1_000))
    }

    func testGzipDynamicCodesAndStoredBlocks() throws {
        for packed in [GzipFixtures.dynamic, GzipFixtures.stored, GzipFixtures.twoMembers] {
            let data = try XCTUnwrap(Data(base64Encoded: packed))
            XCTAssertEqual(dump(try RINEXReader.read(data)), dump(try read(CRINEXFixtures.version3Packed)))
        }
    }

    // MARK: Files that can't be used

    func testErrorsSayWhatIsWrong() throws {
        func error(_ data: Data) -> GNSSFileError? {
            do { _ = try RINEXReader.read(data) } catch { return error as? GNSSFileError }
            return nil
        }
        XCTAssertEqual(error(Data()), .notObservations)
        XCTAssertEqual(error(Data("hello\n".utf8)), .notObservations)
        XCTAssertEqual(error(Data([0x1F, 0x9D, 0x90])), .oldCompression)
        XCTAssertEqual(error(Data([0x1F, 0x8B, 8, 0, 0])), .damagedArchive)
        let plain = CRINEXFixtures.version3Plain
        XCTAssertEqual(error(Data(plain.replacingOccurrences(of: "OBSERVATION DATA", with: "NAVIGATION DATA ").utf8)), .navigationFile)
        XCTAssertEqual(error(Data(plain.replacingOccurrences(of: "L2W", with: "D2W").replacingOccurrences(of: "L2P", with: "D2P").utf8)), .noDualFrequency)
        XCTAssertEqual(error(Data(plain.prefix(200).utf8)), .damaged(line: 3))
    }

    func testCutShortFileKeepsWhatCameBefore() throws {
        let file = try read(String(CRINEXFixtures.version3Plain.dropLast(300)))
        XCTAssertEqual(file.timeRange?.upperBound, 1_715_299_440)
        XCTAssertEqual(file.notes.count, 1)
        XCTAssertTrue(file.notes[0].contains("cut short"), file.notes[0])
    }

    func testRandomDamageNeverCrashes() throws {
        var noise = TestNoise(seed: 4)
        for source in [CRINEXFixtures.version2Packed, CRINEXFixtures.version3Packed, CRINEXFixtures.version2Plain] {
            let bytes = Array(source.utf8)
            for _ in 0 ..< 60 {
                var changed = bytes
                for _ in 0 ..< 8 { changed[Int(noise.uniform() * Double(bytes.count))] = [0x20, 0x26, 0x39, 0x2D, 0x0A, 0x47][Int(noise.uniform() * 6)] }
                if let file = try? RINEXReader.read(Data(changed)) { _ = TECAnalyzer().analyze(file) }
            }
        }
    }

    func testDates() {
        XCTAssertEqual(RINEXParser.daysSince1970(year: 1970, month: 1, day: 1), 0)
        XCTAssertEqual(RINEXParser.daysSince1970(year: 2000, month: 2, day: 29), 11_016)
        XCTAssertEqual(RINEXParser.daysSince1970(year: 2024, month: 12, day: 31), 20_088)
    }
}
