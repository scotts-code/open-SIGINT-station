// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The band a saved region really holds.
///
/// A region is cut out with a filter and saved at a sample rate above its
/// width, so on the waterfall there is a strip on either side that never held
/// anything received: only what the filter left. Noise read there comes out
/// 100 dB too low.
public enum SavedBand {
    /// Global metadata fields, hertz.
    public static let lowerKey = "oss:saved_band_lower_hz"
    public static let upperKey = "oss:saved_band_upper_hz"

    public static func fields(_ band: ClosedRange<Double>) -> [String: JSONValue] {
        [lowerKey: .double(band.lowerBound), upperKey: .double(band.upperBound)]
    }

    /// The limits in hertz. Nil for a recording that isn't a saved region:
    /// all of it was received.
    public static func limits(of metadata: SigMFMetadata) -> ClosedRange<Double>? {
        if let low = metadata.global[lowerKey]?.doubleValue, let high = metadata.global[upperKey]?.doubleValue {
            return low < high ? low ... high : nil
        }
        // Regions saved before the fields existed give their width in the
        // description, and their exact center in the capture.
        guard let text = metadata.recordingDescription, let width = describedWidth(text),
              let center = metadata.captures.first?["core:frequency"]?.doubleValue else { return nil }
        return (center - width / 2) ... (center + width / 2)
    }

    /// The width in "Region 119.488 kHz wide around 146.686 MHz, cut from
    /// the 2.000 MS/s capture".
    private static func describedWidth(_ text: String) -> Double? {
        let words = text.split(separator: " ")
        guard words.count > 4, words[0] == "Region", words[3] == "wide", words[4] == "around", text.contains(", cut from the "),
              let value = Double(words[1]), value > 0,
              let unit = ["Hz": 1, "kHz": 1e3, "MHz": 1e6, "GHz": 1e9][String(words[2])] else { return nil }
        return value * unit
    }
}
