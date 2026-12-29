// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
            if let bands = descriptor.allowedBands, !bands.contains(where: { $0.contains(min(lo, hi)) && $0.contains(max(lo, hi)) }) {
                reasons.append("\(descriptor.name) is decoded only inside \(descriptor.allowedBandsName ?? "its own bands")")
            }
        } else {
            reasons.append("the RF frequency is unknown, so the blocklist cannot be checked")
        }
        return reasons.isEmpty ? .allowed : .blocked(reasons: reasons)
    }
}
