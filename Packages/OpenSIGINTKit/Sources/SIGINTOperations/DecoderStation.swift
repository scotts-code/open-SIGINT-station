// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTStation

/// The signal the live decoders read, and what is set around it.
package struct DecoderStream {
    package var capture: SourceEngine
    /// The tuner to read, whichever one is on screen.
    package var tuner: Int
    /// A played recording goes at its own times, so the decoders that go by
    /// the clock (FT8, FT4 and WSPR) wait for a receiver.
    package var isRecording: Bool
    /// Half the width that is clean enough to decode.
    package var usableHalfWidth: Double
    /// The band the user set, for the decoders told to look there.
    package var analysisBand: ClosedRange<Double>?
    package var listenHz: Double?
    /// The Listen filter's edges from the Listen frequency.
    package var listenFilter: ClosedRange<Double>
    /// What the decoders leave out, radio frequencies.
    package var notches: [NotchBand]

    package init(capture: SourceEngine, tuner: Int, isRecording: Bool, usableHalfWidth: Double, analysisBand: ClosedRange<Double>? = nil,
                 listenHz: Double? = nil, listenFilter: ClosedRange<Double> = -300 ... 300, notches: [NotchBand] = []) {
        self.capture = capture
        self.tuner = tuner
        self.isRecording = isRecording
        self.usableHalfWidth = usableHalfWidth
        self.analysisBand = analysisBand
        self.listenHz = listenHz
        self.listenFilter = listenFilter
        self.notches = notches
    }
}

/// What the live decoders ask of the station they run on. In the app the
/// decoder controller answers for the station; in tests a stand-in does.
@MainActor
package protocol DecoderStation: AnyObject {
    /// Nil with no receiver and no recording open.
    var decoderStream: DecoderStream? { get }
    /// Why decoding stands still for now, such as a self-test; nil when it goes on.
    var decodingPause: String? { get }
    /// D-STAR is the Listen mode, so it is decoded whatever its switch says.
    var listensToDStar: Bool { get }
    /// Aircraft messages a receiver brought in (not a recording).
    func aircraftHeard(_ frames: [HeardFrame])
    func log(_ text: String)
}
