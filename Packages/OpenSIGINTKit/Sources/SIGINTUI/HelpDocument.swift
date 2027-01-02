// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A help page read from one of the Markdown files in Docs, so the app shows
/// the same text as the repository without keeping a second copy. Only what
/// those pages use is understood: headings, paragraphs, bullet and numbered
/// lists, pictures on a line of their own and pipe tables. Comments on one
/// line are left out. Inline Markdown (bold, code, links) is left in the text for
/// the view to render.
public struct HelpDocument: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullets([String])
        case numbered([String])
        /// A picture: what it shows, in words, and the path as written.
        case image(alt: String, source: String)
        case table(header: [String], rows: [[String]])
    }

    public var blocks: [Block]

    /// Where links to other pages in Docs point, since only some pages are
    /// bundled with the app.
    public static let docsBaseURL = "https://github.com/scotts-code/open-SIGINT-station/blob/main/Docs/"

    /// `resolvingTarget` turns a link's target, as written, into the one to
    /// open. Without it, links to other pages in Docs go to GitHub.
    public init(markdown: String, resolvingTarget: (String) -> String = HelpDocument.onGitHub) {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var listIsNumbered = false
        var tableLines: [String] = []

        func flush() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph = []
            }
            if !bullets.isEmpty {
                blocks.append(listIsNumbered ? .numbered(bullets) : .bullets(bullets))
                bullets = []
            }
            if !tableLines.isEmpty {
                let rows = tableLines.map(Self.cells).filter { !Self.isSeparator($0) }
                if let header = rows.first { blocks.append(.table(header: header, rows: Array(rows.dropFirst()))) }
                tableLines = []
            }
        }

        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->") { continue }
            if let picture = Self.picture(trimmed) {
                flush()
                blocks.append(picture)
                continue
            }
            let line = Self.resolvingLinks(trimmed, with: resolvingTarget)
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
                if !paragraph.isEmpty || !tableLines.isEmpty || listIsNumbered { flush() }
                listIsNumbered = false
                bullets.append(String(line.dropFirst(2)))
            } else if let item = Self.numberedItem(line) {
                if !paragraph.isEmpty || !tableLines.isEmpty || !listIsNumbered { flush() }
                listIsNumbered = true
                bullets.append(item)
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

    /// The text of a `1. text` line, or nil.
    static func numberedItem(_ line: String) -> String? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard (1 ... 3).contains(digits.count), line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return String(line.dropFirst(digits.count + 2))
    }

    /// The picture on a line that holds only `![words](path)`, or nil.
    static func picture(_ line: String) -> Block? {
        guard line.hasPrefix("!["), line.hasSuffix(")"), let middle = line.range(of: "](") else { return nil }
        let alt = line[line.index(line.startIndex, offsetBy: 2) ..< middle.lowerBound]
        return .image(alt: String(alt), source: String(line[middle.upperBound...].dropLast()))
    }

    /// A link target in Docs, pointed at the page on GitHub.
    public static func onGitHub(_ target: String) -> String {
        guard !target.contains(":"), !target.hasPrefix("#"), target.hasSuffix(".md") || target.contains(".md#") else { return target }
        return docsBaseURL + target
    }

    /// Changes the target of each `](target)` link in a line.
    static func resolvingLinks(_ line: String, with resolve: (String) -> String) -> String {
        var out = ""
        var rest = Substring(line)
        while let open = rest.range(of: "](") {
            out += rest[..<open.upperBound]
            rest = rest[open.upperBound...]
            guard let close = rest.firstIndex(of: ")") else { break }
            out += resolve(String(rest[..<close]))
            rest = rest[close...]
        }
        return out + rest
    }
}
