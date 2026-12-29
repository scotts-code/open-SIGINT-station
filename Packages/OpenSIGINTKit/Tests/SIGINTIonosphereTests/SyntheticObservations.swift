// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIonosphere

/// Small repeatable noise source (SplitMix64, Box-Muller).
struct TestNoise {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
    }

    mutating func gaussian() -> Double {
        (-2 * log(1 - uniform())).squareRoot() * cos(2 * .pi * uniform())
    }
}

/// Carrier phase and code for one satellite with a known electron content:
/// range, receiver clock, code and phase noise, and cycle slips on request.
struct SyntheticSatellite {
    static let gps = FrequencyPair(firstName: "L1", secondName: "L2", firstHz: 1_575.42e6, secondHz: 1_227.60e6)
    static let start = 1_715_299_200.0 // 10 May 2024, 00:00

    var number = 1
    var pair = gps
    var interval = 30.0
    var count = 480
    /// Electron content in TECU, seconds after the start.
    var tec: (Double) -> Double = { t in 40 + 25 * cos(2 * .pi * t / 43_200) }
    var phaseNoise = 0.002 // meters
    var codeNoise = 0.3
    /// Satellite and receiver delay between the codes, meters.
    var codeBias = 3.0
    /// Epoch: cycles lost on the first and second carrier.
    var slips: [Int: (Int, Int)] = [:]
    var missing: Set<Int> = []
    var signal: (Int) -> Double = { _ in 46 }
    var hasCodes = true

    func track() -> SatelliteTrack {
        var noise = TestNoise(seed: UInt64(number) * 7_919 + 11)
        let l1 = 299_792_458 / pair.firstHz, l2 = 299_792_458 / pair.secondHz
        var track = SatelliteTrack(satellite: GNSSSatellite(system: "G", number: number), pair: pair, times: [], phase1: [], phase2: [],
                                   code1: [], code2: [], signal: [], lostLock: [])
        var n1 = 12_345.0, n2 = -5_432.0
        for i in 0 ..< count {
            if let slip = slips[i] {
                n1 += Double(slip.0)
                n2 += Double(slip.1)
            }
            if missing.contains(i) { continue }
            let t = Double(i) * interval
            let range = 2.2e7 + 600 * t - 0.02 * t * t + 3e5 * sin(t / 3_000)
            let delay1 = 40.3082e16 * tec(t) / (pair.firstHz * pair.firstHz)
            let delay2 = 40.3082e16 * tec(t) / (pair.secondHz * pair.secondHz)
            track.times.append(Self.start + t)
            track.phase1.append((range - delay1 + phaseNoise * noise.gaussian()) / l1 + n1)
            track.phase2.append((range - delay2 + phaseNoise * noise.gaussian()) / l2 + n2)
            track.code1.append(hasCodes ? range + delay1 + codeNoise * noise.gaussian() : .nan)
            track.code2.append(hasCodes ? range + delay2 + codeBias + codeNoise * noise.gaussian() : .nan)
            track.signal.append(signal(i))
            track.lostLock.append(false)
        }
        return track
    }

    static func file(_ satellites: [SyntheticSatellite]) -> GNSSObservations {
        var file = GNSSObservations()
        file.tracks = satellites.map { $0.track() }
        file.interval = satellites.first?.interval
        return file
    }
}

/// Writes tracks as RINEX, so that whole files can be tested.
enum RINEXWriter {
    static func version3(_ file: GNSSObservations) -> String {
        func header(_ body: String, _ label: String) -> String { body.padding(toLength: 60, withPad: " ", startingAt: 0) + label }
        var lines = [
            header("     3.04           OBSERVATION DATA    G", "RINEX VERSION / TYPE"),
            header("G    5 L1C L2W C1C C2W S1C", "SYS / # / OBS TYPES"),
            header("  2024     5    10     0     0    0.0000000     GPS", "TIME OF FIRST OBS"),
            header("", "END OF HEADER"),
        ]
        func field(_ value: Double, _ flag: String = " ") -> String { value.isNaN ? String(repeating: " ", count: 16) : String(format: "%14.3f", value) + flag + " " }
        var rows: [Double: [String]] = [:]
        for track in file.tracks {
            for i in track.times.indices {
                rows[track.times[i], default: []].append(track.satellite.description + field(track.phase1[i], track.lostLock[i] ? "1" : " ")
                    + field(track.phase2[i]) + field(track.code1[i]) + field(track.code2[i]) + field(track.signal[i]))
            }
        }
        for (time, list) in rows.sorted(by: { $0.key < $1.key }) {
            let t = time - SyntheticSatellite.start
            let hour = Int(t / 3_600), minute = Int(t / 60) % 60
            let second = t - Double(hour * 3_600 + minute * 60)
            lines.append(String(format: "> 2024 05 10 %02d %02d%11.7f  0%3d", hour, minute, second, list.count))
            lines += list
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
