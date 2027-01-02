// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
@testable import SIGINTUI
import SIGINTCore
import XCTest

@MainActor
final class StationSettingsTests: XCTestCase {
    func testATimerCanBeHiddenAndShown() async {
        let controller = StationController()
        controller.setTimer(.session, shown: true)
        XCTAssertTrue(controller.visibleTimers.contains(.session))
        controller.setTimer(.session, shown: false)
        XCTAssertFalse(controller.visibleTimers.contains(.session))
    }

    func testACarrierLimitSetWithTheOldSliderStaysAmongTheChoices() async {
        let controller = StationController()
        XCTAssertEqual(controller.carrierLimitChoices.filter { $0 == 2_000 }.count, 1)
        controller.historySettings.carrierStorageLimitMB = 3_300
        XCTAssertTrue(controller.carrierLimitChoices.contains(3_300))
        XCTAssertEqual(controller.carrierLimitChoices, controller.carrierLimitChoices.sorted())
        XCTAssertEqual(StationController.carrierLimitText(3_300), "3.3 GB")
        XCTAssertEqual(StationController.carrierLimitText(500), "500 MB")
        XCTAssertEqual(StationController.carrierLimitText(50_000), "50 GB")
    }

    func testThePrivateBandTextSaysWhatIsBlocked() async {
        let controller = StationController()
        XCTAssertEqual(controller.privateBandsText, "Not decoded, recorded or listened to.")
        controller.privacyPolicy.blocksListening = false
        XCTAssertEqual(controller.privateBandsText, "Not decoded or recorded.")
        controller.privacyPolicy.blocksRecording = false
        XCTAssertEqual(controller.privateBandsText, "Not decoded.")
        XCTAssertEqual(StationController.rangeText(PrivacyPolicy.usDefault.blockedBands[0]), "43.71 to 50 MHz")
    }

    func testTheSaveFolderNamesItsDriveAndSpace() async {
        let controller = StationController()
        controller.saveFolder.drive = nil
        XCTAssertNil(controller.saveFolderDriveText)
        controller.saveFolder.drive = DriveSpace(free: 812e9, total: 1e12, isHomeDrive: true, name: "Macintosh HD")
        XCTAssertEqual(controller.saveFolderDriveText, "Macintosh HD: 812 GB available")
        controller.saveFolder.drive = DriveSpace(free: 812e9, total: 1e12, isHomeDrive: true)
        XCTAssertEqual(controller.saveFolderDriveText, "This drive: 812 GB available")
    }

    func testBandNamesAreUniqueForTheList() async {
        let names = PrivacyPolicy.usDefault.blockedBands.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
    }
}
#endif
