// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Drawing only: what it shows and does is in DecodePanel.swift.
#if canImport(SwiftUI) && canImport(Observation)
import SIGINTCore
import SIGINTOperations
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: Panel

/// The Decode panel under the waterfall: one tab for each running decoder,
/// Add Decoder, and the text of the tab that is open. While no decoder runs
/// it is one line high.
struct DecodePanel: View {
    let controller: StationController

    var body: some View {
        let decoders = controller.decoders
        let state = decoders.panel
        let tab = decoders.panelTab
        let isOpen = tab != nil && !state.folded
        VStack(spacing: 0) {
            if isOpen {
                StripResizeHandle(height: state.height, standard: DecodePanelState.defaultHeight,
                                  help: "Drag to make the Decode panel taller or shorter; double-click for the default height.") { state.setHeight($0) }
            } else {
                Divider()
            }
            DecodePanelHeader(controller: controller, open: tab?.id)
            if isOpen, let tab {
                DecodePanelBody(controller: controller, tab: tab)
                    .frame(height: CGFloat(state.height))
                    .background(Color.black)
                    .environment(\.colorScheme, .dark)
            }
        }
    }
}

/// Fold, the tabs, and Add Decoder.
private struct DecodePanelHeader: View {
    let controller: StationController
    /// The tab that is shown.
    let open: String?

    var body: some View {
        let state = controller.decoders.panel
        let tabs: [DecodePanelTab] = controller.decoders.panelTabs
        HStack(spacing: 8) {
            if !tabs.isEmpty {
                Button { state.folded.toggle() } label: {
                    Image(systemName: state.folded ? "chevron.right" : "chevron.down").font(.caption.bold())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(state.folded ? "Show decoded text" : "Fold decoded text")
                .help(state.folded ? "Show what the decoders read." : "Fold the Decode panel to this line. Decoding goes on.")
            }
            Text("Decode").font(.headline).lineLimit(1).fixedSize()
            if tabs.isEmpty {
                Text("No decoder is running.").foregroundStyle(.secondary).lineLimit(1)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs) { tab in
                            DecodeTabButton(tab: tab, isOpen: tab.id == open && !state.folded) { state.reveal(tab.id) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            AddDecoderMenu(controller: controller)
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }
}

/// One decoder's tab: its name, and a dot that is filled while it reads.
private struct DecodeTabButton: View {
    let tab: DecodePanelTab
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tab.hasProblem ? "exclamationmark.triangle.fill" : tab.isReading ? "circle.fill" : "circle")
                    .font(.system(size: 8))
                Text(tab.name).font(.callout.weight(isOpen ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundStyle(isOpen ? Color.black : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(isOpen ? DecoderMark.tint : Color.gray.opacity(0.22)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.name + (tab.hasProblem ? ", not reading" : tab.isReading ? ", reading" : ", waiting"))
        .help(tab.name + ": " + tab.status)
    }
}

/// The decoders that are off: first those that can read something where the
/// receiver is now.
private struct AddDecoderMenu: View {
    let controller: StationController

    var body: some View {
        Menu("Add Decoder") { AddDecoderItems(controller: controller) }
            .fixedSize()
            .help("Starts a live decoder. The list shows which ones can read something at the receiver's frequency now.")
    }
}

private struct AddDecoderItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let decoders = controller.decoders
        let offers: [PanelOffer] = decoders.offers
        let ready = offers.filter { $0.place != nil }, rest = offers.filter { $0.place == nil }
        if !ready.isEmpty {
            Section("Can run now") { items(ready) }
        }
        if !rest.isEmpty {
            Section(controller.sourceName == nil ? "Start with the receiver" : "Nothing to read here now") { items(rest) }
        }
        #if os(macOS)
        if !decoders.hdRadio.isOn {
            Button(decoders.hdRadio.decoder == nil ? "HD Radio (Needs an Add-In)…" : "HD Radio…") {
                decoders.setLive("hdradio", true)
                decoders.tab = "hdradio"
                openWindow(id: DecoderWindow.windowID)
            }
        }
        #endif
        Divider()
        Button("Decoders Window…") { openWindow(id: DecoderWindow.windowID) }
    }

    private func items(_ offers: [PanelOffer]) -> some View {
        ForEach(offers) { offer in
            Button(offer.title) { controller.decoders.setLive(offer.id, true) }
        }
    }
}

/// What one decoder is doing, and what it has read: newest at the top.
private struct DecodePanelBody: View {
    let controller: StationController
    let tab: DecodePanelTab

    var body: some View {
        let lines: [DecodePanelLine] = controller.decoders.panelLines(tab)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(tab.name).bold().foregroundStyle(DecoderMark.tint).lineLimit(1).fixedSize()
                Text(tab.status)
                    .foregroundStyle(tab.hasProblem ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(tab.status)
                Spacer(minLength: 0)
                buttons(lines)
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            if lines.isEmpty {
                Text(tab.emptyText)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                // Aircraft and balloons are in the order they were first heard, each on one line that changes.
                let isLog = tab.id != "adsb" && tab.id != "radiosonde"
                DecodePanelText(lines: isLog ? DecodePanelLine.newestFirst(lines) : lines, holds: isLog)
                    .id(tab.id)
            }
        }
    }

    @ViewBuilder
    private func buttons(_ lines: [DecodePanelLine]) -> some View {
        if let hertz = tab.listenHz {
            Button("Listen Here") { controller.listenAsExpected(at: hertz) }
                .disabled(controller.listenRefusal(at: hertz) != nil)
                .help(controller.listenRefusal(at: hertz) ?? "Moves Listen to \(FrequencyLabel.mhz(hertz)), where this decoder reads.")
        }
        AboutSignalButton(catalog: controller.signalCatalog, type: tab.id)
        Button("Copy Text") { CopyText.copy(DecodePanelLine.text(lines)) }
            .disabled(lines.isEmpty)
            .help("Copies the text below with its times, oldest first.")
        Button("Show in Window") { controller.decoders.openWindow(at: tab) }
            .help("Opens the Decoders window, with the whole log, search, aircraft and pictures.")
        Button("Stop") { controller.decoders.setLive(tab.id, false) }
            .disabled(!tab.canStop)
            .help(tab.canStop ? "Stops \(tab.name) and closes this tab. Its text stays in the Decoders window."
                : "\(tab.name) is the Listen mode. Choose another mode to stop it.")
    }
}

/// The lines, newest at the top. Further down, they stand still.
private struct DecodePanelText: View {
    let lines: [DecodePanelLine]
    let holds: Bool
    @State private var list = HeldList<DecodePanelLine>()

    private static let space = "decode-panel-text", top = "top"

    var body: some View {
        let waiting = list.waiting(lines)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Color.clear.frame(height: 0).id(Self.top)
                    ForEach(list.shown(lines)) { DecodeLineView(line: $0) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in
                    let isAtTop = geometry.frame(in: .named(Self.space)).minY > -4
                    Color.clear.onChange(of: isAtTop) { if holds { list.moved(toTop: isAtTop, shown: lines) } }
                })
            }
            .coordinateSpace(name: Self.space)
            .overlay(alignment: .top) {
                if waiting > 0 {
                    ShowNewestButton(waiting: waiting) {
                        list.release()
                        proxy.scrollTo(Self.top, anchor: .top)
                    }
                    .controlSize(.small)
                    .padding(4)
                }
            }
        }
    }
}

/// A message with its time, or running text under its heading.
private struct DecodeLineView: View {
    let line: DecodePanelLine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let heading = line.heading {
                Text(heading).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let time = line.time {
                    Text(line.prefix).foregroundStyle(.secondary).fixedSize().help(DecodeClock.shared.full(time))
                }
                DecodedText(line).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .font(.system(size: 12, design: .monospaced))
        }
    }
}

enum CopyText {
    @MainActor
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: A box

/// Decode, in a box's tool bar: runs one decoder on the box. The result
/// shows under the buttons.
struct DecodeBoxMenu: View {
    let controller: StationController

    var body: some View {
        Menu("Decode") { DecodeBoxItems(controller: controller) }
            .fixedSize()
            .help("Runs a decoder on this box, from its raw signal. What it finds is shown here, beside the box.")
    }
}

/// The decoders for the active box.
struct DecodeBoxItems: View {
    let controller: StationController

    var body: some View {
        let decoders = controller.decoders
        ForEach(decoders.selectionDecoderGroups) { group in
            Section(group.name) {
                ForEach(group.decoders) { item in
                    Button(item.name) { Task { await decoders.decodeSelection(decoderID: item.id) } }
                }
            }
        }
        .disabled(controller.activeSelection == nil)
    }
}

/// What a decoder found in the box.
struct BoxResultView: View {
    let controller: StationController
    let selection: Int
    let result: BoxDecode
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                if result.isRunning { ProgressView().controlSize(.small) }
                Text(result.summary)
                    .font(.caption)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(result.summary)
                Spacer(minLength: 0)
            }
            if !result.isRunning {
                if !result.lines.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(DecodePanelLine.newestFirst(result.lines)) { DecodeLineView(line: $0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: CGFloat(result.textHeight(width: Double(width))))
                }
                HStack(spacing: 8) {
                    Button("Copy Text") { CopyText.copy(DecodePanelLine.text(result.lines)) }
                        .disabled(result.lines.isEmpty)
                    Button(result.hasPictures ? "Show Picture" : "Show in Window") { controller.decoders.openWindow(showing: result) }
                        .help("Opens the Decoders window, which keeps the results of every box.")
                    AboutSignalButton(catalog: controller.signalCatalog, type: PanelDecoder.key(ofDecoder: result.decoderID))
                    Spacer(minLength: 0)
                    Button("Close Result") { controller.decoders.boxResults[selection] = nil }
                        .help("Closes this result. What was read stays in the Decoders window.")
                }
                .controlSize(.small)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(DecoderMark.tint.opacity(0.7), lineWidth: 1))
    }
}

// MARK: Resize handle

/// The bar across the top edge of a strip under the waterfall, with a grip
/// in the middle so it reads as something to drag. A double-click puts the
/// height back to the default.
struct StripResizeHandle: View {
    let height: Double
    let standard: Double
    let help: String
    let setHeight: (Double) -> Void
    @State private var heightAtDragStart: Double?
    @State private var isHovered = false

    var body: some View {
        let isLit = isHovered || heightAtDragStart != nil
        ZStack {
            Rectangle().fill(Color(white: isLit ? 0.28 : 0.18))
            Capsule().fill(Color.white.opacity(isLit ? 0.85 : 0.45)).frame(width: 44, height: 4)
        }
        .frame(height: 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { setHeight(standard) }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let base = heightAtDragStart ?? height
                    heightAtDragStart = base
                    setHeight(base - Double(value.translation.height))
                }
                .onEnded { _ in heightAtDragStart = nil }
        )
        .onHover { inside in
            isHovered = inside
            #if os(macOS)
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            #endif
        }
        .help(help)
    }
}
#endif
