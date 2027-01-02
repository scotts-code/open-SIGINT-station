// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode
import SIGINTOperations

/// A decoded message cut where the app's own explanation of a code starts
/// and ends, so that it can look different from what was sent.
struct DecodedTextPart: Equatable {
    var text: String
    var isExplanation: Bool

    static func parts(_ text: String, explanation: String?) -> [DecodedTextPart] {
        guard let explanation, !explanation.isEmpty, let place = text.range(of: explanation) else { return [DecodedTextPart(text: text, isExplanation: false)] }
        let all = [
            DecodedTextPart(text: String(text[..<place.lowerBound]), isExplanation: false),
            DecodedTextPart(text: explanation, isExplanation: true),
            DecodedTextPart(text: String(text[place.upperBound...]), isExplanation: false),
        ]
        return all.filter { !$0.text.isEmpty }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// The text of a decoded message, for every list that shows one. The app's
/// explanation of a code that was sent (`DecodedMessage.explanationField`)
/// is in blue italics.
struct DecodedText: View {
    let text: String
    let fields: [String: String]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.backgroundProminence) private var prominence

    init(_ entry: DecodeLogEntry) {
        text = entry.text
        fields = entry.fields
    }

    init(_ line: DecodePanelLine) {
        text = line.text
        fields = line.fields
    }

    init(_ message: DecodedMessage) {
        text = message.text
        fields = message.fields
    }

    // Bits stand in columns.
    var body: some View { fields["kind"] == "bits" ? Text(styled).monospaced() : Text(styled) }

    private var styled: AttributedString {
        var out = AttributedString()
        for part in DecodedTextPart.parts(text, explanation: fields[DecodedMessage.explanationField]) {
            var piece = AttributedString(part.text)
            if part.isExplanation {
                piece.inlinePresentationIntent = .emphasized
                // On a selected row's own blue, the row's text color reads better.
                if prominence != .increased { piece.foregroundColor = blue }
            }
            out.append(piece)
        }
        return out
    }

    /// Dark on a light window, light on a dark one.
    private var blue: Color {
        colorScheme == .dark ? Color(red: 0.55, green: 0.75, blue: 1) : Color(red: 0.05, green: 0.2, blue: 0.6)
    }
}
#endif
