// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One frame of a Vaisala RS41, sent once a second: blocks of data, each with
/// its own check sum.
struct RS41Frame: Equatable {
    /// The bits that start every frame, as sent.
    static let sync: [UInt8] = bits(of: [0x10, 0xB6, 0xCA, 0x11, 0x22, 0x96, 0x12, 0xF8])
    static let baud = 4_800.0
    /// How far each tone is from the middle: 2.4 kHz by the data sheet.
    static let deviation = 2_000.0 ... 2_800.0
    static let bytes = 320
    /// With data from instruments that ride along, such as an ozone sonde.
    static let extendedBytes = 518
    static let headerBytes = 8
    /// Where the type is, and the first block after it.
    static let typeAt = 56, blocksAt = 57

    /// Blocks whose check sum is right, by type.
    private(set) var blocks: [UInt8: [UInt8]] = [:]
    /// The frame, without its scrambling.
    let data: [UInt8]

    enum Block {
        static let filler: UInt8 = 0x76, measurements: UInt8 = 0x7A, measurementsWithoutPressure: UInt8 = 0x7F
        static let status: UInt8 = 0x79, position: UInt8 = 0x7B, satellites: UInt8 = 0x7C, instruments: UInt8 = 0x7E
        static let newPosition: UInt8 = 0x82
        static let encrypted: Set<UInt8> = [0x80, 0x78]
    }

    /// The scrambling, which repeats every 64 bytes.
    static let mask: [UInt8] = [
        0x96, 0x83, 0x3E, 0x51, 0xB1, 0x49, 0x08, 0x98, 0x32, 0x05, 0x59, 0x0E, 0xF9, 0x44, 0xC6, 0x26,
        0x21, 0x60, 0xC2, 0xEA, 0x79, 0x5D, 0x6D, 0xA1, 0x54, 0x69, 0x47, 0x0C, 0xDC, 0xE8, 0x5C, 0xF1,
        0xF7, 0x76, 0x82, 0x7F, 0x07, 0x99, 0xA2, 0x2C, 0x93, 0x7C, 0x30, 0x63, 0xF5, 0x10, 0x2E, 0x61,
        0xD0, 0xBC, 0xB4, 0xB6, 0x06, 0xAA, 0xF4, 0x23, 0x78, 0x6E, 0x3B, 0xAE, 0xBF, 0x7B, 0x4C, 0xC1,
    ]

    /// Bytes as the sonde sends them, lowest bit first.
    static func bits(of bytes: [UInt8]) -> [UInt8] { bytes.flatMap { byte in (0 ..< 8).map { byte >> UInt8($0) & 1 } } }

    static func scramble(_ bytes: [UInt8]) -> [UInt8] { bytes.enumerated().map { $1 ^ mask[$0 % mask.count] } }

    /// Checks the blocks of a frame without its scrambling.
    init(data: [UInt8]) {
        self.data = data
        var at = Self.blocksAt
        while at + 4 <= data.count {
            let length = Int(data[at + 1]), end = at + 2 + length
            guard end + 2 <= data.count else { break }
            let body = Array(data[(at + 2) ..< end])
            if Self.checkSum(body) == UInt16(data[end]) | UInt16(data[end + 1]) << 8 { blocks[data[at]] = body }
            at = end + 2
        }
    }

    /// Puts a received frame right as far as its Reed-Solomon codes can.
    /// Returns nil when nothing in it can be trusted.
    static func read(received: [UInt8]) -> (frame: RS41Frame, corrected: Int)? {
        var data = scramble(received)
        let isLong = data.count > bytes
        let message = ((isLong ? extendedBytes : bytes) - typeAt) / 2
        var corrected = 0, whole = true
        // Two codes share the frame, byte by byte in turn.
        for code in 0 ..< 2 {
            let parity = headerBytes + code * SondeReedSolomon.checkBytes
            var word = Array(data[parity ..< parity + SondeReedSolomon.checkBytes])
            for i in 0 ..< message { word.append(data[typeAt + code + 2 * i]) }
            guard let wrong = SondeReedSolomon.correct(&word) else {
                whole = false
                continue
            }
            corrected += wrong
            for i in 0 ..< SondeReedSolomon.checkBytes { data[parity + i] = word[i] }
            for i in 0 ..< message { data[typeAt + code + 2 * i] = word[SondeReedSolomon.checkBytes + i] }
        }
        let frame = RS41Frame(data: data)
        // A check sum alone is right by chance now and then: then two must be.
        let useful = frame.blocks.keys.filter { $0 != Block.filler }.count
        guard useful >= (whole ? 1 : 2) else { return nil }
        return (frame, corrected)
    }

    /// CRC-16 with polynomial 0x1021, starting from 0xFFFF.
    static func checkSum(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0 ..< 8 { crc = crc & 0x8000 != 0 ? crc << 1 ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    /// The sonde itself: who it is, and one sixteenth of a kilobyte or so of its calibration.
    struct Status: Equatable {
        var number: Int
        var serial: String
        var batteryVolts: Double
        var isFalling: Bool
        /// Kind of encryption; 3 and 4 are the military sondes whose data is encrypted.
        var encryption: Int
        var pieceNumber: Int
        var piece: [UInt8]
    }

    var status: Status? {
        guard let b = blocks[Block.status], b.count >= 40 else { return nil }
        let name = b[2 ..< 10]
        guard name.allSatisfy({ (48 ... 57).contains($0) || (65 ... 90).contains($0) }) else { return nil }
        return Status(number: Int(b.u16(0)), serial: String(decoding: name, as: UTF8.self), batteryVolts: Double(b[0x0A]) / 10,
                      isFalling: b.u16(0x0D) & 2 != 0, encryption: Int(b[0x0F]), pieceNumber: Int(b[0x17]), piece: Array(b[0x18 ..< 0x28]))
    }

    var isEncrypted: Bool {
        blocks.keys.contains(where: Block.encrypted.contains) || status.map { $0.encryption == 3 || $0.encryption == 4 } ?? false
    }

    var hasInstruments: Bool { blocks[Block.instruments] != nil }

    /// The sensors as counted: each with a low and a high reference.
    struct Measurements: Equatable {
        struct Sensor: Equatable {
            var main: Double, low: Double, high: Double
            /// Where it lies between the references, 0 to 1.
            var share: Double? { main > 0 && high != low ? (main - low) / (high - low) : nil }
        }
        var temperature: Sensor, humidity: Sensor, humiditySensorTemperature: Sensor
        var pressure: Sensor?
        /// The pressure sensor's own temperature, °C.
        var pressureSensorTemperature = 0.0
    }

    var measurements: Measurements? {
        guard let b = blocks[Block.measurements] ?? blocks[Block.measurementsWithoutPressure], b.count >= 27 else { return nil }
        func sensor(_ n: Int) -> Measurements.Sensor {
            Measurements.Sensor(main: Double(b.u24(9 * n)), low: Double(b.u24(9 * n + 3)), high: Double(b.u24(9 * n + 6)))
        }
        var m = Measurements(temperature: sensor(0), humidity: sensor(1), humiditySensorTemperature: sensor(2))
        if b.count >= 40, blocks[Block.measurements] != nil {
            m.pressure = sensor(3)
            m.pressureSensorTemperature = Double(Int16(bitPattern: b.u16(0x26))) / 100
        }
        return m
    }

    /// Place and movement in meters and meters a second from the Earth's center.
    struct Place: Equatable {
        var xyz: [Double]
        var velocity: [Double]
        var satellites: Int?
    }

    var place: Place? {
        if let b = blocks[Block.position], b.count >= 21 {
            guard b[0x12] >= 4 else { return nil }
            return Place(xyz: (0 ..< 3).map { Double(b.i32(4 * $0)) / 100 },
                         velocity: (0 ..< 3).map { Double(Int16(bitPattern: b.u16(12 + 2 * $0))) / 100 }, satellites: Int(b[0x12]))
        }
        if let b = blocks[Block.newPosition], b.count >= 18 {
            return Place(xyz: (0 ..< 3).map { Double(b.i32(4 * $0)) / 100 },
                         velocity: (0 ..< 3).map { Double(Int16(bitPattern: b.u16(12 + 2 * $0))) / 100 }, satellites: nil)
        }
        return nil
    }
}

extension Array where Element == UInt8 {
    /// Little-endian numbers.
    func u16(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    func u24(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(self[at + 2]) << 16 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
    func i32(_ at: Int) -> Int32 { Int32(bitPattern: u32(at)) }
    func f32(_ at: Int) -> Double { Double(Float(bitPattern: u32(at))) }

    var hexText: String { map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined() }

    init?(hexText: String) {
        let digits = hexText.utf8.map { Character(UnicodeScalar($0)).hexDigitValue }
        guard digits.count % 2 == 0, digits.allSatisfy({ $0 != nil }) else { return nil }
        self = stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0]! << 4 | digits[$0 + 1]!) }
    }
}
