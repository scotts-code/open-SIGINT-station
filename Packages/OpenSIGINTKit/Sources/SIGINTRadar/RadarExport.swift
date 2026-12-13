// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTMeasure

public extension RadarAnalysis {
    /// The pulse table as CSV: one row per pulse of every emitter, with the
    /// emitter's id and whether the pulse was clipped (requirement A-10).
    func pulseTableCSV() -> String {
        var lines = ["emitter,toa_s,pw_s,frequency_hz,amplitude_dbfs,snr_db,rise_s,fall_s,chirp_hz_per_s,clipped"]
        for emitter in emitters {
            for p in emitter.pulses {
                var fields: [String] = []
                fields.append(String(emitter.id))
                fields.append(String(format: "%.9f", p.timeOfArrival))
                fields.append(String(format: "%.9e", p.pulseWidth))
                fields.append(String(format: "%.1f", p.frequency))
                fields.append(String(format: "%.2f", p.amplitudeDBFS))
                fields.append(String(format: "%.1f", p.snrDB))
                fields.append(p.riseTime.map { String(format: "%.3e", $0) } ?? "")
                fields.append(p.fallTime.map { String(format: "%.3e", $0) } ?? "")
                fields.append(String(format: "%.1f", p.chirpRate))
                fields.append(p.clipped.map { $0 ? "1" : "0" } ?? "")
                lines.append(fields.joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The emitters' measurement reports as pretty-printed JSON.
    func reportsJSON() throws -> Data {
        try emitters.map(\.report).jsonData()
    }
}
