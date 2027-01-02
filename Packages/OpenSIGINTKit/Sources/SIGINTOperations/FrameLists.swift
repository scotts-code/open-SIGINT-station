// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

/// A Mode S message and the aircraft it belongs to, as it stands after it.
package struct HeardFrame: Sendable {
    package var frame: ModeSFrame
    package var aircraft: Aircraft
    package var time: Date
    package var powerDBFS: Double?
}

/// Puts the frames of aircraft and weather balloons together.
package enum FrameLists {
    @discardableResult
    package static func track(_ list: [DecodeLogEntry], in tracker: inout AircraftTracker) -> [HeardFrame] {
        list.compactMap { entry in
            guard let frame = entry.fields["raw"].flatMap(ModeSFrame.init(hex:)) else { return nil }
            let power = entry.fields["powerDBFS"].flatMap(Double.init)
            let aircraft = tracker.add(frame, at: entry.time, powerDBFS: power, snrDB: entry.snrDB)
            return HeardFrame(frame: frame, aircraft: aircraft, time: entry.time, powerDBFS: power)
        }
    }

    /// One log line per aircraft for the frames of a box.
    package static func perAircraft(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        var tracker = AircraftTracker()
        track(list, in: &tracker)
        return tracker.all.compactMap { aircraft in
            guard var line = list.first else { return nil }
            line.time = aircraft.firstHeard
            line.snrDB = aircraft.snrDB
            line.text = aircraft.summary
            line.fields = ["address": aircraft.id]
            return line
        }
    }

    /// Puts the frames of weather balloons together.
    package static func track(_ list: [DecodeLogEntry], in sondes: inout SondeTracker) {
        for entry in list {
            sondes.add(type: entry.fields["type"], raw: entry.fields["raw"], frequencyHz: entry.frequencyHz, at: entry.time, snrDB: entry.snrDB)
        }
    }

    /// One log line per balloon for the frames of a box.
    package static func perBalloon(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        var sondes = SondeTracker()
        track(list, in: &sondes)
        return sondes.all.compactMap { sonde in
            guard var line = list.first else { return nil }
            line.time = sonde.firstHeard
            line.frequencyHz = sonde.frequencyHz
            line.snrDB = sonde.snrDB
            line.text = sonde.summary
            line.fields = sonde.serial.map { ["serial": $0] } ?? [:]
            return line
        }
    }
}
