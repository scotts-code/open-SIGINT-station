// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// LoRa forward error correction rate: 4 data bits sent as 5 to 8 bits.
public enum LoRaCodingRate: Int, Codable, Sendable, CaseIterable, CustomStringConvertible {
    case cr45 = 1
    case cr46 = 2
    case cr47 = 3
    case cr48 = 4

    /// The rate from its denominator (5 to 8), as Meshtastic and the radio
    /// chips write it.
    public init?(denominator: Int) {
        self.init(rawValue: denominator - 4)
    }

    /// Bits in one codeword: 4 data bits plus 1 to 4 parity bits.
    public var codewordBits: Int { 4 + rawValue }

    public var denominator: Int { 4 + rawValue }

    public var description: String { "4/\(denominator)" }
}

/// Physical-layer settings of a LoRa link: everything a receiver must know
/// or measure to turn chirps into bytes.
public struct LoRaPHYConfig: Codable, Sendable, Equatable {
    /// Spreading factor: each symbol carries SF bits and lasts 2^SF chips.
    /// This decoder handles SF 7 to 12, the range used by Meshtastic and
    /// LoRaWAN.
    public var spreadingFactor: Int
    /// Chirp bandwidth in hertz, which is also the chip rate.
    public var bandwidthHz: Double
    public var codingRate: LoRaCodingRate
    /// Whether the frame carries a payload CRC.
    public var hasCRC: Bool
    /// Explicit header mode sends the length, coding rate and CRC flag in
    /// the frame. Implicit mode leaves them to prior agreement.
    public var explicitHeader: Bool
    /// Payload length for implicit header mode.
    public var implicitPayloadLength: Int?
    /// Low data rate optimization: every block uses SF - 2 bits per symbol,
    /// which tolerates more frequency drift on long symbols.
    public var lowDataRateOptimize: Bool
    /// Sync word, 0x12 private LoRa default, 0x34 LoRaWAN, 0x2B Meshtastic.
    public var syncWord: UInt8
    /// Base upchirps before the sync word.
    public var preambleLength: Int

    public init(
        spreadingFactor: Int, bandwidthHz: Double, codingRate: LoRaCodingRate = .cr45,
        hasCRC: Bool = true, explicitHeader: Bool = true, implicitPayloadLength: Int? = nil,
        lowDataRateOptimize: Bool? = nil, syncWord: UInt8 = 0x12, preambleLength: Int = 8
    ) {
        self.spreadingFactor = spreadingFactor
        self.bandwidthHz = bandwidthHz
        self.codingRate = codingRate
        self.hasCRC = hasCRC
        self.explicitHeader = explicitHeader
        self.implicitPayloadLength = implicitPayloadLength
        self.lowDataRateOptimize = lowDataRateOptimize ?? Self.lowDataRateOptimizeRequired(spreadingFactor: spreadingFactor, bandwidthHz: bandwidthHz)
        self.syncWord = syncWord
        self.preambleLength = preambleLength
    }

    /// Chips per symbol, 2^SF.
    public var chipsPerSymbol: Int { 1 << spreadingFactor }

    /// Symbol duration in seconds, 2^SF / BW.
    public var symbolDuration: Double { Double(chipsPerSymbol) / bandwidthHz }

    /// Semtech's radios turn low data rate optimization on when a symbol
    /// lasts 16 ms or more (SX1276 datasheet, section 4.1.1.6; RadioLib
    /// applies the same rule automatically). So SF11 at 125 kHz and SF12 at
    /// 125 kHz use it, LongFast (SF11, 250 kHz) does not.
    public static func lowDataRateOptimizeRequired(spreadingFactor: Int, bandwidthHz: Double) -> Bool {
        Double(1 << spreadingFactor) / bandwidthHz >= 0.016
    }

    public static let supportedSpreadingFactors = 7...12
}

/// Why a LoRa frame or packet could not be decoded.
public enum LoRaDecodeError: Error, Equatable, Sendable {
    case unsupportedSpreadingFactor(Int)
    case notEnoughSymbols(needed: Int, available: Int)
    case headerChecksumMismatch
    case invalidHeader(String)
    case implicitHeaderNeedsLength
}
