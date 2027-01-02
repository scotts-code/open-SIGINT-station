// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// A list with its newest item at the top that stands still while the user
/// reads further down: it keeps what it showed when they left the top, until
/// they come back.
struct HeldList<Item: Identifiable> {
    private(set) var held: [Item]?

    /// The user left the top of the list, or came back to it.
    /// - Parameter shown: what the list shows now, newest first.
    mutating func moved(toTop isAtTop: Bool, shown: [Item]) {
        if isAtTop { held = nil } else if held == nil { held = shown }
    }

    /// Another search, or a jump to one item: new items to show, still held.
    mutating func renew(_ newest: [Item]) { if held != nil { held = newest } }

    mutating func release() { held = nil }

    /// What to show while the list would be `newest`.
    func shown(_ newest: [Item]) -> [Item] { held ?? newest }

    /// How many items wait above the ones it shows.
    func waiting(_ newest: [Item]) -> Int {
        guard let first = held?.first else { return 0 }
        return newest.firstIndex { $0.id == first.id } ?? newest.count
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Goes back to the top of a list that stands still, and says how much came
/// in meanwhile.
struct ShowNewestButton: View {
    let waiting: Int
    let action: () -> Void

    var body: some View {
        Button("Show \(waiting) New", systemImage: "arrow.up", action: action)
            .help("New messages came in at the top. The list stands still while you read further down.")
    }
}
#endif

#if os(macOS)
import AppKit

/// Behind a `Table`: says when it leaves the top or comes back. SwiftUI's own
/// `onScrollGeometryChange` needs macOS 15, and the app runs on macOS 14.
struct TableTopReader: NSViewRepresentable {
    let moved: (_ isAtTop: Bool) -> Void

    final class Reader: NSView {
        var moved: (Bool) -> Void = { _ in }
        private var wasAtTop = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: nil)
        }

        /// Any view's bounds: only the table in front of this view counts.
        @objc private func boundsChanged(_ note: Notification) {
            guard let clip = note.object as? NSClipView, clip.window === window, clip.documentView is NSTableView else { return }
            let mine = convert(bounds, to: nil), its = clip.convert(clip.bounds, to: nil)
            guard mine.contains(CGPoint(x: its.midX, y: its.midY)) else { return }
            let isAtTop = clip.bounds.minY + clip.contentInsets.top < 4
            guard isAtTop != wasAtTop else { return }
            wasAtTop = isAtTop
            // The table may be in the middle of its layout.
            DispatchQueue.main.async { [weak self] in self?.moved(isAtTop) }
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.moved = moved }
}
#endif
