// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

/// How one live band is doing, for the Decoders window.
public struct DecodeJobStatus: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var lastWindow: Date?
    public var lastCount = 0
    public var total = 0
    public var problem: String?
    /// D-STAR, CW and RTTY: whether the last window held that kind of signal, readable or not.
    public var hearsSignal = false
    /// ADS-B: aircraft on the list.
    public var aircraft = 0
    /// Weather balloons on the list.
    public var balloons = 0
    public var decoderID = ""
    /// The band it reads.
    public var lowerHz = 0.0
    public var upperHz = 0.0
    /// Its band comes from the Listen frequency or filter.
    package var followsListen = false
    /// The decoder's key in `PlacedDecoder`.
    package var key: String { DecodeJob.key(id) }
    /// End of the last window in which it was reading.
    package var lastRead: Date?

    /// The label without its frequency: "RTTY".
    package var name: String { label.split(separator: " ").dropLast(2).joined(separator: " ") }

    /// Whether it is reading a signal. Holds for 5 s, or until the next
    /// slot has been read, so a pause between words does not count as an end.
    public var isReading: Bool {
        guard problem == nil, let lastWindow, let lastRead else { return false }
        return lastWindow.timeIntervalSince(lastRead) < 5
    }

    /// What the job is doing, in a few words. `clock` writes a time in UTC and in local time.
    package func text(clock: (Date) -> String) -> String {
        if let problem { return problem }
        if id.hasPrefix("cw") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            return (hearsSignal ? "Morse signal, reading it" : "listening, no Morse found now") + read
        }
        if id.hasPrefix("adsb") {
            let list = aircraft == 1 ? "1 aircraft on the list" : "\(aircraft) aircraft on the list"
            if lastWindow == nil { return "listening" }
            if lastCount == 0 { return "listening, no aircraft heard now" + (total == 0 ? "" : ", " + list) }
            return "reading aircraft, " + list + ", \(total) messages so far"
        }
        if id.hasPrefix(RadiosondeDecoder.id) {
            let list = balloons == 1 ? "1 balloon on the list" : "\(balloons) balloons on the list"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "reading a balloon" : "listening, no balloon heard now") + (balloons == 0 ? "" : ", " + list)
        }
        if id.hasPrefix("rtty") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            if lastCount > 0 { return "RTTY signal, reading it" + read }
            return (hearsSignal ? "two-tone signal, but no RTTY text in it now" : "listening, no pair of RTTY tones found now") + read
        }
        if id.hasPrefix("fsk") {
            if lastWindow == nil { return "listening" }
            return hearsSignal ? "two-tone signal found" : "listening, no two-tone signal found now"
        }
        for (prefix, name) in [("psk31", "PSK31"), ("mfsk16", "MFSK16")] where id.hasPrefix(prefix) {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "line" : "lines") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "\(name) signal, reading it" : "listening, no \(name) text found now") + read
        }
        if id.hasPrefix("aprs") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "packet" : "packets") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "reading packets" : "listening, no packet heard now") + read
        }
        if id.hasPrefix("sstv") {
            let read = total == 0 ? "" : ", \(total) \(total == 1 ? "picture" : "pictures") so far"
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "receiving a picture" : "listening, no SSTV picture found now") + read
        }
        if id.hasPrefix("selcal") {
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "call heard" : "listening, no call heard now") + (total == 0 ? "" : ", \(total) \(total == 1 ? "call" : "calls") so far")
        }
        if let voice = [P25Decoder.id: "P25", FusionDecoder.id: "System Fusion"][key] {
            if lastWindow == nil { return "listening" }
            return (lastCount > 0 ? "\(voice) signal, reading it" : "listening, no \(voice) signal now") + (total == 0 ? "" : ", \(total) listed")
        }
        guard id.hasPrefix("dstar") else {
            guard let lastWindow else { return "listening, first decode at the end of the slot" }
            return "\(lastCount) in the window to \(clock(lastWindow)), \(total) in all"
        }
        let read = total == 0 ? "" : ", \(total) listed"
        if lastWindow == nil { return "listening" }
        if lastCount > 0 { return "D-STAR signal, reading it" + read }
        if hearsSignal { return "D-STAR signal, " + (total == 0 ? "nothing readable in it yet" : "nothing new in it") + read }
        return "listening, no D-STAR signal now" + read
    }
}

/// A picture in the Decoders window, whole or as far as it has come.
public struct ReceivedPicture: Identifiable, Equatable, Sendable {
    public var id: Int
    /// The live job it comes from; nil for a box.
    package var jobID: String?
    /// The decoder's own name for it, to find it again when more has come.
    package var key: String?
    /// When its first line began.
    public var time: Date
    public var source: String
    public var frequencyHz: Double
    public var snrDB: Double?
    /// "Martin M1".
    public var mode: String
    /// The picture in words, as the log has it.
    public var text: String
    public var picture: DecodedPicture

    /// A file name with the mode and the time (UTC).
    public var fileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return "sstv_\(formatter.string(from: time))_\(mode.replacingOccurrences(of: " ", with: "-")).png"
    }
}

/// A Meshtastic sender heard, built from the decoded packets.
public struct MeshNodeSummary: Equatable, Sendable, Identifiable {
    public var id: String
    public var firstHeard: Date
    public var lastHeard: Date
    public var packets: Int
    public var preset: String?
    public var frequencyHz: Double
    /// Hops the last packet had taken; 0 is heard directly.
    public var hops: Int?
    /// Level and SNR of the last packet heard directly (relays measure the relay).
    public var directPowerDBFS: Double?
    public var directSNRDB: Double?
    public var longName: String?
    public var shortName: String?
}
