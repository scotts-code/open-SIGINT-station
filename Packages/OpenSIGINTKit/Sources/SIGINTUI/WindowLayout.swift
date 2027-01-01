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
    /// narrower: see `widths(inWindow:)`.
    public private(set) var sidebarWidth: Double { didSet { defaults.set(sidebarWidth, forKey: Keys.sidebarWidth) } }
    /// The details pane at the right (View > Hide Details).
    public var showsDetails: Bool { didSet { defaults.set(!showsDetails, forKey: Keys.detailsHidden) } }
    public private(set) var detailsWidth: Double { didSet { defaults.set(detailsWidth, forKey: Keys.detailsWidth) } }

    /// The narrowest is what the sidebar's controls need.
    nonisolated public static let sidebarWidths = 300.0 ... 480.0
    nonisolated public static let defaultSidebarWidth = 300.0
    nonisolated public static let detailsWidths = 280.0 ... 460.0
    nonisolated public static let defaultDetailsWidth = 320.0
    /// What the spectrum and waterfall keep, whatever is beside them.
    nonisolated public static let minimumCenter = 480.0

    private enum Keys {
        static let sidebarHidden = "window.sidebar.hidden", sidebarWidth = "window.sidebar.width"
        static let detailsHidden = "window.details.hidden", detailsWidth = "window.details.width"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsSidebar = !defaults.bool(forKey: Keys.sidebarHidden)
        sidebarWidth = Self.saved(defaults.double(forKey: Keys.sidebarWidth), in: Self.sidebarWidths, standard: Self.defaultSidebarWidth)
        #if os(iOS)
        // No room for it until it is asked for.
        showsDetails = defaults.object(forKey: Keys.detailsHidden).map { _ in !defaults.bool(forKey: Keys.detailsHidden) } ?? false
        #else
        showsDetails = !defaults.bool(forKey: Keys.detailsHidden)
        #endif
        detailsWidth = Self.saved(defaults.double(forKey: Keys.detailsWidth), in: Self.detailsWidths, standard: Self.defaultDetailsWidth)
    }

    public func setSidebarWidth(_ points: Double) { sidebarWidth = Self.limited(points, to: Self.sidebarWidths) }

    public func setDetailsWidth(_ points: Double) { detailsWidth = Self.limited(points, to: Self.detailsWidths) }

    /// The panes' widths in a window this wide, 0 for a hidden one: as set,
    /// or less where the spectrum would get too little, but never under the
    /// narrowest. The details pane gives way first.
    public func widths(inWindow window: Double) -> (sidebar: Double, details: Double) {
        let room = window - Self.minimumCenter
        let sidebar = showsSidebar ? sidebarWidth : 0
        let details = showsDetails ? Self.limited(min(detailsWidth, room - sidebar), to: Self.detailsWidths) : 0
        return (showsSidebar ? Self.limited(min(sidebar, room - details), to: Self.sidebarWidths) : 0, details)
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
