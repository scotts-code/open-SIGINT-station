// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

extension Station {
    /// Set by the importer where a file's tone setting could not be read, so
    /// the station says so instead of looking as if it had none.
    static let unreadToneField = "UnreadTone"

    /// The access tones the file gave, in words, or nil without any: "sends
    /// tone 100.0 Hz", "sends tone 100.0 Hz, opens on tone 123.0 Hz". The app
    /// shows them and keeps them for export; Listen doesn't use them.
    public var toneText: String? {
        if let unread = fields[Self.unreadToneField] { return "tone setting not read (\(unread))" }
        let repeater = fields["rToneFreq"].map { "tone \($0) Hz" }
        let squelch = fields["cToneFreq"].map { "tone \($0) Hz" }
        let sentCode = fields["DtcsCode"].map { "DCS \($0)" }
        let polarity = fields["DtcsPolarity"] ?? "NN"
        let inverted = { (code: String?, isReceive: Bool) -> String? in
            let letter = isReceive ? polarity.last : polarity.first
            return code.map { letter == "R" ? $0 + " inverted" : $0 }
        }
        switch fields["Tone"] ?? "" {
        case "": return nil
        case "Tone": return Self.words(sent: repeater, heard: nil)
        case "TSQL": return Self.words(sent: squelch, heard: squelch)
        // CHIRP has one code here: the receive code counts only for Cross.
        case "DTCS": return Self.words(sent: inverted(sentCode, false), heard: inverted(sentCode, true))
        case "Cross":
            let sides = (fields["CrossMode"] ?? "Tone->Tone").components(separatedBy: "->")
            guard sides.count == 2 else { return "tones: " + (fields["CrossMode"] ?? "") }
            let heardCode = (fields["RxDtcsCode"] ?? fields["DtcsCode"]).map { "DCS \($0)" }
            return Self.words(sent: sides[0] == "Tone" ? repeater : sides[0] == "DTCS" ? inverted(sentCode, false) : nil,
                              heard: sides[1] == "Tone" ? squelch : sides[1] == "DTCS" ? inverted(heardCode, true) : nil)
        case let other: return "tone setting " + other
        }
    }

    private static func words(sent: String?, heard: String?) -> String? {
        switch (sent, heard) {
        case (nil, nil): return nil
        case let (sent?, nil): return "sends " + sent
        case let (nil, heard?): return "opens on " + heard
        case let (sent?, heard?): return sent == heard ? "sends and opens on " + sent : "sends \(sent), opens on \(heard)"
        }
    }
}
