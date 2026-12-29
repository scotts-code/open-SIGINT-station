// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SIGINTDisplay
import SwiftUI

/// Back and Forward buttons, and a Recent pop-up button listing the
/// frequencies visited this session (newest first; the current one ticked).
struct TuningHistoryControls: View {
    let history: FrequencyHistory
    /// "receiver" or "listening", for the tooltips.
    let what: String
    let step: (Int) -> Void
    let go: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button { step(-1) } label: { Label("Back", systemImage: "chevron.backward") }
                .disabled(!history.canGoBack)
                .help("Go back to the \(what) frequency before this one (this session only).")
            Button { step(1) } label: { Label("Forward", systemImage: "chevron.forward") }
                .labelStyle(.iconOnly)
                .disabled(!history.canGoForward)
                .help("Go forward again after Back.")
            Menu("Recent") {
                ForEach(Array(history.entries.enumerated()).reversed(), id: \.offset) { position, frequency in
                    Button {
                        go(position)
                    } label: {
                        if position == history.index {
                            Label(Self.text(frequency), systemImage: "checkmark")
                        } else {
                            Text(Self.text(frequency))
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(history.entries.count < 2)
            .help("The \(what) frequencies visited this session, newest first. A drag or a run of quick changes counts as one.")
        }
        .controlSize(.small)
    }

    static func text(_ frequency: Double) -> String {
        String(format: "%.6f MHz", frequency / 1e6)
    }
}
#endif
