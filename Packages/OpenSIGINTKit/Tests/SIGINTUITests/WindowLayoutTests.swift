// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
@testable import SIGINTUI
import XCTest

/// The main window's sidebar: shown or hidden, and its width.
final class WindowLayoutTests: XCTestCase {
    private let suite = "window-layout-tests"
    private var store: UserDefaults!

    override func setUp() async throws {
        store = try XCTUnwrap(UserDefaults(suiteName: suite))
        store.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { store.removePersistentDomain(forName: suite) }

    @MainActor
    func testStartsShownAtTheUsualWidthAndIsRemembered() async {
        let layout = WindowLayout(defaults: store)
        XCTAssertTrue(layout.showsSidebar)
        XCTAssertEqual(layout.sidebarWidth, WindowLayout.defaultSidebarWidth)
        layout.setSidebarWidth(360)
        layout.showsSidebar = false
        let again = WindowLayout(defaults: store)
        XCTAssertFalse(again.showsSidebar)
        XCTAssertEqual(again.sidebarWidth, 360)
    }

    @MainActor
    func testWidthStaysWithinItsLimits() async {
        let layout = WindowLayout(defaults: store)
        layout.setSidebarWidth(20)
        XCTAssertEqual(layout.sidebarWidth, WindowLayout.sidebarWidths.lowerBound)
        layout.setSidebarWidth(5_000)
        XCTAssertEqual(layout.sidebarWidth, WindowLayout.sidebarWidths.upperBound)
        store.set(9_000.0, forKey: "window.sidebar.width")
        XCTAssertEqual(WindowLayout(defaults: store).sidebarWidth, WindowLayout.sidebarWidths.upperBound)
    }

    @MainActor
    func testANarrowWindowKeepsRoomForTheSpectrum() async {
        let layout = WindowLayout(defaults: store)
        layout.setSidebarWidth(480)
        layout.showsDetails = false
        XCTAssertEqual(layout.widths(inWindow: 1_600).sidebar, 480)
        XCTAssertEqual(layout.widths(inWindow: 900).sidebar, 420)
        XCTAssertEqual(layout.widths(inWindow: 400).sidebar, WindowLayout.sidebarWidths.lowerBound)
        // Only for that window: a wide one shows it as it was set.
        XCTAssertEqual(layout.sidebarWidth, 480)
        layout.showsSidebar = false
        XCTAssertEqual(layout.widths(inWindow: 1_600).sidebar, 0)
    }

    @MainActor
    func testTheDetailsPaneGivesWayFirst() async {
        let layout = WindowLayout(defaults: store)
        XCTAssertTrue(layout.showsDetails)
        layout.setSidebarWidth(340)
        layout.setDetailsWidth(460)
        XCTAssertTrue(layout.widths(inWindow: 1_600) == (340, 460))
        XCTAssertTrue(layout.widths(inWindow: 1_200) == (340, 380))
        XCTAssertTrue(layout.widths(inWindow: 1_090) == (330, 280))
        layout.showsDetails = false
        XCTAssertTrue(layout.widths(inWindow: 1_090) == (340, 0))
        let again = WindowLayout(defaults: store)
        XCTAssertFalse(again.showsDetails)
        XCTAssertEqual(again.detailsWidth, 460)
    }

    @MainActor
    func testPickingATabShowsTheSidebar() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = StationController(drivers: [], profileDirectory: directory, recordingsDirectory: directory, historyRows: 16,
                                           sessionURL: directory.appendingPathComponent("session.json"), layout: WindowLayout(defaults: store))
        controller.layout.showsSidebar = false
        controller.showSidebar(.signals)
        XCTAssertEqual(controller.sidebarTab, .signals)
        XCTAssertTrue(controller.layout.showsSidebar)
    }
}
#endif
