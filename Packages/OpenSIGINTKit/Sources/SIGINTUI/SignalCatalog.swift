// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation

/// One page of the signal catalog, read from a Markdown file.
public struct SignalCatalogPage: Identifiable, Equatable, Sendable {
    /// The file name without its ending. For the user's own pages, which may
    /// share one, the whole path after "mine:".
    public var id: String
    public var title: String
    /// The Modulation row of At a glance, up to its explanation.
    public var modulation: String?
    /// Ids of the signal types, decoders and library entries it explains,
    /// from a `<!-- types: a, b -->` line.
    public var types: [String]
    public var document: HelpDocument
    public var file: URL
    public var isMine: Bool

    /// The file name without its ending, as links use it.
    public var name: String
    /// Links between pages use this scheme, which only the window opens.
    static let linkScheme = "signal-catalog"

    init(markdown: String, file: URL, isMine: Bool) {
        name = file.deletingPathExtension().lastPathComponent
        id = isMine ? "mine:" + file.standardizedFileURL.path : name
        self.file = file
        self.isMine = isMine
        types = Self.types(in: markdown)
        let document = HelpDocument(markdown: markdown, resolvingTarget: Self.target)
        self.document = document
        var title: String?, modulation: String?
        for block in document.blocks {
            switch block {
            case .heading(1, let text) where title == nil:
                title = text
            case .table(_, let rows) where modulation == nil:
                modulation = rows.first { $0.count > 1 && $0[0] == "Modulation" }?[1]
            default:
                break
            }
        }
        self.title = title ?? name
        self.modulation = modulation.map { String(Self.plain($0).prefix { $0 != ":" }) }
    }

    /// Whether every word is somewhere on the page.
    func matches(_ search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let text = document.blocks.map(Self.text).joined(separator: "\n")
        return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The picture a page names, when it is a file beside the page. Nothing
    /// outside the page's own folder is read, and nothing is fetched.
    func pictureFile(_ source: String) -> URL? {
        guard !source.contains(":"), !source.hasPrefix("/") else { return nil }
        let folder = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let path = source.removingPercentEncoding ?? source
        let url = folder.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(folder.path + "/") else { return nil }
        return url
    }

    /// The name in the app's asset catalog of a picture a built-in page shows.
    static func assetName(_ source: String) -> String {
        ((source as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    static func types(in markdown: String) -> [String] {
        for line in markdown.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("<!-- types:"), line.hasSuffix("-->") else { continue }
            return line.dropFirst(11).dropLast(3).split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    /// A page beside this one opens in the window, any other page on GitHub.
    static func target(_ target: String) -> String {
        guard !target.contains(":"), !target.hasPrefix("#"), target.hasSuffix(".md") || target.contains(".md#") else { return target }
        if !target.contains("/"), let end = target.range(of: ".md") {
            return linkScheme + ":" + target[..<end.lowerBound]
        }
        guard let url = URL(string: target, relativeTo: URL(string: HelpDocument.docsBaseURL + "signals/")) else { return target }
        return url.absoluteString
    }

    /// The page name in a link made by `target`, or nil for any other link.
    static func pageName(in url: URL) -> String? {
        guard url.scheme == linkScheme else { return nil }
        let name = url.absoluteString.dropFirst(linkScheme.count + 1)
        return name.removingPercentEncoding ?? String(name)
    }

    /// Text without the marks of links, bold and code.
    static func plain(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "["), let middle = rest[open...].range(of: "]("),
              let close = rest[middle.upperBound...].firstIndex(of: ")") {
            out += rest[..<open]
            out += rest[rest.index(after: open) ..< middle.lowerBound]
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }

    private static func text(_ block: HelpDocument.Block) -> String {
        switch block {
        case .heading(_, let text), .paragraph(let text): return plain(text)
        case .bullets(let items), .numbered(let items): return items.map(plain).joined(separator: "\n")
        case .image(let alt, _): return alt
        case .table(let header, let rows):
            return ([header] + rows).map { $0.map(plain).joined(separator: " ") }.joined(separator: "\n")
        }
    }
}

/// The signal catalog: the pages in Docs/signals, bundled with the app, and
/// the user's own pages from a folder on this computer. The user's pages are
/// listed apart, and never stand in for a built-in page.
@MainActor
@Observable
public final class SignalCatalog {
    /// The observer's guide, which starts from what you see.
    public private(set) var guide: SignalCatalogPage?
    /// The blank page that new entries start from. Links open it; the list leaves it out.
    public private(set) var template: SignalCatalogPage?
    public private(set) var builtIn: [SignalCatalogPage] = []
    public private(set) var mine: [SignalCatalogPage] = []
    /// The page on show.
    public var selectedID: String? {
        didSet {
            guard selectedID != oldValue, !goingBack, let oldValue else { return }
            earlier.append(oldValue)
        }
    }
    public var search = ""
    /// Why something did not work, for the window to show.
    public internal(set) var problem: String?
    private var earlier: [String] = []
    @ObservationIgnored private var goingBack = false
    @ObservationIgnored private let bundled: URL?
    @ObservationIgnored private let ownFoldersNow: () -> [URL]
    @ObservationIgnored private let moveToTrash: (URL) throws -> Void

    static let guideName = "README", templateName = "TEMPLATE"
    /// Longer files are not catalog pages.
    private static let longestPage = 1_000_000

    /// - Parameters:
    ///   - bundled: the folder with the built-in pages.
    ///   - ownFolders: where the user's own pages are now; new ones go in the first.
    ///   - moveToTrash: puts a file where the user can get it back.
    init(bundled: URL?, ownFolders: @escaping () -> [URL], moveToTrash: @escaping (URL) throws -> Void = SignalCatalog.trash) {
        self.bundled = bundled
        self.moveToTrash = moveToTrash
        ownFoldersNow = ownFolders
        if let bundled {
            let pages = Self.pages(in: bundled, isMine: false)
            guide = pages.first { $0.id == Self.guideName }
            template = pages.first { $0.id == Self.templateName }
            builtIn = pages.filter { $0.id != Self.guideName && $0.id != Self.templateName }
        }
    }

    /// Reads the user's own pages again, so an edit made in another app shows.
    public func reload() {
        mine = Self.sorted(ownFoldersNow().flatMap { Self.pages(in: $0, isMine: true) })
        if selectedID.flatMap(page(id:)) == nil { selectedID = guide?.id ?? builtIn.first?.id }
    }

    /// Where new pages go.
    public var ownFolder: URL? { ownFoldersNow().first }

    public func page(id: String) -> SignalCatalogPage? {
        if id == guide?.id { return guide }
        if id == template?.id { return template }
        return builtIn.first { $0.id == id } ?? mine.first { $0.id == id }
    }

    public var selected: SignalCatalogPage? { selectedID.flatMap(page(id:)) }

    /// The page for a signal type, decoder or library entry. A built-in page
    /// comes first.
    public func page(forType type: String) -> SignalCatalogPage? {
        (builtIn + mine).first { $0.types.contains(type) }
    }

    /// Shows a page; the search is cleared so the list shows it too.
    public func show(_ page: SignalCatalogPage) {
        search = ""
        selectedID = page.id
    }

    /// Follows a link on `page` to another page, and says so when there is no
    /// such page. False for any other link.
    func follow(_ url: URL, from page: SignalCatalogPage) -> Bool {
        guard let name = SignalCatalogPage.pageName(in: url) else { return false }
        let own = page.isMine ? mine.first { $0.name == name } : nil
        if let found = own ?? self.page(id: name) {
            show(found)
        } else {
            problem = "This link leads to an entry named “\(name)”, and there is none."
        }
        return true
    }

    public var canGoBack: Bool { !earlier.isEmpty }

    public func goBack() {
        goingBack = true
        defer { goingBack = false }
        while let id = earlier.popLast() {
            if let found = page(id: id) { return show(found) }
        }
    }

    func found(in pages: [SignalCatalogPage]) -> [SignalCatalogPage] { pages.filter { $0.matches(search) } }

    /// Starts a page of the user's own from the blank template and shows it.
    /// An existing file is never replaced.
    @discardableResult
    public func addPage() -> URL? {
        problem = nil
        guard let bundled, let folder = ownFolder,
              let text = try? String(contentsOf: bundled.appendingPathComponent(Self.templateName + ".md"), encoding: .utf8) else {
            problem = "The blank page is not in this build."
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var number = 1
            var file = folder.appendingPathComponent("New Signal.md")
            while FileManager.default.fileExists(atPath: file.path) {
                number += 1
                file = folder.appendingPathComponent("New Signal \(number).md")
            }
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
            reload()
            if let page = mine.first(where: { $0.file.standardizedFileURL == file.standardizedFileURL }) { show(page) }
            return file
        } catch {
            problem = "The page could not be made: " + error.localizedDescription
            return nil
        }
    }

    /// Moves one of the user's own pages to the Trash, and shows the next of
    /// them, or the guide. Pictures beside the page stay. Built-in pages can't be removed.
    public func moveToTrash(_ page: SignalCatalogPage) {
        problem = nil
        guard page.isMine, let index = mine.firstIndex(where: { $0.id == page.id }) else { return }
        do {
            try moveToTrash(page.file)
        } catch {
            problem = "“\(page.title)” could not be moved to the Trash: " + error.localizedDescription
            return
        }
        // Not a step to go back to.
        goingBack = true
        defer { goingBack = false }
        mine.remove(at: index)
        if selectedID == page.id {
            selectedID = mine.isEmpty ? nil : mine[min(index, mine.count - 1)].id
        }
        earlier.removeAll { $0 == page.id }
        reload()
    }

    nonisolated static func trash(_ file: URL) throws {
        #if canImport(Darwin)
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    private static func pages(in folder: URL, isMine: Bool) -> [SignalCatalogPage] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        return sorted(files.compactMap { file -> SignalCatalogPage? in
            guard file.pathExtension.lowercased() == "md",
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= longestPage,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return SignalCatalogPage(markdown: text, file: file, isMine: isMine)
        })
    }

    private static func sorted(_ pages: [SignalCatalogPage]) -> [SignalCatalogPage] {
        pages.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
    }
}
#endif
