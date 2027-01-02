// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// How a grid line over a waterfall is drawn: a light line with a dark edge,
/// so that one of the two stands out from any color below. Lines at labels
/// are solid; the ones between are dashed, and hide less of the signal.
struct GridLineStyle: Equatable {
    /// White.
    var coreOpacity: Double
    var coreWidth: Double
    /// Black, under it.
    var edgeOpacity: Double
    var edgeWidth: Double
    var dash: [Double] = []

    /// `increasedContrast`: the Mac's Increase Contrast setting.
    static func style(labeled: Bool, increasedContrast: Bool) -> GridLineStyle {
        switch (labeled, increasedContrast) {
        case (true, false): return GridLineStyle(coreOpacity: 0.85, coreWidth: 1, edgeOpacity: 0.55, edgeWidth: 3)
        case (true, true): return GridLineStyle(coreOpacity: 1, coreWidth: 1.5, edgeOpacity: 0.85, edgeWidth: 4)
        case (false, false): return GridLineStyle(coreOpacity: 0.65, coreWidth: 1, edgeOpacity: 0.5, edgeWidth: 2, dash: [3, 5])
        case (false, true): return GridLineStyle(coreOpacity: 0.9, coreWidth: 1, edgeOpacity: 0.75, edgeWidth: 3, dash: [3, 5])
        }
    }
}
