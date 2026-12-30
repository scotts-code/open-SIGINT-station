// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles

/// One antenna input as a button in the sidebar's Receiver section: a short
/// title, the tuner it belongs to, and why it can't be picked right now.
public struct InputChoice: Equatable, Sendable, Identifiable {
    /// The input's full name in the receiver profile, such as "Tuner 1 Hi-Z".
    public var name: String
    /// The button's main text, such as "Hi-Z" or "50 Ω".
    public var title: String
    /// The tuner the input feeds, such as "Tuner 1", when the receiver has more
    /// than one; nil otherwise.
    public var tuner: String?
    /// Why the input can't take the current frequency, such as "to 30 MHz";
    /// nil when it can.
    public var limit: String?
    /// Coverage and impedance for the settings area under the buttons, such
    /// as "1 kHz to 30 MHz · 1 kΩ".
    public var summary: String
    /// The profile's notes on the input, if any, such as "Bias-T available on this input".
    public var notes: String?

    public var id: String { name }
    public var isAvailable: Bool { limit == nil }
}

public enum InputChoices {
    /// The inputs to show as buttons for one channel of a receiver. In
    /// dual-tuner mode each channel is tied to its own tuner's inputs, so the
    /// other tuner's are left out and the tuner name is dropped from the
    /// titles.
    public static func make(profile: ReceiverProfile, channel: Int, isDual: Bool, frequencyHz: Double?) -> [InputChoice] {
        var inputs = profile.inputs
        if isDual {
            let prefix = "Tuner \(channel + 1)"
            let own = inputs.filter { $0.name.hasPrefix(prefix) }
            if !own.isEmpty { inputs = own }
        }
        return inputs.map { input in
            let (tuner, rest) = splitTuner(input.name)
            return InputChoice(
                name: input.name,
                title: prettyTitle(rest),
                tuner: isDual ? nil : tuner,
                limit: limit(of: input.range, at: frequencyHz),
                summary: summary(of: input),
                notes: input.notes
            )
        }
    }

    /// Why a range can't take a frequency: "to 30 MHz" or "from 1 MHz", or
    /// nil when it can (or the frequency isn't known).
    public static func limit(of range: FrequencyRange, at frequencyHz: Double?) -> String? {
        guard let frequency = frequencyHz, !range.contains(frequency) else { return nil }
        if frequency > range.upperHz { return "to " + FrequencyFormatting.compact(hertz: range.upperHz) }
        return "from " + FrequencyFormatting.compact(hertz: range.lowerHz)
    }

    /// "Tuner 1 Hi-Z" -> ("Tuner 1", "Hi-Z"); names without a tuner come back whole.
    static func splitTuner(_ name: String) -> (tuner: String?, rest: String) {
        let words = name.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count >= 3, words[0] == "Tuner", Int(words[1]) != nil else { return (nil, name) }
        return ("Tuner \(words[1])", words.dropFirst(2).joined(separator: " "))
    }

    /// "50 ohm" -> "50 Ω".
    static func prettyTitle(_ text: String) -> String {
        text.replacingOccurrences(of: " ohm", with: " Ω")
    }

    static func summary(of input: ReceiverInput) -> String {
        var parts = [FrequencyFormatting.compact(hertz: input.range.lowerHz) + " to " + FrequencyFormatting.compact(hertz: input.range.upperHz)]
        if let ohms = input.impedanceOhms {
            parts.append(ohms >= 1_000 ? String(format: "%g kΩ", ohms / 1_000) : String(format: "%g Ω", ohms))
        }
        return parts.joined(separator: " · ")
    }
}
