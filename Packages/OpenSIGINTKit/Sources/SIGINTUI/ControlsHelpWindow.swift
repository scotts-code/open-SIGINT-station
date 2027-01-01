// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI

/// Help > Mouse and Keyboard Controls: Docs/controls.md, bundled with the app
/// (the Xcode target copies it as a resource), shown in its own window so it
/// works offline and stays the same text as the repository.
struct ControlsHelpWindow: View {
    static let windowID = "controls-help"
    static let onlineURL = URL(string: HelpDocument.docsBaseURL + "controls.md")!

    private let document: HelpDocument?

    init(bundle: Bundle = .main) {
        if let url = bundle.url(forResource: "controls", withExtension: "md"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            document = HelpDocument(markdown: text)
        } else {
            document = nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let document {
                    ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                        HelpBlockView(block: block)
                    }
                } else {
                    Text("The controls page is not in this build.")
                    Link("Read it on GitHub", destination: Self.onlineURL)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .navigationTitle("Mouse and Keyboard Controls")
    }
}

/// One block of a help page. `picture` finds the image for a path.
struct HelpBlockView: View {
    let block: HelpDocument.Block
    var picture: @MainActor (String) -> Image? = { _ in nil }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(level <= 1 ? .title : level == 2 ? .title2 : .headline)
                .padding(.top, level <= 1 ? 0 : 6)
        case .paragraph(let text):
            Text(inline(text)).fixedSize(horizontal: false, vertical: true)
        case .bullets(let items):
            list(items) { _ in "•" }
        case .numbered(let items):
            list(items) { "\($0 + 1)." }
        case .image(let alt, let source):
            if let image = picture(source) {
                image.resizable().scaledToFit()
                    .frame(maxWidth: 900)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(alt)
            } else {
                Text(alt).italic().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(inline(cell)).bold()
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow(alignment: .firstTextBaseline) {
                        ForEach(0 ..< header.count, id: \.self) { column in
                            Text(inline(column < row.count ? row[column] : ""))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func list(_ items: [String], mark: @escaping (Int) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(mark(index)).monospacedDigit()
                    Text(inline(item)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
#endif
