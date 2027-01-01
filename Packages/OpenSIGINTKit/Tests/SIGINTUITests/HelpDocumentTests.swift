// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTUI
import XCTest

final class HelpDocumentTests: XCTestCase {
    func testParsesHeadingsParagraphsBulletsAndTables() {
        let doc = HelpDocument(markdown: """
        # Title

        First line
        second line.

        - one
          continued
        - two

        | A | B |
        |---|---|
        | 1 | see [raw](raw-iq-import.md) |
        | 2 | [site](https://example.com) |
        """)
        XCTAssertEqual(doc.blocks, [
            .heading(level: 1, text: "Title"),
            .paragraph("First line second line."),
            .bullets(["one continued", "two"]),
            .table(header: ["A", "B"], rows: [
                ["1", "see [raw](\(HelpDocument.docsBaseURL)raw-iq-import.md)"],
                ["2", "[site](https://example.com)"],
            ]),
        ])
    }

    func testParsesNumberedListsPicturesAndComments() {
        let doc = HelpDocument(markdown: """
        <!-- types: a -->
        1. one
           continued
        2. two
        - dot
        ![What it shows](../a/b.png)
        2026 was a year.
        """)
        XCTAssertEqual(doc.blocks, [
            .numbered(["one continued", "two"]),
            .bullets(["dot"]),
            .image(alt: "What it shows", source: "../a/b.png"),
            .paragraph("2026 was a year."),
        ])
    }

    /// The bundled controls page parses into its tables, and every row has as
    /// many cells as its header, so nothing is dropped in the app window.
    func testControlsPageParses() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Docs/controls.md")
        let doc = HelpDocument(markdown: try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(doc.blocks.first, .heading(level: 1, text: "Mouse and keyboard controls"))
        var tables = 0
        for case .table(let header, let rows) in doc.blocks {
            tables += 1
            XCTAssertFalse(rows.isEmpty)
            for row in rows { XCTAssertEqual(row.count, header.count, "\(row)") }
        }
        XCTAssertGreaterThanOrEqual(tables, 2)
        let text = doc.blocks.map { "\($0)" }.joined()
        XCTAssertFalse(text.contains("](raw-iq-import.md)"))
        XCTAssertTrue(text.contains("⌥⌘L"))
    }
}
