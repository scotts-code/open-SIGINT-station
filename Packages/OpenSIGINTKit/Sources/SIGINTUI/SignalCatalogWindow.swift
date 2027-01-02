// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Help > Signal Catalog: what each kind of signal looks like and why. The
/// list is on the left and the page on the right.
struct SignalCatalogWindow: View {
    static let windowID = "signal-catalog"
    @Bindable var catalog: SignalCatalog

    var body: some View {
        NavigationSplitView {
            SignalCatalogList(catalog: catalog)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            if let page = catalog.selected {
                SignalCatalogPageView(catalog: catalog, page: page)
            } else {
                MissingCatalogView()
            }
        }
        .navigationTitle(catalog.selected?.title ?? "Signal Catalog")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { catalog.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!catalog.canGoBack)
                    .help("Go back to the page before")
            }
            #if os(macOS)
            ToolbarItem { OwnPagesMenu(catalog: catalog) }
            #endif
        }
        .onAppear { catalog.reload() }
        #if os(macOS)
        // Back from a text editor: show what changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in catalog.reload() }
        #endif
        .alert("Signal Catalog", isPresented: showsProblem) {
            Button("OK") { catalog.problem = nil }
        } message: {
            Text(catalog.problem ?? "")
        }
    }

    private var showsProblem: Binding<Bool> {
        Binding(get: { catalog.problem != nil }, set: { shown in if !shown { catalog.problem = nil } })
    }
}

private struct SignalCatalogList: View {
    @Bindable var catalog: SignalCatalog

    var body: some View {
        let builtIn = catalog.found(in: catalog.builtIn)
        let mine = catalog.found(in: catalog.mine)
        List(selection: $catalog.selectedID) {
            if let guide = catalog.guide, catalog.search.isEmpty {
                Label("Start from What You See", systemImage: "binoculars").tag(guide.id)
            }
            if !builtIn.isEmpty {
                Section("Signals") { rows(builtIn) }
            }
            if !mine.isEmpty {
                Section("My Entries") { rows(mine) }
            }
        }
        #if os(macOS)
        // The Delete key, while the list has the keyboard.
        .onDeleteCommand(perform: trashSelected)
        #endif
        .overlay {
            if builtIn.isEmpty && mine.isEmpty && !catalog.search.isEmpty {
                Text("No entry has these words.").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $catalog.search, placement: .sidebar, prompt: "Search")
    }

    private func rows(_ pages: [SignalCatalogPage]) -> some View {
        ForEach(pages) { page in
            VStack(alignment: .leading, spacing: 1) {
                Text(page.title)
                if let modulation = page.modulation {
                    Text(modulation).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .help(page.modulation ?? page.title)
            .contextMenu { if page.isMine { OwnPageButtons(catalog: catalog, page: page) } }
            .tag(page.id)
        }
    }

    private var trashSelected: (() -> Void)? {
        guard let page = catalog.selected, page.isMine else { return nil }
        return { catalog.moveToTrash(page) }
    }
}

private struct SignalCatalogPageView: View {
    let catalog: SignalCatalog
    let page: SignalCatalogPage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if page.isMine {
                    Label("Your own entry, kept on this computer", systemImage: "person")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if page.id == catalog.template?.id {
                    Label("The blank page. My Entries > New Entry makes a copy of it for you to fill in.", systemImage: "doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(page.document.blocks.enumerated()), id: \.offset) { _, block in
                    HelpBlockView(block: block, picture: picture)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        // A new page starts at its top.
        .id(page.id)
        .environment(\.openURL, OpenURLAction { url in
            catalog.follow(url, from: page) ? .handled : .systemAction
        })
    }

    private func picture(_ source: String) -> Image? {
        #if os(macOS)
        if page.isMine {
            guard let file = page.pictureFile(source), let image = NSImage(contentsOf: file) else { return nil }
            return Image(nsImage: image)
        }
        return NSImage(named: SignalCatalogPage.assetName(source)).map { Image(nsImage: $0) }
        #else
        return page.isMine ? nil : Image(SignalCatalogPage.assetName(source))
        #endif
    }
}

private struct MissingCatalogView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("The catalog pages are not in this build.")
            Link("Read them on GitHub", destination: URL(string: HelpDocument.docsBaseURL + "signals/README.md")!)
        }
    }
}

/// What can be done with one of the user's own pages.
private struct OwnPageButtons: View {
    let catalog: SignalCatalog
    let page: SignalCatalogPage

    var body: some View {
        #if os(macOS)
        Button("Edit This Entry") { NSWorkspace.shared.open(page.file) }
        #endif
        Button("Move This Entry to Trash") { catalog.moveToTrash(page) }
    }
}

#if os(macOS)
/// Makes and finds the user's own pages, which are edited in a text editor.
private struct OwnPagesMenu: View {
    let catalog: SignalCatalog

    var body: some View {
        Menu {
            Button("New Entry") {
                if let file = catalog.addPage() { NSWorkspace.shared.open(file) }
            }
            if let page = catalog.selected, page.isMine {
                Divider()
                OwnPageButtons(catalog: catalog, page: page)
                Divider()
            }
            Button("Show My Entries in Finder") {
                if let folder = catalog.ownFolder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            .disabled(catalog.mine.isEmpty)
        } label: {
            Label("My Entries", systemImage: "square.and.pencil")
        }
        .help("Write catalog entries of your own. They stay on this computer, in the Signal Catalog folder of your save folder.")
    }
}
#endif

/// Opens the catalog at the page for a signal. Shown only when there is one.
struct AboutSignalButton: View {
    let catalog: SignalCatalog
    /// A signal type, decoder or library id.
    let type: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let page = catalog.page(forType: type) {
            Button("About This Signal") {
                catalog.show(page)
                openWindow(id: SignalCatalogWindow.windowID)
            }
            .help("Opens the Signal Catalog at \(page.title)")
        }
    }
}
#endif
