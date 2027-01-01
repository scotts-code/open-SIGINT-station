// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How one kind of SSTV picture is sent.
///
/// Timings are from J. L. Barber, N7CXI, "Proposal for SSTV Mode
/// Specifications" (Dayton SSTV forum, 2000), and agree with the MIT-licensed
/// program pySSTV.
struct SSTVMode: Equatable, Sendable {
    /// What a stretch of a line holds. Y2 is the brightness of the second row
    /// of a PD line. `chroma` is R-Y in even lines and B-Y in odd ones.
    enum Part: Equatable, Sendable {
        case red, green, blue, y, y2, redMinusY, blueMinusY, chroma
    }

    struct Scan: Equatable, Sendable {
        var part: Part
        /// Seconds from the start of the line's sync pulse; before it in Scottie modes.
        var start: Double
        var length: Double
    }

    let name: String
    /// The code in the header, 7 bits.
    let code: Int
    let width: Int
    let height: Int
    /// Seconds from one sync pulse to the next.
    let period: Double
    let sync: Double
    /// From the end of the header to the first line's sync pulse.
    let firstSync: Double
    let scans: [Scan]
    let rowsPerLine: Int

    var lines: Int { height / rowsPerLine }
    var duration: Double { Double(lines) * period }
    var isLuminance: Bool { scans[0].part == .y }

    static let all: [SSTVMode] = {
        var list = [martin("Martin M1", 44, scan: 146.432), martin("Martin M2", 40, scan: 73.216)]
        list += [scottie("Scottie S1", 60, scan: 138.24), scottie("Scottie S2", 56, scan: 88.064), scottie("Scottie DX", 76, scan: 345.6)]
        list += [robot36, robot72]
        list += [pd("PD50", 93, 320, 256, scan: 91.52), pd("PD90", 99, 320, 256, scan: 170.24), pd("PD120", 95, 640, 496, scan: 121.6)]
        list += [pd("PD160", 98, 512, 400, scan: 195.584), pd("PD180", 96, 640, 496, scan: 183.04)]
        list += [pd("PD240", 97, 640, 496, scan: 244.48), pd("PD290", 94, 800, 616, scan: 228.8)]
        list += [wraase, pasokon("Pasokon P3", 113, unit: 1_000 / 4_800.0), pasokon("Pasokon P5", 114, unit: 1_000 / 3_200.0)]
        list += [pasokon("Pasokon P7", 115, unit: 1_000 / 2_400.0)]
        return list
    }()

    static func named(_ name: String) -> SSTVMode? { all.first { $0.name == name } }

    /// - Parameters: all times in milliseconds.
    private static func make(_ name: String, _ code: Int, _ width: Int, _ height: Int, period: Double, sync: Double, firstSync: Double = 0,
                             rows: Int = 1, _ scans: [(Part, Double, Double)]) -> SSTVMode {
        SSTVMode(name: name, code: code, width: width, height: height, period: period / 1_000, sync: sync / 1_000, firstSync: firstSync / 1_000,
                 scans: scans.map { Scan(part: $0.0, start: $0.1 / 1_000, length: $0.2 / 1_000) }, rowsPerLine: rows)
    }

    private static func martin(_ name: String, _ code: Int, scan: Double) -> SSTVMode {
        let gap = 0.572, sync = 4.862, first = sync + gap, next = scan + gap
        return make(name, code, 320, 256, period: first + 3 * next, sync: sync,
                    [(.green, first, scan), (.blue, first + next, scan), (.red, first + 2 * next, scan)])
    }

    /// The sync pulse is in the middle of a line, between blue and red; one more comes first.
    private static func scottie(_ name: String, _ code: Int, scan: Double) -> SSTVMode {
        let gap = 1.5, sync = 9.0, blue = -scan, green = blue - gap - scan
        return make(name, code, 320, 256, period: sync + 3 * (gap + scan), sync: sync, firstSync: sync + 2 * (gap + scan),
                    [(.green, green, scan), (.blue, blue, scan), (.red, sync + gap, scan)])
    }

    private static let robot36 = make("Robot 36", 8, 320, 240, period: 150, sync: 9, [(.y, 12, 88), (.chroma, 106, 44)])
    private static let robot72 = make("Robot 72", 12, 320, 240, period: 300, sync: 9,
                                      [(.y, 12, 138), (.redMinusY, 156, 69), (.blueMinusY, 231, 69)])
    private static let wraase = make("Wraase SC2-180", 55, 320, 256, period: 711.0225, sync: 5.5225,
                                     [(.red, 6.0225, 235), (.green, 241.0225, 235), (.blue, 476.0225, 235)])

    private static func pd(_ name: String, _ code: Int, _ width: Int, _ height: Int, scan: Double) -> SSTVMode {
        let first = 22.08
        return make(name, code, width, height, period: first + 4 * scan, sync: 20, rows: 2,
                    [(.y, first, scan), (.redMinusY, first + scan, scan), (.blueMinusY, first + 2 * scan, scan), (.y2, first + 3 * scan, scan)])
    }

    private static func pasokon(_ name: String, _ code: Int, unit: Double) -> SSTVMode {
        let first = 30 * unit, scan = 640 * unit, next = 645 * unit
        return make(name, code, 640, 496, period: 1_965 * unit, sync: 25 * unit,
                    [(.red, first, scan), (.green, first + next, scan), (.blue, first + 2 * next, scan)])
    }

    /// Robot 36: seconds from the sync pulse to the separator that tells even
    /// lines (black) from odd ones (white), and its length.
    static let chromaMark = (start: 0.1, length: 0.0045)
}

/// Tones of an SSTV signal, hertz.
enum SSTVTone {
    static let sync = 1_200.0, black = 1_500.0, white = 2_300.0, leader = 1_900.0
    static let one = 1_100.0, zero = 1_300.0
}

/// Brightness and color difference to red, green and blue and back (ITU-R
/// BT.601, as in Barber's paper), all 0 to 255.
enum SSTVColor {
    static func rgb(y: Double, redMinusY: Double, blueMinusY: Double) -> (Double, Double, Double) {
        let l: Double = 1.164383 * (y - 16)
        let r: Double = redMinusY - 128, b: Double = blueMinusY - 128
        let green: Double = l - 0.812968 * r - 0.391762 * b
        return (l + 1.596027 * r, green, l + 2.017232 * b)
    }

    static func yuv(_ r: Double, _ g: Double, _ blue: Double) -> (y: Double, redMinusY: Double, blueMinusY: Double) {
        func sum(_ base: Double, _ a: Double, _ b: Double, _ c: Double) -> Double { base + a * r + b * g + c * blue }
        return (sum(16, 0.256788, 0.504129, 0.097906), sum(128, 0.439216, -0.367788, -0.071427), sum(128, -0.148223, -0.290993, 0.439216))
    }
}
