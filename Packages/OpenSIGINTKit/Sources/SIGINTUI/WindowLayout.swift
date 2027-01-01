// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation

/// Which panes the main window shows beside the spectrum, and how wide they
/// are. Kept between launches, apart from the receiver's settings: it goes
/// with the screen, not with the station.
@MainActor
@Observable
public final class WindowLayout {
    @ObservationIgnored private let defaults: UserDefaults

    /// The sidebar is part of the main window (View > Hide Sidebar).
    public var showsSidebar: Bool { didSet { defaults.set(!showsSidebar, forKey: Keys.sidebarHidden) } }
    /// As the user set it, points. In a narrow window it can be drawn
    /// narrower: see `sidebarWidth(inWindow:)`.
    public private(set) var sidebarWidth: Double { didSet { defaults.set(sidebarWidth, forKey: Keys.sidebarWidth) } }

    /// The narrowest is what the sidebar's controls need.
    nonisolated public static let sidebarWidths = 300.0 ... 480.0
    nonisolated public static let defaultSidebarWidth = 300.0
    /// What the spectrum and waterfall keep, whatever is beside them.
    nonisolated public static let minimumCenter = 480.0

    private enum Keys {
        static let sidebarHidden = "window.sidebar.hidden", sidebarWidth = "window.sidebar.width"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsSidebar = !defaults.bool(forKey: Keys.sidebarHidden)
        sidebarWidth = Self.saved(defaults.double(forKey: Keys.sidebarWidth), in: Self.sidebarWidths, standard: Self.defaultSidebarWidth)
    }

    public func setSidebarWidth(_ points: Double) { sidebarWidth = Self.limited(points, to: Self.sidebarWidths) }

    /// The sidebar's width in a window this wide: as set, or less where the
    /// spectrum would get too little, but never under the narrowest.
    public func sidebarWidth(inWindow window: Double) -> Double {
        guard showsSidebar else { return 0 }
        return Self.limited(min(sidebarWidth, window - Self.minimumCenter), to: Self.sidebarWidths)
    }

    /// Zero is a width never saved.
    private static func saved(_ width: Double, in range: ClosedRange<Double>, standard: Double) -> Double {
        width > 0 ? limited(width, to: range) : standard
    }

    private static func limited(_ width: Double, to range: ClosedRange<Double>) -> Double {
        min(max(width, range.lowerBound), range.upperBound)
    }
}

extension StationController {
    /// Chooses a sidebar tab, and shows the sidebar if it is hidden: a tab
    /// picked in the menu or with its shortcut is there to be looked at.
    public func showSidebar(_ tab: SidebarTab) {
        sidebarTab = tab
        if !layout.showsSidebar { layout.showsSidebar = true }
    }
}
#endif
