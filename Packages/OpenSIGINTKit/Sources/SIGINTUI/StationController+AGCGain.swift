// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles
import SIGINTSources

extension StationController {
    /// Reads what Receiver AGC is doing, at most twice a second.
    func refreshAGCGain(now: Date = Date()) {
        guard now.timeIntervalSince(agcGainRefreshed) >= 0.5 else { return }
        agcGainRefreshed = now
        var reading: [Int: Double] = [:]
        if let reporting = receiver as? any AGCGainReporting {
            for (channel, dB) in reporting.agcGainReductionDB where settings(forChannel: channel)?.gain.isFixed == false {
                reading[channel] = dB
            }
        }
        if reading != agcGainReductionDB { agcGainReductionDB = reading }
    }

    /// Turns Receiver AGC on or off. Off keeps the IF gain where the AGC
    /// last had it, so the level doesn't jump (the SDRplay driver would
    /// otherwise go back to the last fixed setting).
    public func setReceiverAGC(_ on: Bool, forChannel channel: Int) {
        if on {
            updateSettings(forChannel: channel) { $0.gain = .agc }
            return
        }
        let kept = agcGainReductionDB[channel].map { $0.rounded() } ?? Self.defaultIFGainReductionDB
        updateSettings(forChannel: channel) { $0.gain = .fixed(dB: kept) }
        agcGainReductionDB[channel] = nil
    }

    /// The IF gain reduction used when AGC turns off before it reported any.
    static let defaultIFGainReductionDB = 40.0
}
