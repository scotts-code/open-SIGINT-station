// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Observation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if os(macOS)
import AppKit
#endif

/// Tells a display that is asked for a frame 60 times a second whether there
/// is anything new to draw.
///
/// What a frame is made from is read inside `reading`. Swift's Observation
/// notes each property read there, whatever they are, and a change to any of
/// them asks for the next frame. So there is no list of properties to keep
/// up to date. Properties marked `@ObservationIgnored` are not seen: they
/// must change together with one that is (the display history does, with
/// `StationController.linesShown`).
///
/// A frame is due once a second regardless, in case something was missed.
final class RedrawGate: Sendable {
    /// Frames at most this many ticks apart.
    static let longestWait = 60

    private struct State {
        var changed = true
        var ticks = 0
        /// The last `reading` is still being watched.
        var watching = false
    }

    private let state = LockedState(State())

    /// Counts one tick of the display; true when a frame should be drawn.
    /// It stays true until `reading` starts that frame.
    func tick() -> Bool {
        state.withLock { state in
            state.ticks += 1
            return state.changed || state.ticks >= Self.longestWait
        }
    }

    /// Reads what a frame is made from and watches it for changes.
    @MainActor
    func reading<Value>(_ read: () -> Value) -> Value {
        let watching = state.withLock { state in
            // Before the reading: a change from here on is for the next frame.
            state.changed = false
            state.ticks = 0
            defer { state.watching = true }
            return state.watching
        }
        // Nothing has changed since the last reading, so its watch still
        // holds. Another one each time would pile up while the view is idle.
        if watching { return read() }
        return withObservationTracking(read) { [weak self] in
            self?.state.withLock { state in
                state.changed = true
                state.watching = false
            }
        }
    }

    func markChanged() {
        state.withLock { $0.changed = true }
    }
}

/// A value behind a lock.
private final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&value) }
    }
}

/// Bumped to redraw what is drawn with SwiftUI over and beside the
/// waterfall, whose Metal view runs the clock.
@MainActor
@Observable
final class WaterfallRedraw {
    /// Ticks between two redraws while the waterfall stands still: a quarter
    /// of a second.
    static let idleTicks = 15

    private(set) var count = 0
    @ObservationIgnored private var ticks = 0

    /// One tick of the waterfall's clock. `changed`: it draws a new frame.
    func tick(changed: Bool) {
        ticks += 1
        guard changed || ticks >= Self.idleTicks || Self.isDragging else { return }
        ticks = 0
        count &+= 1
    }

    /// While a mouse button is down something may be moving under it.
    private static var isDragging: Bool {
        #if os(macOS)
        NSEvent.pressedMouseButtons != 0
        #else
        false
        #endif
    }
}

#if canImport(SwiftUI)
/// Redraws its content along with the waterfall. SwiftUI's own animation
/// timeline ran at the screen's full rate (120 a second on some Macs) even
/// with nothing new to show. A `Canvas` inside must read `redraw.count` in
/// its drawing, as it redraws when what it read there changes.
struct FollowsWaterfall<Content: View>: View {
    let redraw: WaterfallRedraw
    @ViewBuilder let content: (WaterfallRedraw) -> Content

    var body: some View {
        let _ = redraw.count
        content(redraw)
    }
}
#endif
