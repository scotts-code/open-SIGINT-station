// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTMemories

/// One step of Edit > Undo on the memories. A class, so the window's undo
/// manager can tell the steps apart and drop one.
@MainActor
final class MemoryEdit {
    nonisolated static let limit = 50
    /// As in the Edit menu: "Undo Delete Memory".
    let name: String
    let before: MemoryBook
    let after: MemoryBook

    init(name: String, before: MemoryBook, after: MemoryBook) {
        self.name = name
        self.before = before
        self.after = after
    }
}

/// Connects the steps to the window's undo manager, which does not exist
/// on Linux, where the tests also run.
struct MemoryUndoHooks {
    /// Files a step to be undone, or redone when the flag is false.
    var register: @MainActor (MemoryEdit, Bool) -> Void
    /// The step can't be undone or redone any more.
    var forget: @MainActor (MemoryEdit) -> Void
}

extension MemoryBook {
    /// The same but for the bank that is listed.
    func isSame(as other: MemoryBook) -> Bool {
        var other = other
        other.choose(choice)
        return other == self
    }
}
#endif

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI

/// Puts changes to the memories in the window's Edit menu, so ⌘Z and ⇧⌘Z
/// work on them.
struct MemoryUndoRegistration: ViewModifier {
    let desk: MemoryDesk
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content
            .onAppear(perform: connect)
            .onChange(of: undoManager.map(ObjectIdentifier.init)) { connect() }
    }

    private func connect() {
        guard let undoManager else { return }
        desk.undoHooks = MemoryUndoHooks(
            register: { [weak undoManager, weak desk] edit, undoes in
                guard let undoManager, let desk else { return }
                Self.register(edit, undoes: undoes, with: undoManager, desk)
            },
            forget: { [weak undoManager] edit in undoManager?.removeAllActions(withTarget: edit) })
    }

    /// While undoing, the undo manager files what is registered under Redo.
    private static func register(_ edit: MemoryEdit, undoes: Bool, with undoManager: UndoManager, _ desk: MemoryDesk) {
        undoManager.registerUndo(withTarget: edit) { [weak desk] edit in
            guard let desk else { return }
            MainActor.assumeIsolated {
                if desk.apply(edit, undo: undoes) { desk.undoHooks?.register(edit, !undoes) }
            }
        }
        undoManager.setActionName(edit.name)
    }
}
#endif
