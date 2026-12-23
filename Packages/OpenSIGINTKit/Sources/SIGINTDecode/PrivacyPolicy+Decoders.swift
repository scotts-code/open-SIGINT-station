// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import SIGINTCore

extension PrivacyPolicy {
    /// May `descriptor` decode the band `lowerHz`...`upperHz`? Blocked if
    /// any of the decoder's modes is blocked, or the band touches a
    /// blocked band. An unknown band (no RF frequency) is blocked, because
    /// it cannot be checked.
    public func check(_ descriptor: DecoderDescriptor, lowerHz: Double?, upperHz: Double?) -> PolicyDecision {
        var reasons: [String] = []
        for m in blockedModes where descriptor.modes.contains(m.mode) {
            reasons.append("mode \(m.mode) is blocked: \(m.reason)")
        }
        if let lo = lowerHz, let hi = upperHz {
            reasons += bandReasons(lo, hi)
        } else {
            reasons.append("the RF frequency is unknown, so the blocklist cannot be checked")
        }
        return reasons.isEmpty ? .allowed : .blocked(reasons: reasons)
    }
}
