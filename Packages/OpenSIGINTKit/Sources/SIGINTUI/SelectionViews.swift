// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI

extension WaterfallSelection {
    /// The colour of a box and of the marks in its windows. The number is
    /// what tells boxes apart; the colours come round again after four.
    var color: Color { Self.color(id) }

    static func color(_ id: Int) -> Color {
        let colors: [Color] = [.yellow, .cyan, .pink, .mint]
        return colors[(max(id, 1) - 1) % colors.count]
    }
}

/// A box's name on the waterfall, with how much time it covers. Clicking it makes the box the active one.
struct SelectionTag: View {
    let controller: StationController
    let selection: WaterfallSelection

    static let font = Font.caption.weight(.semibold).monospacedDigit()

    static func title(_ selection: WaterfallSelection, controller: StationController) -> String {
        selection.name + " · " + selection.region.durationText + (controller.hasNoRawSignal(selection) ? " · no raw signal" : "")
    }

    var body: some View {
        Button { controller.activateSelection(id: selection.id) } label: {
            Text(Self.title(selection, controller: controller))
                .font(Self.font)
                .foregroundStyle(Color.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(selection.color))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Shows this box's tool bar, and makes the menu commands use it. Its raw signal takes \(StationController.megabytes(selection.heldBytes)).")
        .contextMenu {
            Button("Hide \(selection.name)") { controller.hideSelection(id: selection.id) }
            Button(controller.discardTitle(of: selection), role: .destructive) { controller.removeSelection(id: selection.id) }
        }
    }
}

/// Opens a box's Radar Analysis window, or brings it forward.
struct RadarAnalysisButton: View {
    let controller: StationController
    /// The box's number.
    let id: Int
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Radar Analysis") {
            openWindow(id: RadarWindow.windowID, value: controller.showRadar(forSelection: id))
        }
        .disabled(!controller.canShowRadar(forSelection: id))
        .help("Finds the radars in \(WaterfallSelection.name(id)) and shows them in its Radar Analysis window.")
    }
}

/// In a window's header: which box the window belongs to. Clicking it shows
/// the box on the waterfall.
struct SelectionBadge: View {
    let controller: StationController
    let id: Int

    var body: some View {
        let exists = controller.selection(id: id) != nil
        Button { controller.activateSelection(id: id) } label: {
            Text(WaterfallSelection.name(id))
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(WaterfallSelection.color(id)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(exists ? 1 : 0.5)
        .disabled(!exists)
        .help(exists ? "Shows this box on the waterfall." : "This box has been discarded.")
    }
}

/// A menu command that works on a box: a plain item with one box, and a
/// submenu listing them with several. The shortcut uses the active box.
struct SelectionCommand: View {
    let controller: StationController
    let title: String
    var shortcut: KeyboardShortcut?
    let action: (Int) -> Void

    var body: some View {
        if controller.selections.count > 1 {
            Menu(title) {
                ForEach(controller.selections) { item in
                    Button(controller.menuTitle(of: item)) { action(item.id) }
                        .keyboardShortcut(item.id == controller.activeSelectionID ? shortcut : nil)
                }
            }
        } else {
            Button(title) {
                if let id = controller.activeSelectionID ?? controller.selections.first?.id { action(id) }
            }
            .keyboardShortcut(shortcut)
            .disabled(controller.selections.isEmpty)
        }
    }
}

/// The boxes as menu items with a tick beside the active one.
struct SelectionPicker: View {
    let controller: StationController

    var body: some View {
        ForEach(controller.selections) { item in
            Toggle(controller.menuTitle(of: item), isOn: Binding(get: { controller.activeSelectionID == item.id },
                                               set: { _ in controller.activateSelection(id: item.id) }))
        }
    }
}

/// Analysis > Selections, also in the sidebar: every box of the session,
/// hidden ones too, to show again or discard.
struct SelectionsMenu: View {
    let controller: StationController

    var body: some View {
        Menu("Selections") {
            SelectionPicker(controller: controller)
            Divider()
            // How much memory they take, so it is not easy to miss.
            Text(controller.heldSignalSummary)
            if let kept = controller.discardedSignalSummary { Text(kept) }
            ForEach(controller.selections) { item in
                Button(controller.discardTitle(of: item)) { controller.removeSelection(id: item.id) }
            }
            Button("Discard All Selections") { controller.removeAllSelections() }
        }
        .disabled(controller.selections.isEmpty)
    }
}
#endif
