// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A help page read from one of the Markdown files in Docs, so the app shows
/// the same text as the repository without keeping a second copy. Only what
/// those pages use is understood: headings, paragraphs, bullet lists and
/// pipe tables. Inline Markdown (bold, code, links) is left in the text for
/// the view to render.
public struct HelpDocument: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullets([String])
        case table(header: [String], rows: [[String]])
    }

    public var blocks: [Block]

    /// Where links to other pages in Docs point, since only some pages are
    /// bundled with the app.
    public static let docsBaseURL = "https://github.com/scotts-code/open-SIGINT-station/blob/main/Docs/"

    public init(markdown: String) {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var tableLines: [String] = []

        func flush() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph = []
            }
            if !bullets.isEmpty {
                blocks.append(.bullets(bullets))
                bullets = []
            }
            if !tableLines.isEmpty {
                let rows = tableLines.map(Self.cells).filter { !Self.isSeparator($0) }
                if let header = rows.first { blocks.append(.table(header: header, rows: Array(rows.dropFirst()))) }
                tableLines = []
            }
        }

        for raw in markdown.components(separatedBy: .newlines) {
            let line = Self.resolvingLinks(raw.trimmingCharacters(in: .whitespaces))
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("|") {
                if tableLines.isEmpty { flush() }
                tableLines.append(line)
            } else if line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                blocks.append(.heading(level: level, text: line.dropFirst(level).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                if !paragraph.isEmpty || !tableLines.isEmpty { flush() }
                bullets.append(String(line.dropFirst(2)))
            } else if !bullets.isEmpty, paragraph.isEmpty, raw.hasPrefix(" ") {
                // A wrapped bullet continues on an indented line.
                bullets[bullets.count - 1] += " " + line
            } else {
                if !bullets.isEmpty || !tableLines.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        flush()
        self.blocks = blocks
    }

    /// The cells of one table row, without the outer pipes.
    static func cells(_ line: String) -> [String] {
        var body = Substring(line)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// True for the `|---|---|` line under a table header.
    static func isSeparator(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }
    }

    /// Points `](page.md)` links at the page on GitHub.
    static func resolvingLinks(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let open = rest.range(of: "](") {
            out += rest[..<open.upperBound]
            rest = rest[open.upperBound...]
            guard let close = rest.firstIndex(of: ")") else { break }
            let target = String(rest[..<close])
            if !target.contains(":"), !target.hasPrefix("#"), target.hasSuffix(".md") || target.contains(".md#") {
                out += docsBaseURL + target
            } else {
                out += target
            }
            rest = rest[close...]
        }
        return out + rest
    }
}
