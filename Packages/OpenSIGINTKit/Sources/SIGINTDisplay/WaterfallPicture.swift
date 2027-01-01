// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A small picture of part of the waterfall (for saved carrier data), and a
/// minimal PNG encoder that needs no image framework, so it works the same
/// on every platform.
public enum WaterfallPicture {
    /// RGB pixels, newest line at the top. Levels are scaled between the
    /// floor and ceiling given, so pictures saved at different times compare.
    public static func render(lines: [HistoryLine], frequency: ClosedRange<Double>, width: Int, colors: WaterfallColors,
                              floorDB: Float, ceilingDB: Float) -> (width: Int, height: Int, rgb: [UInt8])? {
        guard width > 0, !lines.isEmpty, frequency.upperBound > frequency.lowerBound, ceilingDB > floorDB else { return nil }
        let table = colors.rgbaTable()
        let last = Float(table.count / 4 - 1)
        let ordered = lines.sorted { $0.time > $1.time }
        var rgb = [UInt8](repeating: 0, count: 3 * width * ordered.count)
        for (row, line) in ordered.enumerated() {
            let levels = DisplayHistory.resample(line, visible: frequency, columns: width)
            for x in 0 ..< width {
                let t = (levels[x] - floorDB) / (ceilingDB - floorDB)
                let index = Int(min(max(t, 0), 1) * last)
                let o = 3 * (row * width + x)
                rgb[o] = table[4 * index]
                rgb[o + 1] = table[4 * index + 1]
                rgb[o + 2] = table[4 * index + 2]
            }
        }
        return (width, ordered.count, rgb)
    }

    /// An 8-bit RGB PNG (deflate "stored" blocks: uncompressed but valid).
    public static func png(width: Int, height: Int, rgb: [UInt8]) -> Data {
        var raw = Data(capacity: (3 * width + 1) * height)
        for y in 0 ..< height {
            raw.append(0) // filter: none
            raw.append(contentsOf: rgb[(3 * width * y) ..< (3 * width * (y + 1))])
        }
        var zlib = Data([0x78, 0x01])
        var offset = 0
        repeat {
            let n = min(65_535, raw.count - offset)
            let last: UInt8 = offset + n >= raw.count ? 1 : 0
            zlib.append(last)
            zlib.append(UInt8(n & 0xFF))
            zlib.append(UInt8(n >> 8))
            zlib.append(UInt8(~n & 0xFF))
            zlib.append(UInt8((~n >> 8) & 0xFF))
            zlib.append(raw[raw.startIndex + offset ..< raw.startIndex + offset + n])
            offset += n
        } while offset < raw.count
        zlib.append(bigEndian(adler32(raw)))

        var out = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var header = Data()
        header.append(bigEndian(UInt32(width)))
        header.append(bigEndian(UInt32(height)))
        header.append(contentsOf: [8, 2, 0, 0, 0]) // 8-bit, RGB, deflate, no filter, no interlace
        out.append(chunk("IHDR", header))
        out.append(chunk("IDAT", zlib))
        out.append(chunk("IEND", Data()))
        return out
    }

    private static func chunk(_ type: String, _ data: Data) -> Data {
        var out = bigEndian(UInt32(data.count))
        var body = Data(type.utf8)
        body.append(data)
        out.append(body)
        out.append(bigEndian(crc32(body)))
        return out
    }

    private static func bigEndian(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0 ..< 8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return (b << 16) | a
    }
}
