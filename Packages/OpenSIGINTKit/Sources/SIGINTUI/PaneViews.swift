// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The bar between a side pane and the spectrum, with a grip in the middle,
/// like the one over the strips under the waterfall. Dragging it changes the
/// pane's width, and a double-click puts the default width back.
struct PaneResizeHandle: View {
    enum Side { case left, right }

    /// The side of the window the pane is on.
    let side: Side
    let name: String
    let width: Double
    let standard: Double
    let setWidth: (Double) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var widthAtDragStart: Double?
    @State private var isHovered = false

    var body: some View {
        let isLit = isHovered || widthAtDragStart != nil
        ZStack {
            Rectangle().fill(Color(white: isLit ? 0.28 : 0.18))
            Capsule().fill(Color.white.opacity(isLit || contrast == .increased ? 0.85 : 0.45)).frame(width: 4, height: 44)
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { setWidth(standard) }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let base: Double = widthAtDragStart ?? width
                    widthAtDragStart = base
                    let moved = Double(value.translation.width)
                    setWidth(side == .left ? base + moved : base - moved)
                }
                .onEnded { _ in widthAtDragStart = nil }
        )
        .onHover { inside in
            isHovered = inside
            #if os(macOS)
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            #endif
        }
        .help("Drag to change the width of the \(name). Double-click for the usual width.")
        .accessibilityElement()
        .accessibilityLabel("Width of the \(name)")
        .accessibilityValue("\(Int(width)) points")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setWidth(width + 20)
            case .decrement: setWidth(width - 20)
            @unknown default: break
            }
        }
    }
}

/// Hides and shows the sidebar, at the left end of the toolbar.
struct SidebarButton: View {
    let layout: WindowLayout

    var body: some View {
        let title: String = layout.showsSidebar ? "Hide Sidebar" : "Show Sidebar"
        Button { layout.showsSidebar.toggle() } label: { Image(systemName: "sidebar.left") }
            .accessibilityLabel(title)
            .help(title + " (⌃⌘S). ⌘1, ⌘2 and ⌘3 show it at one of its tabs.")
    }
}

/// Hides and shows the details pane, at the right end of the toolbar.
struct DetailsButton: View {
    let layout: WindowLayout

    var body: some View {
        let title: String = layout.showsDetails ? "Hide Details" : "Show Details"
        Button { layout.showsDetails.toggle() } label: { Image(systemName: "sidebar.right") }
            .accessibilityLabel(title)
            .help(title + " (⌥⌘I). The pane at the right shows what is in the selected box.")
    }
}
#endif
