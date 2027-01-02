// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTUI
import XCTest

@MainActor
final class SignalCatalogTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let pages = root.appendingPathComponent("Docs/signals")
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")

    private func catalog() -> SignalCatalog {
        let folders = [scratch.appendingPathComponent("chosen"), scratch.appendingPathComponent("library")]
        let catalog = SignalCatalog(bundled: Self.pages, ownFolders: { folders })
        catalog.reload()
        return catalog
    }

    private func write(_ text: String, _ path: String) throws -> URL {
        let file = scratch.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    /// Every page in the repository: its parts, its picture in the asset
    /// catalog, whole table rows, and links that lead somewhere.
    func testBuiltInPagesAreWhole() async throws {
        let catalog = catalog()
        XCTAssertEqual(catalog.selectedID, "README")
        XCTAssertGreaterThanOrEqual(catalog.builtIn.count, 7)
        XCTAssertFalse(catalog.builtIn.contains { $0.id == "TEMPLATE" }, "the blank page is not a signal")
        let parts = ["At a glance", "How to spot it", "Why it looks that way", "Easily confused with", "What it is used for",
                     "Try it in the app", "Reference note"]
        for page in catalog.builtIn + [try XCTUnwrap(catalog.guide)] {
            var headings: [String] = [], pictures = 0, lists = 0
            for block in page.document.blocks {
                switch block {
                case .heading(_, let text): headings.append(text)
                case .numbered: lists += 1
                case .image(let alt, let source):
                    pictures += 1
                    XCTAssertFalse(alt.isEmpty)
                    let file = Self.pages.appendingPathComponent(source).standardizedFileURL
                    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), source)
                    XCTAssertTrue(source.contains("/\(SignalCatalogPage.assetName(source)).imageset/"), source)
                case .table(let header, let rows):
                    for row in rows { XCTAssertEqual(row.count, header.count, "\(page.id): \(row)") }
                default: break
                }
            }
            let text = page.document.blocks.map { "\($0)" }.joined()
            for piece in text.components(separatedBy: "](signal-catalog:").dropFirst() {
                let name = String(piece.prefix { $0 != ")" })
                XCTAssertNotNil(catalog.page(id: name), "\(page.id) links to \(name)")
            }
            // Links to other guides open on GitHub: the file must be in the repository.
            for piece in text.components(separatedBy: "](" + HelpDocument.docsBaseURL).dropFirst() {
                let path = String(piece.prefix { $0 != ")" && $0 != "#" })
                let file = Self.pages.deletingLastPathComponent().appendingPathComponent(path)
                XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(page.id) links to \(path)")
            }
            XCTAssertGreaterThan(lists, 0, page.id)
            guard page.id != "README" else { continue }
            // Noise has no use, so its page says how to find the source instead.
            let wanted = page.id == "led-light-noise" ? parts.filter { $0 != "What it is used for" } : parts
            XCTAssertEqual(headings.filter(parts.contains), wanted, page.id)
            XCTAssertEqual(pictures, 1, page.id)
            XCTAssertNotNil(page.modulation, page.id)
        }
    }

    func testTypesFindTheirPage() async {
        let catalog = catalog()
        for (type, page) in ["ft8": "ft8", "aprs": "aprs", "ax25-packet": "ax25-packet", "radiosonde-rs41": "weather-balloon",
                             "radiosonde-dfm": "weather-balloon", "rothr": "rothr-oth", "rothr-oth": "rothr-oth", "wwv-wwvh": "wwv", "chirp-sounder": "chirp-sounder",
                             "selcal": "selcal", "stanag-4481": "stanag-4481",
                             "adsb": "adsb", "adsb-mode-s": "adsb", "mesh": "lora-meshtastic", "meshtastic": "lora-meshtastic",
                             "hdradio": "hd-radio"] {
            XCTAssertEqual(catalog.page(forType: type)?.id, page)
        }
        XCTAssertNil(catalog.page(forType: "ft"))
        let all = catalog.builtIn.flatMap(\.types)
        XCTAssertEqual(all.count, Set(all).count, "two pages claim one type")
    }

    func testLinksSearchAndBack() async throws {
        let catalog = catalog()
        let guide = try XCTUnwrap(catalog.guide)
        XCTAssertTrue(catalog.follow(try XCTUnwrap(URL(string: "signal-catalog:aprs")), from: guide))
        XCTAssertEqual(catalog.selectedID, "aprs")
        XCTAssertFalse(catalog.follow(try XCTUnwrap(URL(string: "https://example.com")), from: guide))
        XCTAssertEqual(SignalCatalogPage.target("../interference.md"), HelpDocument.docsBaseURL + "interference.md")
        XCTAssertEqual(SignalCatalogPage.target("../../CONTRIBUTING.md"),
                       HelpDocument.docsBaseURL.replacingOccurrences(of: "Docs/", with: "CONTRIBUTING.md"))
        catalog.goBack()
        XCTAssertEqual(catalog.selectedID, "README")
        XCTAssertFalse(catalog.canGoBack)

        catalog.search = "costas"
        XCTAssertTrue(catalog.found(in: catalog.builtIn).isEmpty)
        catalog.search = "WARBLING  tones"
        XCTAssertEqual(catalog.found(in: catalog.builtIn).map(\.id), ["ft8"])
        XCTAssertEqual(catalog.page(id: "aprs")?.modulation,
                       "Audio frequency shift keying (AFSK), 2 tones, the same as packet radio")
        XCTAssertEqual(catalog.page(id: "led-light-noise")?.modulation, "None")
    }

    /// The user's pages come from both folders, never replace a built-in
    /// page, and read no picture from outside their folder.
    func testOwnPages() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let first = try write("<!-- types: mine/1234, ft8 -->\n# My beacon\n\nSee [other](other.md).", "chosen/beacon.md")
        _ = try write("# Older beacon", "library/beacon.md")
        _ = try write("# Other", "library/other.md")
        _ = try write("not a page", "chosen/notes.txt")
        let catalog = catalog()
        XCTAssertEqual(catalog.mine.map(\.title), ["My beacon", "Older beacon", "Other"])
        XCTAssertEqual(Set(catalog.mine.map(\.id)).count, 3)
        XCTAssertEqual(catalog.page(forType: "ft8")?.id, "ft8")
        let page = try XCTUnwrap(catalog.page(forType: "mine/1234"))
        XCTAssertEqual(page.file.lastPathComponent, first.lastPathComponent)
        XCTAssertTrue(catalog.follow(try XCTUnwrap(URL(string: SignalCatalogPage.target("other.md"))), from: page))
        XCTAssertEqual(catalog.selected?.title, "Other")

        XCTAssertEqual(page.pictureFile("shot.png")?.lastPathComponent, "shot.png")
        for outside in ["../library/a.png", "/etc/hosts", "https://example.com/a.png", "%2e%2e/a.png"] {
            XCTAssertNil(page.pictureFile(outside), outside)
        }
    }

    func testNewPageNeverReplacesAFile() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let mine = try write("# Mine", "chosen/New Signal.md")
        let catalog = catalog()
        let made = try XCTUnwrap(catalog.addPage())
        XCTAssertEqual(made.lastPathComponent, "New Signal 2.md")
        XCTAssertEqual(try String(contentsOf: mine, encoding: .utf8), "# Mine")
        XCTAssertEqual(catalog.selected?.title, "Name of the signal")
        XCTAssertEqual(catalog.selected?.isMine, true)
        XCTAssertNil(catalog.problem)
    }

    func testTheTemplateOpensAndADeadLinkSaysSo() async throws {
        let catalog = catalog()
        let guide = try XCTUnwrap(catalog.guide)
        XCTAssertTrue(catalog.follow(try XCTUnwrap(URL(string: SignalCatalogPage.target("TEMPLATE.md"))), from: guide))
        XCTAssertEqual(catalog.selected?.title, "Name of the signal")
        XCTAssertFalse(catalog.builtIn.contains { $0.id == "TEMPLATE" })
        XCTAssertNil(catalog.problem)
        catalog.goBack()
        XCTAssertEqual(catalog.selectedID, "README")
        XCTAssertTrue(catalog.follow(try XCTUnwrap(URL(string: SignalCatalogPage.target("missing.md"))), from: guide))
        XCTAssertEqual(catalog.selectedID, "README")
        XCTAssertNotNil(catalog.problem)
    }

    /// Only the user's own pages go to the Trash, and only the page itself.
    func testMovingAPageToTheTrash() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        for name in ["a", "b", "c"] { _ = try write("# \(name)", "chosen/\(name).md") }
        let picture = try write("x", "chosen/b.png")
        let trash = scratch.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        var fails = false
        let folder = scratch.appendingPathComponent("chosen")
        let catalog = SignalCatalog(bundled: Self.pages, ownFolders: { [folder] }, moveToTrash: { file in
            if fails { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent(file.lastPathComponent))
        })
        catalog.reload()
        catalog.show(try XCTUnwrap(catalog.mine.first { $0.title == "b" }))
        catalog.moveToTrash(try XCTUnwrap(catalog.selected))
        XCTAssertEqual(catalog.mine.map(\.title), ["a", "c"])
        XCTAssertEqual(catalog.selected?.title, "c")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("b.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: picture.path))
        catalog.goBack()
        XCTAssertEqual(catalog.selectedID, "README")
        XCTAssertFalse(catalog.canGoBack)

        catalog.moveToTrash(try XCTUnwrap(catalog.guide))
        XCTAssertNotNil(catalog.guide)
        fails = true
        catalog.moveToTrash(try XCTUnwrap(catalog.mine.first))
        XCTAssertEqual(catalog.mine.count, 2)
        XCTAssertNotNil(catalog.problem)
        fails = false
        catalog.show(catalog.mine[1])
        catalog.moveToTrash(catalog.mine[1])
        catalog.moveToTrash(catalog.mine[0])
        XCTAssertEqual(catalog.selectedID, "README")
    }
}
