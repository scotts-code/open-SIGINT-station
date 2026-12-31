// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation

extension StationController {
    /// Listens for FreeDV on a dial frequency, moving the receiver when that
    /// is outside its span.
    public func listenToFreeDV(atDial frequency: Double) {
        pickListenMode(.digital(.freedv))
        if canListen(at: frequency) {
            listen(at: frequency)
        } else {
            moveReceiver(toListenAt: frequency)
        }
    }
}
#endif
