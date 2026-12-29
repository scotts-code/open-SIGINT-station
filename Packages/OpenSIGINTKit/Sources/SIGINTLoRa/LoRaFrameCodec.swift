// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A decoded LoRa frame.
public struct LoRaFrame: Sendable, Equatable {
    /// The explicit header, or the agreed settings in implicit mode.
    public var header: LoRaHeader
    public var explicitHeader: Bool
    public var payload: [UInt8]
    /// nil when the frame carries no CRC.
    public var crcValid: Bool?
    /// Codewords with one corrected bit error.
    public var correctedCodewords: Int
    /// Codewords with an error that could not be corrected.
    public var uncorrectableCodewords: Int
    /// Chirp symbols the frame occupied after the preamble and sync.
    public var symbolCount: Int

    /// True when nothing suggests the payload is wrong.
    public var isIntact: Bool { (crcValid ?? true) && uncorrectableCodewords == 0 }
}

/// Turns bytes into chirp values and back. Pure functions, no signal
/// processing: see `LoRaDemodulator` for the radio side.
public enum LoRaFrameCodec {
    /// Rows of the first block, which always uses rate 4/8 and SF - 2 bits
    /// per symbol so the header survives the worst conditions.
    static func firstBlockRows(_ sf: Int) -> Int { sf - 2 }

    /// The chirp symbol values for a payload, after the preamble, sync word
    /// and downchirps.
    public static func encode(payload: [UInt8], config: LoRaPHYConfig) throws -> [Int] {
        let sf = config.spreadingFactor
        guard LoRaPHYConfig.supportedSpreadingFactors.contains(sf) else { throw LoRaDecodeError.unsupportedSpreadingFactor(sf) }
        guard !payload.isEmpty, payload.count <= 255 else { throw LoRaDecodeError.invalidHeader("payload must be 1 to 255 bytes") }

        var nibbles: [UInt8] = []
        if config.explicitHeader {
            nibbles += LoRaHeader(payloadLength: payload.count, codingRate: config.codingRate, hasCRC: config.hasCRC).nibbles
        }
        for byte in LoRaWhitening.apply(payload) {
            nibbles.append(byte & 0xF)
            nibbles.append(byte >> 4)
        }
        if config.hasCRC {
            let crc = LoRaCRC.payloadCRC(payload)
            for shift in stride(from: 0, through: 12, by: 4) { nibbles.append(UInt8(crc >> UInt16(shift) & 0xF)) }
        }

        var symbols: [Int] = []
        var index = 0
        var first = true
        while index < nibbles.count {
            let rows = first || config.lowDataRateOptimize ? sf - 2 : sf
            let rate: LoRaCodingRate = first ? .cr48 : config.codingRate
            var codewords: [UInt8] = []
            for k in 0..<rows {
                let nibble = index + k < nibbles.count ? nibbles[index + k] : 0
                codewords.append(LoRaHamming.encode(nibble: nibble, rate: rate))
            }
            index += rows
            let words = LoRaInterleaver.interleave(codewords: codewords, cwBits: rate.codewordBits, rows: rows, spreadingFactor: sf)
            symbols += words.map { LoRaGray.symbol(fromWord: $0, spreadingFactor: sf) }
            first = false
        }
        return symbols
    }

    /// Chirp symbols a frame occupies: 8 for the first block, then
    /// 4 + CR per block of SF (or SF - 2) nibbles.
    public static func symbolCount(payloadLength: Int, config: LoRaPHYConfig, header: LoRaHeader? = nil) -> Int {
        let sf = config.spreadingFactor
        let rate = header?.codingRate ?? config.codingRate
        let crc = header?.hasCRC ?? config.hasCRC
        let nibbles = (config.explicitHeader ? 5 : 0) + 2 * payloadLength + (crc ? 4 : 0)
        let rest = max(0, nibbles - (sf - 2))
        let rows = config.lowDataRateOptimize ? sf - 2 : sf
        return 8 + (rest + rows - 1) / rows * rate.codewordBits
    }

    /// Decodes the first block (8 symbols): in explicit mode it holds the
    /// header. Returns the header and the frame's total symbol count.
    public static func decodeHeader(symbols: [Int], config: LoRaPHYConfig) throws -> (header: LoRaHeader, totalSymbols: Int) {
        let sf = config.spreadingFactor
        guard LoRaPHYConfig.supportedSpreadingFactors.contains(sf) else { throw LoRaDecodeError.unsupportedSpreadingFactor(sf) }
        guard symbols.count >= 8 else { throw LoRaDecodeError.notEnoughSymbols(needed: 8, available: symbols.count) }
        let header: LoRaHeader
        if config.explicitHeader {
            let (nibbles, _, _) = decodeBlock(Array(symbols[0..<8]), sf: sf, rows: sf - 2, rate: .cr48)
            header = try LoRaHeader.parse(nibbles)
        } else {
            guard let length = config.implicitPayloadLength else { throw LoRaDecodeError.implicitHeaderNeedsLength }
            header = LoRaHeader(payloadLength: length, codingRate: config.codingRate, hasCRC: config.hasCRC)
        }
        return (header, symbolCount(payloadLength: header.payloadLength, config: config, header: header))
    }

    /// Decodes a whole frame from its chirp symbols.
    public static func decode(symbols: [Int], config: LoRaPHYConfig) throws -> LoRaFrame {
        let sf = config.spreadingFactor
        let (header, total) = try decodeHeader(symbols: symbols, config: config)
        guard symbols.count >= total else { throw LoRaDecodeError.notEnoughSymbols(needed: total, available: symbols.count) }

        var nibbles: [UInt8] = []
        var corrected = 0
        var uncorrectable = 0
        var position = 0
        var first = true
        while position < total {
            let rows = first || config.lowDataRateOptimize ? sf - 2 : sf
            let rate: LoRaCodingRate = first ? .cr48 : header.codingRate
            let block = Array(symbols[position..<(position + rate.codewordBits)])
            let (blockNibbles, c, u) = decodeBlock(block, sf: sf, rows: rows, rate: rate)
            nibbles += blockNibbles
            corrected += c
            uncorrectable += u
            position += rate.codewordBits
            first = false
        }

        if config.explicitHeader { nibbles.removeFirst(5) }
        let length = header.payloadLength
        var whitened: [UInt8] = []
        for i in 0..<length {
            whitened.append(nibbles[2 * i] | nibbles[2 * i + 1] << 4)
        }
        let payload = LoRaWhitening.apply(whitened)
        var crcValid: Bool?
        if header.hasCRC {
            var received: UInt16 = 0
            for k in 0..<4 { received |= UInt16(nibbles[2 * length + k]) << UInt16(4 * k) }
            crcValid = received == LoRaCRC.payloadCRC(payload)
        }
        return LoRaFrame(
            header: header, explicitHeader: config.explicitHeader, payload: payload, crcValid: crcValid,
            correctedCodewords: corrected, uncorrectableCodewords: uncorrectable, symbolCount: total
        )
    }

    /// One interleaver block back to nibbles.
    static func decodeBlock(_ symbols: [Int], sf: Int, rows: Int, rate: LoRaCodingRate) -> (nibbles: [UInt8], corrected: Int, uncorrectable: Int) {
        let reduced = rows < sf
        let words = symbols.map { LoRaGray.word(fromSymbol: $0, spreadingFactor: sf, reducedRate: reduced) }
        let codewords = LoRaInterleaver.deinterleave(words: words, cwBits: rate.codewordBits, rows: rows)
        var nibbles: [UInt8] = []
        var corrected = 0
        var uncorrectable = 0
        for cw in codewords {
            let (nibble, status) = LoRaHamming.decode(codeword: cw, rate: rate)
            nibbles.append(nibble)
            if status == .corrected { corrected += 1 }
            if status == .uncorrectable { uncorrectable += 1 }
        }
        return (nibbles, corrected, uncorrectable)
    }
}
