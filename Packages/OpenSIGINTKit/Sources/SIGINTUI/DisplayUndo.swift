// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTMeasure

/// What Edit > Undo can change back on the display, apart from boxes and
/// detected events: a step notes only the ones it touched.
struct DisplayState: Equatable {
    var markers: [MeasureMarker]
    var bars: [MeasurementBar]
    var referenceMarkerID: UUID?
    var activeMarkerID: UUID?
    var bandMode: AnalysisBand.Mode
    var zones: [ClosedRange<Double>]
    var usesZones: Bool
}

/// A box that was taken away, kept so that Undo can bring it back.
@MainActor
final class DiscardedBox {
    var selection: WaterfallSelection
    /// Its place among the others, and whether it was the active one.
    let index: Int
    let wasActive: Bool
    var result: BoxDecode?
    var radar: RadarWorkspace?
    /// Lets its raw signal go when the time is up.
    var timer: Task<Void, Never>?

    init(selection: WaterfallSelection, index: Int, wasActive: Bool, result: BoxDecode?, radar: RadarWorkspace?) {
        self.selection = selection
        self.index = index
        self.wasActive = wasActive
        self.result = result
        self.radar = radar
    }

    deinit { timer?.cancel() }
}

/// What a step did to one box.
@MainActor
final class BoxEdit {
    enum Kind { case drawn, discarded, hidden }
    let kind: Kind
    let id: Int
    /// The box, while it is away.
    var box: DiscardedBox?

    init(_ kind: Kind, id: Int, box: DiscardedBox? = nil) {
        self.kind = kind
        self.id = id
        self.box = box
    }
}

/// One step of Edit > Undo on the display. A class, so the window's undo
/// manager can tell the steps apart and drop one.
@MainActor
final class DisplayEdit {
    /// As in the Edit menu: "Undo Move Marker".
    let name: String
    /// Changes with the same key that follow closely make one step: a drag
    /// or a slider sends many.
    let key: String?
    let isMarkerClear: Bool
    let before: DisplayState
    var after: DisplayState
    var boxes: [BoxEdit]
    /// The detected events it cleared from the list.
    let events: Set<Int>
    var time: ContinuousClock.Instant

    /// About markers, the band or zones only.
    var isReplacedByAnalysis: Bool { boxes.isEmpty && events.isEmpty }

    init(name: String, key: String?, isMarkerClear: Bool, before: DisplayState, after: DisplayState, boxes: [BoxEdit],
         events: Set<Int>, time: ContinuousClock.Instant) {
        self.name = name
        self.key = key
        self.isMarkerClear = isMarkerClear
        self.before = before
        self.after = after
        self.boxes = boxes
        self.events = events
        self.time = time
    }
}

/// The steps that can be undone and redone.
struct DisplayUndo {
    static let limit = 50
    /// Oldest first.
    var done: [DisplayEdit] = []
    /// Undone ones, the last undone last.
    var undone: [DisplayEdit] = []
    /// A change is being recorded, or undone: changes inside it make no
    /// step of their own.
    var isBusy = false
    /// The boxes the change being recorded has touched.
    var openBoxes: [BoxEdit] = []
    /// The detected events it has cleared.
    var openEvents: Set<Int> = []
    var isDragging = false
    /// The next change starts a new step, also with the key of the last one.
    var startsNewStep = false

    /// Steps without a pause longer than this belong together (a slider).
    static let mergeTime = Duration.seconds(1)

    @MainActor
    func merges(key: String?, time: ContinuousClock.Instant) -> DisplayEdit? {
        guard let key, !startsNewStep, undone.isEmpty, let last = done.last, last.key == key,
              isDragging || time - last.time < Self.mergeTime else { return nil }
        return last
    }
}

/// Connects the steps to the window's undo manager, which does not exist
/// on Linux, where the tests also run.
struct DisplayUndoHooks {
    /// Files a step to be undone, or redone when the flag is false.
    var register: @MainActor (DisplayEdit, Bool) -> Void
    /// The step can't be undone or redone any more.
    var forget: @MainActor (DisplayEdit) -> Void
}

extension StationController {
    /// How long a discarded box's raw signal stays for Undo.
    nonisolated static let discardedSignalMinutes = 5

    var displayState: DisplayState {
        DisplayState(markers: markers, bars: measurementBars, referenceMarkerID: referenceMarkerID, activeMarkerID: activeMarkerID,
                     bandMode: analysisBand.mode, zones: historySettings.backgroundZones,
                     usesZones: historySettings.useBackgroundZones)
    }

    // MARK: Recording steps

    /// Makes what `change` does to the markers, the analysis band, the
    /// background zones and the boxes one step of Edit > Undo.
    /// - Parameter key: see `DisplayEdit.key`.
    @discardableResult
    func undoable<Result>(_ name: String, key: String? = nil, isMarkerClear: Bool = false, _ change: () -> Result) -> Result {
        guard !displayUndo.isBusy else { return change() }
        displayUndo.isBusy = true
        let before = displayState
        let result = change()
        let after = displayState
        let boxes = displayUndo.openBoxes, events = displayUndo.openEvents
        displayUndo.openBoxes = []
        displayUndo.openEvents = []
        displayUndo.isBusy = false
        guard before != after || !boxes.isEmpty || !events.isEmpty else { return result }
        let now = ContinuousClock.now
        if boxes.isEmpty, events.isEmpty, let last = displayUndo.merges(key: key, time: now) {
            last.after = after
            last.time = now
            return result
        }
        displayUndo.startsNewStep = false
        let edit = DisplayEdit(name: name, key: key, isMarkerClear: isMarkerClear, before: before, after: after, boxes: boxes,
                               events: events, time: now)
        // What was undone can't be redone after a new change.
        for old in displayUndo.undone { drop(old) }
        displayUndo.undone = []
        displayUndo.done.append(edit)
        if displayUndo.done.count > DisplayUndo.limit { drop(displayUndo.done.removeFirst()) }
        displayUndoHooks?.register(edit, true)
        return result
    }

    /// A drag on the display starts: all it changes is one step.
    public func beginDisplayDrag() {
        displayUndo.isDragging = true
        displayUndo.startsNewStep = true
    }

    public func endDisplayDrag() {
        displayUndo.isDragging = false
        displayUndo.startsNewStep = true
    }

    private func drop(_ edit: DisplayEdit) {
        displayUndoHooks?.forget(edit)
        for box in edit.boxes.compactMap(\.box) { releaseSignal(of: box) }
    }

    /// Forgets the steps about markers, band and zones, after an opened
    /// analysis has replaced them. Those about boxes and events stay.
    func forgetDisplayEdits() {
        for edit in displayUndo.done + displayUndo.undone where edit.isReplacedByAnalysis { drop(edit) }
        displayUndo.done.removeAll(where: \.isReplacedByAnalysis)
        displayUndo.undone.removeAll(where: \.isReplacedByAnalysis)
    }

    // MARK: Undo and redo

    var canUndoDisplayEdit: Bool { !displayUndo.done.isEmpty }
    var canRedoDisplayEdit: Bool { !displayUndo.undone.isEmpty }

    /// Takes back a step, the last one unless told otherwise.
    func undoDisplayEdit(_ edit: DisplayEdit? = nil) {
        guard let edit = edit ?? displayUndo.done.last, let i = displayUndo.done.lastIndex(where: { $0 === edit }) else { return }
        displayUndo.done.remove(at: i)
        displayUndo.undone.append(edit)
        apply(edit, undo: true)
        log("Undo: \(edit.name)")
    }

    func redoDisplayEdit(_ edit: DisplayEdit? = nil) {
        guard let edit = edit ?? displayUndo.undone.last, let i = displayUndo.undone.lastIndex(where: { $0 === edit }) else { return }
        displayUndo.undone.remove(at: i)
        displayUndo.done.append(edit)
        apply(edit, undo: false)
        log("Redo: \(edit.name)")
    }

    /// Changes only what the step changed, so what was done since stays
    /// when steps are not taken back in order (Undo Clear Markers).
    private func apply(_ edit: DisplayEdit, undo: Bool) {
        displayUndo.isBusy = true
        displayUndo.startsNewStep = true
        defer {
            displayUndo.openBoxes = []
            displayUndo.isBusy = false
        }
        let (from, to) = undo ? (edit.after, edit.before) : (edit.before, edit.after)
        if from.markers != to.markers { markers = Self.changing(markers, from: from.markers, to: to.markers) }
        if from.bars != to.bars { measurementBars = Self.changing(measurementBars, from: from.bars, to: to.bars) }
        if from.referenceMarkerID != to.referenceMarkerID { referenceMarkerID = to.referenceMarkerID }
        if from.activeMarkerID != to.activeMarkerID { activeMarkerID = to.activeMarkerID }
        if let id = referenceMarkerID, marker(id: id) == nil { referenceMarkerID = nil }
        if let id = activeMarkerID, marker(id: id) == nil { activeMarkerID = nil }
        pruneMeasurementBars()
        if from.bandMode != to.bandMode {
            if case .manual(let lower, let upper) = to.bandMode {
                setAnalysisBand(lower, upper)
            } else {
                removeAnalysisBand()
            }
        }
        if from.zones != to.zones { historySettings.backgroundZones = to.zones }
        if from.usesZones != to.usesZones { historySettings.useBackgroundZones = to.usesZones }
        if !edit.events.isEmpty {
            if undo { detections.events.restore(edit.events) } else { detections.events.clear(edit.events) }
        }
        for box in undo ? edit.boxes.reversed() : edit.boxes { apply(box, undo: undo) }
    }

    private func apply(_ edit: BoxEdit, undo: Bool) {
        switch (edit.kind, undo) {
        case (.hidden, true): activateSelection(id: edit.id)
        case (.hidden, false): hideSelection(id: edit.id)
        case (.drawn, true), (.discarded, false): edit.box = takeAwaySelection(id: edit.id)
        case (.drawn, false), (.discarded, true):
            guard let box = edit.box else { return }
            edit.box = nil
            bringBack(box)
        }
    }

    /// `current` with the items that differ between `from` and `to` made as
    /// they are in `to`. Ones that come back go after the item that came
    /// before them.
    nonisolated static func changing<Item: Identifiable & Equatable>(_ current: [Item], from: [Item], to: [Item]) -> [Item] {
        var result = current
        for old in from where !to.contains(where: { $0.id == old.id }) { result.removeAll { $0.id == old.id } }
        for (i, item) in to.enumerated() where from.first(where: { $0.id == item.id }) != item {
            if let there = result.firstIndex(where: { $0.id == item.id }) {
                result[there] = item
                continue
            }
            let before = to[..<i].reversed().lazy.compactMap { earlier in result.firstIndex { $0.id == earlier.id } }.first
            result.insert(item, at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    // MARK: Discarded boxes

    /// Removes a box, and keeps it with its raw signal for a while.
    func takeAwaySelection(id: Int) -> DiscardedBox? {
        guard let i = selections.firstIndex(where: { $0.id == id }) else { return nil }
        let box = DiscardedBox(selection: selections[i], index: i, wasActive: activeSelectionID == id,
                               result: decoders.boxResults[id], radar: radarWorkspaces[id])
        selections.remove(at: i)
        decoders.boxResults[id] = nil
        if radarWorkspaces[id]?.openWindows == 0 { radarWorkspaces[id] = nil }
        deactivateSelection(id: id)
        discardedBoxes.append(box)
        let time = discardedSignalTime
        box.timer = Task { [weak self, weak box] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self, let box else { return }
            self.releaseSignal(of: box)
        }
        return box
    }

    private func bringBack(_ box: DiscardedBox) {
        box.timer?.cancel()
        discardedBoxes.removeAll { $0 === box }
        let selection = box.selection
        guard self.selection(id: selection.id) == nil else { return }
        selections.insert(selection, at: min(box.index, selections.count))
        if let result = box.result { decoders.boxResults[selection.id] = result }
        if let radar = box.radar, radarWorkspaces[selection.id] == nil { radarWorkspaces[selection.id] = radar }
        if selection.held == nil { holdAgain(selection) }
        if box.wasActive { activateSelection(id: selection.id) }
    }

    /// Lets the raw signal of a discarded box go. Undo then brings back the
    /// box alone.
    func releaseSignal(of box: DiscardedBox) {
        box.timer?.cancel()
        box.selection.held = nil
        box.radar = nil
        discardedBoxes.removeAll { $0 === box }
    }

    /// Lets discarded boxes' raw signal go, the oldest first, until there is
    /// room for `bytes`: a new box comes before one that was discarded.
    func releaseDiscardedSignals(toFit bytes: Int, isInFile: Bool, room: () -> Int) {
        while room() < bytes, let oldest = discardedBoxes.first(where: { $0.selection.held?.ring.isInFile == isInFile }) {
            releaseSignal(of: oldest)
        }
    }

    /// Space the discarded boxes still take, on disk and in memory. Copies
    /// that a box on the waterfall shares are counted there.
    public var discardedSignalBytes: (disk: Int, memory: Int) {
        var seen = Set(selections.compactMap(\.held).map { ObjectIdentifier($0.ring) })
        var disk = 0, memory = 0
        for held in discardedBoxes.compactMap(\.selection.held) where seen.insert(ObjectIdentifier(held.ring)).inserted {
            if held.ring.isInFile { disk += held.bytes } else { memory += held.bytes }
        }
        return (disk, memory)
    }

    /// "Discarded, kept for Undo up to 5 minutes: 107 MB", for the menu.
    public var discardedSignalSummary: String? {
        let bytes = discardedSignalBytes
        guard bytes.disk + bytes.memory > 0 else { return nil }
        return "Discarded, kept for Undo up to \(Self.discardedSignalMinutes) minutes: \(Self.megabytes(bytes.disk + bytes.memory))"
    }
}
#endif

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI

/// Puts the display's steps in the window's Edit menu, so ⌘Z and ⇧⌘Z work
/// on them as they do on typed text.
struct DisplayUndoRegistration: ViewModifier {
    let controller: StationController
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content
            .onAppear(perform: connect)
            .onChange(of: undoManager.map(ObjectIdentifier.init)) { connect() }
    }

    private func connect() {
        guard let undoManager else { return }
        controller.displayUndoHooks = DisplayUndoHooks(
            register: { [weak undoManager, weak controller] edit, undoes in
                guard let undoManager, let controller else { return }
                Self.register(edit, undoes: undoes, with: undoManager, controller)
            },
            forget: { [weak undoManager] edit in undoManager?.removeAllActions(withTarget: edit) })
    }

    /// While undoing, the undo manager files what is registered under Redo.
    private static func register(_ edit: DisplayEdit, undoes: Bool, with undoManager: UndoManager, _ controller: StationController) {
        undoManager.registerUndo(withTarget: edit) { [weak controller] edit in
            guard let controller else { return }
            MainActor.assumeIsolated {
                if undoes { controller.undoDisplayEdit(edit) } else { controller.redoDisplayEdit(edit) }
                controller.displayUndoHooks?.register(edit, !undoes)
            }
        }
        undoManager.setActionName(edit.name)
    }
}
#endif
