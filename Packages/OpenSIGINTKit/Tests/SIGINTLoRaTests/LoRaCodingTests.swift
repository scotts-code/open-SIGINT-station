// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTLoRa

final class LoRaCodingTests: XCTestCase {
    func testWhiteningSequenceStart() {
        // The published sequence (Knight and Seeber 2016; gr-lora_sdr tables).
        XCTAssertEqual(LoRaWhitening.sequence(count: 16), [
            0xFF, 0xFE, 0xFC, 0xF8, 0xF0, 0xE1, 0xC2, 0x85, 0x0B, 0x17, 0x2F, 0x5E, 0xBC, 0x78, 0xF1, 0xE3,
        ])
        let bytes: [UInt8] = Array("open-SIGINT-station".utf8)
        XCTAssertEqual(LoRaWhitening.apply(LoRaWhitening.apply(bytes)), bytes)
    }

    func testHammingRoundTripAndCorrection() {
        for rate in LoRaCodingRate.allCases {
            for nibble: UInt8 in 0..<16 {
                let cw = LoRaHamming.encode(nibble: nibble, rate: rate)
                XCTAssertLessThan(Int(cw), 1 << rate.codewordBits)
                let decoded = LoRaHamming.decode(codeword: cw, rate: rate)
                XCTAssertEqual(decoded.nibble, nibble)
                XCTAssertEqual(decoded.status, .clean)
                for bit in 0..<rate.codewordBits {
                    let flipped = LoRaHamming.decode(codeword: cw ^ UInt8(1 << bit), rate: rate)
                    switch rate {
                    case .cr45, .cr46:
                        XCTAssertEqual(flipped.status, .uncorrectable, "\(rate) detects a single error")
                    case .cr47, .cr48:
                        XCTAssertEqual(flipped.nibble, nibble, "\(rate) corrects bit \(bit)")
                        XCTAssertEqual(flipped.status, .corrected)
                    }
                }
            }
        }
        // 4/8 detects two errors.
        let cw = LoRaHamming.encode(nibble: 0x9, rate: .cr48)
        XCTAssertEqual(LoRaHamming.decode(codeword: cw ^ 0b0001_0001, rate: .cr48).status, .uncorrectable)
    }

    func testHammingBitOrderAtRate48() {
        // Nibble 0b0001: d0 = 1 goes first; p0 = 1, p1 = 0, p2 = 1, p3 = 1.
        XCTAssertEqual(LoRaHamming.encode(nibble: 0b0001, rate: .cr48), 0b1000_1011)
        XCTAssertEqual(LoRaHamming.encode(nibble: 0b0001, rate: .cr45), 0b1000_1)
    }

    func testGrayRoundTrip() {
        for sf in 7...12 {
            for word in stride(from: 0, to: 1 << sf, by: 7) {
                let symbol = LoRaGray.symbol(fromWord: word, spreadingFactor: sf)
                XCTAssertEqual(LoRaGray.word(fromSymbol: symbol, spreadingFactor: sf, reducedRate: false), word)
            }
        }
        // A one-bin demodulation error changes one bit.
        let sf = 9
        for word in 0..<(1 << sf) {
            let symbol = LoRaGray.symbol(fromWord: word, spreadingFactor: sf)
            let next = LoRaGray.word(fromSymbol: symbol + 1, spreadingFactor: sf, reducedRate: false)
            XCTAssertEqual((next ^ word).nonzeroBitCount, 1)
        }
    }

    func testInterleaverRoundTrip() {
        for sf in 7...12 {
            for rows in [sf, sf - 2] {
                for rate in LoRaCodingRate.allCases {
                    let mask: Int = (1 << rate.codewordBits) - 1
                    let codewords: [UInt8] = (0..<rows).map { (i: Int) -> UInt8 in UInt8((i * 37 + 11) & mask) }
                    let words = LoRaInterleaver.interleave(codewords: codewords, cwBits: rate.codewordBits, rows: rows, spreadingFactor: sf)
                    XCTAssertEqual(words.count, rate.codewordBits)
                    let received = words.map { rows < sf ? $0 >> 2 : $0 }
                    XCTAssertEqual(LoRaInterleaver.deinterleave(words: received, cwBits: rate.codewordBits, rows: rows), codewords)
                }
            }
        }
    }

    func testHeaderNibblesAndChecksum() throws {
        let header = LoRaHeader(payloadLength: 5, codingRate: .cr45, hasCRC: true)
        let nibbles = header.nibbles
        XCTAssertEqual(Array(nibbles[0..<3]), [0, 5, 3])
        XCTAssertEqual(try LoRaHeader.parse(nibbles), header)
        var broken = nibbles
        broken[1] ^= 0x4
        XCTAssertThrowsError(try LoRaHeader.parse(broken)) { XCTAssertEqual($0 as? LoRaDecodeError, .headerChecksumMismatch) }
        // Every single-bit change of the first three nibbles changes the checksum.
        for n in 0..<3 {
            for bit in 0..<4 {
                var changed = nibbles
                changed[n] ^= UInt8(1 << bit)
                XCTAssertNotEqual(LoRaHeader.checksum(changed[0], changed[1], changed[2]), LoRaHeader.checksum(nibbles[0], nibbles[1], nibbles[2]))
            }
        }
    }

    func testCRCMatchesCCITTCheckValue() {
        // CRC-16/XMODEM (poly 0x1021, init 0) of "123456789" is 0x31C3.
        XCTAssertEqual(LoRaCRC.ccitt(ArraySlice(Array("123456789".utf8))), 0x31C3)
        let payload: [UInt8] = [0x48, 0x65, 0x6C, 0x6C, 0x6F]
        XCTAssertEqual(LoRaCRC.payloadCRC(payload), LoRaCRC.ccitt(ArraySlice(payload[0..<3])) ^ 0x6C6F)
    }

    /// Known-answer vectors: chirp values computed with an independent
    /// transcription of the gr-lora_sdr transmit chain (whitening, header,
    /// CRC, Hamming, interleaver, Gray demapping), which is validated
    /// against Semtech transceivers.
    func testKnownAnswerVectors() throws {
        struct Vector { let hex: String; let sf: Int; let cr: LoRaCodingRate; let crc: Bool; let ldro: Bool; let symbols: [Int] }
        let vectors = [
            Vector(hex: "48656c6c6f", sf: 7, cr: .cr45, crc: true, ldro: false,
                   symbols: [17, 13, 125, 1, 1, 17, 5, 5, 54, 126, 33, 71, 41, 38, 7, 125, 84, 5]),
            Vector(hex: "6f70656e2d534947494e542d73746174696f6e", sf: 9, cr: .cr47, crc: true, ldro: false,
                   symbols: [425, 9, 5, 61, 293, 49, 141, 73, 184, 272, 217, 362, 285, 175, 232, 259, 487, 104, 356, 502, 139, 344, 22, 502, 492, 117, 390, 385, 271, 502, 215, 420, 398, 339, 155, 385, 10, 8, 4, 128, 320, 32, 64]),
            Vector(hex: "00ff10203040", sf: 12, cr: .cr48, crc: false, ldro: true,
                   symbols: [765, 185, 3165, 3617, 209, 1013, 2357, 2937, 225, 3841, 2021, 3021, 21, 257, 2301, 2177]),
            Vector(hex: "0102030405060708090a0b0c0d0e0f", sf: 11, cr: .cr46, crc: true, ldro: false,
                   symbols: [1645, 889, 1721, 861, 421, 309, 873, 1585, 1619, 1959, 1366, 1383, 1340, 1162, 1520, 959, 116, 258, 459, 139, 141, 2006, 1062, 2027, 1541, 1533]),
            Vector(hex: "a5b6", sf: 8, cr: .cr45, crc: true, ldro: false,
                   symbols: [97, 117, 29, 29, 49, 221, 113, 113, 34, 56, 115, 116, 66]),
        ]
        for v in vectors {
            let payload = hexBytes(v.hex)
            let config = LoRaPHYConfig(spreadingFactor: v.sf, bandwidthHz: 125_000, codingRate: v.cr, hasCRC: v.crc, lowDataRateOptimize: v.ldro)
            XCTAssertEqual(try LoRaFrameCodec.encode(payload: payload, config: config), v.symbols, "SF\(v.sf) \(v.cr)")
            XCTAssertEqual(LoRaFrameCodec.symbolCount(payloadLength: payload.count, config: config), v.symbols.count)
            let frame = try LoRaFrameCodec.decode(symbols: v.symbols, config: config)
            XCTAssertEqual(frame.payload, payload)
            XCTAssertEqual(frame.crcValid, v.crc ? true : nil)
            XCTAssertTrue(frame.isIntact)
        }
    }

    func testRoundTripEverySettingAndLength() throws {
        for sf in 7...12 {
            for rate in LoRaCodingRate.allCases {
                for ldro in [false, true] {
                    for length in [1, 2, 3, 13, 64, 255] {
                        let seed: Int = sf * 5 + rate.rawValue
                        let payload: [UInt8] = (0..<length).map { (i: Int) -> UInt8 in UInt8((i * 73 + seed) & 0xFF) }
                        let config = LoRaPHYConfig(spreadingFactor: sf, bandwidthHz: 250_000, codingRate: rate, lowDataRateOptimize: ldro)
                        let symbols = try LoRaFrameCodec.encode(payload: payload, config: config)
                        XCTAssertTrue(symbols.allSatisfy { (0..<(1 << sf)).contains($0) })
                        XCTAssertEqual(symbols.count, LoRaFrameCodec.symbolCount(payloadLength: length, config: config))
                        let frame = try LoRaFrameCodec.decode(symbols: symbols, config: config)
                        XCTAssertEqual(frame.payload, payload, "SF\(sf) \(rate) LDRO \(ldro) length \(length)")
                        XCTAssertEqual(frame.crcValid, true)
                    }
                }
            }
        }
    }

    func testImplicitHeaderRoundTrip() throws {
        let payload: [UInt8] = Array("implicit".utf8)
        var config = LoRaPHYConfig(spreadingFactor: 8, bandwidthHz: 125_000, codingRate: .cr46, explicitHeader: false)
        XCTAssertThrowsError(try LoRaFrameCodec.decode(symbols: Array(repeating: 0, count: 40), config: config))
        config.implicitPayloadLength = payload.count
        let symbols = try LoRaFrameCodec.encode(payload: payload, config: config)
        XCTAssertEqual(try LoRaFrameCodec.decode(symbols: symbols, config: config).payload, payload)
    }

    func testOneBinErrorsAreCorrectedAtRate48() throws {
        let payload = Array("correct me".utf8)
        let config = LoRaPHYConfig(spreadingFactor: 9, bandwidthHz: 125_000, codingRate: .cr48)
        let symbols = try LoRaFrameCodec.encode(payload: payload, config: config)
        // One symbol off by one bin in each payload block.
        var damaged = symbols
        for block in stride(from: 8, to: symbols.count, by: 8) {
            damaged[block + 3] = (damaged[block + 3] + 1) % 512
        }
        let frame = try LoRaFrameCodec.decode(symbols: damaged, config: config)
        XCTAssertEqual(frame.payload, payload)
        XCTAssertEqual(frame.crcValid, true)
        XCTAssertGreaterThan(frame.correctedCodewords, 0)

        // At 4/5 the same damage is detected, not corrected.
        let weak = LoRaPHYConfig(spreadingFactor: 9, bandwidthHz: 125_000, codingRate: .cr45)
        var weakSymbols = try LoRaFrameCodec.encode(payload: payload, config: weak)
        weakSymbols[9] = (weakSymbols[9] + 1) % 512
        let weakFrame = try LoRaFrameCodec.decode(symbols: weakSymbols, config: weak)
        XCTAssertFalse(weakFrame.isIntact)
    }

    func testLowDataRateRule() {
        XCTAssertFalse(LoRaPHYConfig.lowDataRateOptimizeRequired(spreadingFactor: 11, bandwidthHz: 250_000))
        XCTAssertTrue(LoRaPHYConfig.lowDataRateOptimizeRequired(spreadingFactor: 11, bandwidthHz: 125_000))
        XCTAssertTrue(LoRaPHYConfig.lowDataRateOptimizeRequired(spreadingFactor: 12, bandwidthHz: 125_000))
        XCTAssertFalse(LoRaPHYConfig.lowDataRateOptimizeRequired(spreadingFactor: 12, bandwidthHz: 500_000))
    }
}

func hexBytes(_ hex: String) -> [UInt8] {
    var bytes: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        bytes.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return bytes
}
