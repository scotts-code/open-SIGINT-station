// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode

/// Live P25 and System Fusion come a frame at a time, each with what is
/// known so far. This makes one line of every call.
enum DigitalCallLines {
    /// Fields that tell calls apart, and how long a call may be unheard.
    private static func rules(for piece: DecodeLogEntry) -> (same: [String], gap: TimeInterval)? {
        switch piece.decoderID {
        case P25Decoder.id: return (["kind", "nac", "radio", "talkgroup", "calledRadio"], piece.fields["kind"] == "call" ? 0.5 : 5)
        case FusionDecoder.id: return (["kind", "caller", "called"], 0.5)
        default: return nil
        }
    }

    /// Puts a piece into the line it continues, or drops one that is listed
    /// already, as when a recording plays in a loop. False when it starts a
    /// new line.
    static func join(_ piece: DecodeLogEntry, into lines: inout [DecodeLogEntry]) -> Bool {
        // A whole call, from a box, has no "until".
        guard let (same, gap) = rules(for: piece), piece.fields["until"] != nil else { return false }
        func isOurs(_ line: DecodeLogEntry) -> Bool {
            line.decoderID == piece.decoderID && line.source == piece.source && line.fields["until"] != nil && line.fields["kind"] == piece.fields["kind"]
        }
        if lines.contains(where: { isOurs($0) && piece.time >= $0.time.addingTimeInterval(-0.05) && piece.end <= $0.end.addingTimeInterval(0.05) }) { return true }
        guard piece.fields["start"] == nil, let i = lines.lastIndex(where: isOurs) else { return false }
        let pause = piece.time.timeIntervalSince(lines[i].end)
        guard pause > -0.05, pause < gap, same.allSatisfy({ key in
            guard let a = lines[i].fields[key], let b = piece.fields[key] else { return true }
            return a == b
        }) else { return false }
        var fields = lines[i].fields.merging(piece.fields) { _, new in new }
        // Once known to be encrypted, or read at all, it stays so.
        if let old = lines[i].fields["encryption"], let new = piece.fields["encryption"], old == "encrypted" || new == "unknown" {
            for key in ["encryption", "cipher", "key"] { fields[key] = lines[i].fields[key] }
        }
        fields["seconds"] = String(format: "%.2f", piece.end.timeIntervalSince(lines[i].time))
        lines[i].fields = fields
        lines[i].text = piece.decoderID == P25Decoder.id ? P25Decoder.text(fields) : FusionDecoder.text(fields)
        lines[i].snrDB = piece.snrDB ?? lines[i].snrDB
        return true
    }
}
