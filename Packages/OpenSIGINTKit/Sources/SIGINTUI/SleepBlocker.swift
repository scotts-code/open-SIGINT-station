// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS)
import IOKit.pwr_mgt
#endif

/// Holds a power assertion that stops the Mac from idle-sleeping, so a long
/// capture is not cut off. The display can still sleep and lock. Does
/// nothing on other platforms.
@MainActor
final class SleepBlocker {
    #if os(macOS)
    private var assertion: IOPMAssertionID = 0
    #endif
    private(set) var isActive = false

    func set(_ active: Bool, reason: String) {
        guard active != isActive else { return }
        #if os(macOS)
        if active {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
            guard result == kIOReturnSuccess else { return }
            assertion = id
        } else {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        #endif
        isActive = active
    }
}
