// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore

/// The grey line under the Record buttons. File names carry the start time
/// in UTC to the second, so two recordings a few seconds apart looked the
/// same there; this reads the time and frequency back out of the name and
/// shows them in local time instead.
public enum RecordingLabel {
    /// "Recording since 11:43:47 PM · 7150 kHz" while recording, "Last saved:
    /// 11:43:47 PM · 7150 kHz" after. Names this app didn't make fall back to
    /// the file name.
    public static func text(fileName: String, isRecording: Bool,
                            timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        guard let parts = parse(fileName) else { return fileName }
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = timeZone
        time.dateStyle = Calendar.current.isDate(parts.start, inSameDayAs: Date()) ? .none : .short
        time.timeStyle = .medium
        var text = (isRecording ? "Recording since " : "Last saved: ") + time.string(from: parts.start)
        if let hertz = parts.frequencyHz { text += " · " + FrequencyFormatting.compact(hertz: hertz) }
        return text
    }

    /// "0:02:03": always hours, minutes and seconds, so the text keeps its
    /// width while it counts.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", total / 3_600, total / 60 % 60, total % 60)
    }

    /// The start time and frequency in a name such as
    /// "rec_20261222T044312Z_7150kHz" or
    /// "audio_20261222T044312Z_7150.000kHz_USB.wav".
    static func parse(_ fileName: String) -> (start: Date, frequencyHz: Double?)? {
        let pieces = fileName.split(separator: "_")
        guard let stamp = pieces.first(where: { $0.count == 16 && $0.hasSuffix("Z") && $0.dropFirst(8).first == "T" }) else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let start = parser.date(from: String(stamp)) else { return nil }
        let frequency = pieces.lazy.compactMap { piece -> Double? in
            guard piece.hasSuffix("kHz") else { return nil }
            return Double(piece.dropLast(3)).map { $0 * 1e3 }
        }.first
        return (start, frequency)
    }
}
