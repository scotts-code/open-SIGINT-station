// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A cyclic redundancy check in the Rocksoft/Williams parameter model:
/// width, polynomial (normal form, without the top bit), initial value,
/// input and output reflection, and final XOR.
///
/// The presets and their check values (the CRC of the ASCII bytes
/// "123456789") are facts from Greg Cook's catalogue of parametrised CRC
/// algorithms (https://reveng.sourceforge.io/crc-catalogue/), which is
/// where to look up any other CRC.
public struct CRCParameters: Sendable, Codable, Equatable, Hashable, Identifiable {
    /// Catalogue name, such as "CRC-16/IBM-3740".
    public var name: String
    /// Bits, 1 to 32.
    public var width: Int
    public var polynomial: UInt32
    public var initial: UInt32
    public var reflectIn: Bool
    public var reflectOut: Bool
    public var xorOut: UInt32
    /// CRC of "123456789", for checking an implementation or a preset.
    public var check: UInt32?

    public var id: String { name }

    public init(name: String, width: Int, polynomial: UInt32, initial: UInt32 = 0, reflectIn: Bool = false,
                reflectOut: Bool = false, xorOut: UInt32 = 0, check: UInt32? = nil) {
        precondition((1...32).contains(width), "CRC width must be 1 to 32 bits")
        self.name = name
        self.width = width
        self.polynomial = polynomial
        self.initial = initial
        self.reflectIn = reflectIn
        self.reflectOut = reflectOut
        self.xorOut = xorOut
        self.check = check
    }

    var mask: UInt32 { width == 32 ? .max : (1 << UInt32(width)) - 1 }

    /// The CRC of whole bytes.
    public func compute(_ bytes: [UInt8]) -> UInt32 {
        var bits: [Bool] = []
        bits.reserveCapacity(bytes.count * 8)
        for byte in bytes {
            for i in 0..<8 {
                let bit = reflectIn ? (byte >> UInt8(i)) & 1 : (byte >> UInt8(7 - i)) & 1
                bits.append(bit == 1)
            }
        }
        return finish(register(bits))
    }

    /// The CRC of a bit string, most significant (first sent) bit first.
    /// Input reflection applies per byte, so it needs a whole number of
    /// bytes; with `reflectIn` and a partial byte, nil.
    public func compute(bits: [Bool]) -> UInt32? {
        if reflectIn {
            guard bits.count % 8 == 0 else { return nil }
            var reordered: [Bool] = []
            reordered.reserveCapacity(bits.count)
            for start in stride(from: 0, to: bits.count, by: 8) {
                reordered += bits[start..<(start + 8)].reversed()
            }
            return finish(register(reordered))
        }
        return finish(register(bits))
    }

    private func register(_ bits: [Bool]) -> UInt32 {
        let top: UInt32 = 1 << UInt32(width - 1)
        var crc = initial & mask
        for bit in bits {
            let feedback = (crc & top != 0) != bit
            crc = (crc << 1) & mask
            if feedback { crc ^= polynomial & mask }
        }
        return crc
    }

    private func finish(_ value: UInt32) -> UInt32 {
        var crc = value
        if reflectOut { crc = Self.reflect(crc, width: width) }
        return (crc ^ xorOut) & mask
    }

    static func reflect(_ value: UInt32, width: Int) -> UInt32 {
        var out: UInt32 = 0
        for i in 0..<width where value & (1 << UInt32(i)) != 0 {
            out |= 1 << UInt32(width - 1 - i)
        }
        return out
    }

    /// The CRC as bits, most significant first, as it is usually sent.
    public func bits(of value: UInt32) -> [Bool] {
        (0..<width).map { value & (1 << UInt32(width - 1 - $0)) != 0 }
    }

    // MARK: Presets

    public static let crc8 = CRCParameters(name: "CRC-8/SMBUS", width: 8, polynomial: 0x07, check: 0xF4)
    public static let crc8Maxim = CRCParameters(name: "CRC-8/MAXIM-DOW", width: 8, polynomial: 0x31,
                                                reflectIn: true, reflectOut: true, check: 0xA1)
    public static let crc16IBM3740 = CRCParameters(name: "CRC-16/IBM-3740", width: 16, polynomial: 0x1021,
                                                   initial: 0xFFFF, check: 0x29B1)
    public static let crc16Kermit = CRCParameters(name: "CRC-16/KERMIT", width: 16, polynomial: 0x1021,
                                                  reflectIn: true, reflectOut: true, check: 0x2189)
    public static let crc16XModem = CRCParameters(name: "CRC-16/XMODEM", width: 16, polynomial: 0x1021, check: 0x31C3)
    public static let crc16Modbus = CRCParameters(name: "CRC-16/MODBUS", width: 16, polynomial: 0x8005, initial: 0xFFFF,
                                                  reflectIn: true, reflectOut: true, check: 0x4B37)
    public static let crc16CMS = CRCParameters(name: "CRC-16/CMS", width: 16, polynomial: 0x8005, initial: 0xFFFF, check: 0xAEE7)
    public static let crc32 = CRCParameters(name: "CRC-32/ISO-HDLC", width: 32, polynomial: 0x04C1_1DB7, initial: 0xFFFF_FFFF,
                                            reflectIn: true, reflectOut: true, xorOut: 0xFFFF_FFFF, check: 0xCBF4_3926)

    /// The presets, in the order a search tries them.
    public static let presets: [CRCParameters] = [
        crc8, crc8Maxim, crc16IBM3740, crc16XModem, crc16Kermit, crc16Modbus, crc16CMS, crc32,
    ]

    public static func preset(named name: String) -> CRCParameters? {
        presets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
