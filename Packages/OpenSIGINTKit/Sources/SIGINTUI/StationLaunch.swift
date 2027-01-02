// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTSDRplay

/// What the app does before its first window.
public enum StationLaunch {
    /// Call before the app starts. When the app was started only to check the
    /// SDRplay service, this does that and ends the process.
    public static func prepare() {
        SDRplayDriver.prepareServiceCheck()
    }
}
